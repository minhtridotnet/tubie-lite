#import "Proxy.h"
#import "HTTP.h"
#import "Diagnostics.h"
#include <errno.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <sys/time.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>

static BOOL sendAll(int fd, const void *bytes, int size) {
    const char *p = bytes;
    while (size > 0) {
        int n = (int)send(fd, p, size, 0);
        if (n <= 0) return NO;
        size -= n;
        p += n;
    }
    return YES;
}

static BOOL sendText(int fd, NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    return sendAll(fd, [data bytes], (int)[data length]);
}

@implementation TLProxy
- (void)fail:(int)fd code:(int)code {
    @synchronized(self) { failed = YES; }
    TLLog(@"proxy response=%d", code);
    sendText(fd, [NSString stringWithFormat:@"HTTP/1.1 %d Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n", code]);
}

- (BOOL)failed {
    @synchronized(self) { return failed; }
}

- (BOOL)sentMedia {
    @synchronized(self) { return bytes > 0; }
}

- (NSURL *)start:(TLStream *)source {
    listener = socket(AF_INET, SOCK_STREAM, 0);
    if (listener < 0) {
        TLLog(@"proxy socket failed errno=%d", errno);
        return nil;
    }
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_len = sizeof(address);
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t length = sizeof(address);
    if (bind(listener, (struct sockaddr *)&address, length) || listen(listener, 4) ||
        getsockname(listener, (struct sockaddr *)&address, &length)) {
        TLLog(@"proxy listener failed errno=%d", errno);
        close(listener);
        return nil;
    }
    stream = [source retain];
    segments = [[NSMutableDictionary alloc] init];
    route = [[NSString alloc] initWithFormat:@"/%08x%08x/", arc4random(), arc4random()];
    prefix = [[NSString alloc] initWithFormat:@"http://127.0.0.1:%u%@", ntohs(address.sin_port), route];
    [NSThread detachNewThreadSelector:@selector(acceptRequests) toTarget:self withObject:nil];
    NSString *file = stream.variant ? (stream.audio ? @"master.m3u8" : @"video.m3u8") : @"video.mp4";
    TLLog(@"proxy listening port=%u type=%@", ntohs(address.sin_port), file);
    return [NSURL URLWithString:[prefix stringByAppendingString:file]];
}

- (void)stop {
    @synchronized(self) {
        if (!stopped && prefix) shutdown(listener, SHUT_RDWR);
        stopped = YES;
    }
}

- (void)dealloc {
    [stream release];
    [segments release];
    [prefix release];
    [route release];
    [super dealloc];
}

- (NSString *)statistics {
    @synchronized(self) {
        return [NSString stringWithFormat:@"%lu requests, %llu KiB", (unsigned long)requests, bytes/1024];
    }
}

- (void)acceptRequests {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    for (;;) {
        int fd = accept(listener, NULL, NULL);
        if (fd < 0) {
            if (errno == EINTR) continue;
            break;
        }
        @synchronized(self) {
            if (stopped || workers >= 4) {
                close(fd);
                continue;
            }
            workers++;
            requests++;
        }
        [NSThread detachNewThreadSelector:@selector(serve:) toTarget:self withObject:[NSNumber numberWithInt:fd]];
    }
    @synchronized(self) {
        stopped = YES;
        close(listener);
    }
    [pool drain];
}

- (void)serve:(NSNumber *)number {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    int fd = [number intValue];
    int enabled = 1;
    struct timeval timeout = { 15, 0 };
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    [self respond:fd];
    close(fd);
    @synchronized(self) { workers--; }
    [pool drain];
}

- (void)respond:(int)fd {
    char buffer[4097];
    int size = 0;
    buffer[0] = 0;
    while (!strstr(buffer, "\r\n\r\n")) {
        int n = (int)recv(fd, buffer + size, 4096 - size, 0);
        if (n <= 0) return;
        size += n;
        buffer[size] = 0;
    }
    NSString *request = [NSString stringWithUTF8String:buffer];
    NSArray *lines = [request componentsSeparatedByString:@"\r\n"];
    NSArray *parts = [[lines objectAtIndex:0] componentsSeparatedByString:@" "];
    if ([parts count] != 3) return [self fail:fd code:400];
    NSString *method = [parts objectAtIndex:0];
    BOOL head = [method isEqualToString:@"HEAD"];
    if (!head && ![method isEqualToString:@"GET"]) return [self fail:fd code:405];
    NSString *path = [parts objectAtIndex:1];
    NSString *key = TLProxyKey(path, route);
    if (!key) {
        TLLog(@"proxy route mismatch");
        return [self fail:fd code:404];
    }
    NSString *range = nil;
    for (NSString *line in lines)
        if ([[line lowercaseString] hasPrefix:@"range:"])
            range = [[line substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (range && !TLValidRange(range)) return [self fail:fd code:416];
    NSString *kind = [key hasSuffix:@".m3u8"] ? @"playlist" : [key hasSuffix:@".ts"] ? @"segment" : @"mp4";
    if ([key isEqualToString:@"master.m3u8"]) kind = @"master playlist";
    else if ([key isEqualToString:@"video.m3u8"]) kind = @"video playlist";
    else if ([key isEqualToString:@"audio.m3u8"]) kind = @"audio playlist";
    else if ([key hasSuffix:@".ts"]) kind = [key hasPrefix:@"a"] ? @"audio segment" : @"video segment";
    TLLog(@"proxy %@ %@ range=%@", method, kind, range ?: @"none");
    NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithObject:stream.agent forKey:@"User-Agent"];
    if ([key hasSuffix:@".m3u8"] && stream.variant) {
        NSString *text = nil;
        if ([key isEqualToString:@"master.m3u8"] && stream.audio) {
            text = [NSString stringWithFormat:@"#EXTM3U\n#EXT-X-VERSION:4\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Original\",DEFAULT=YES,AUTOSELECT=YES,URI=\"%@audio.m3u8\"\n%@\n%@video.m3u8\n", prefix, stream.variant, prefix];
        } else {
            BOOL audio = [key isEqualToString:@"audio.m3u8"];
            if (!audio && ![key isEqualToString:@"video.m3u8"]) return [self fail:fd code:404];
            NSURL *url = audio ? stream.audio : stream.url;
            TLHTTP *http = [TLHTTP open:url method:@"GET" headers:fields body:nil];
            NSData *data = [http dataWithLimit:1024*1024];
            if (!data) return [self fail:fd code:502];
            NSString *original = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
            NSString *base = [prefix stringByAppendingString:audio ? @"a" : @"v"];
            NSMutableDictionary *fresh = [NSMutableDictionary dictionary];
            text = TLRewrite(original, http.url, base, fresh, stream.legacy);
            if (!text) return [self fail:fd code:502];
            @synchronized(self) {
                if ([segments count] > 2048 && [fresh count] <= 8) [segments removeAllObjects];
                [segments addEntriesFromDictionary:fresh];
            }
        }
        NSData *body = [text dataUsingEncoding:NSUTF8StringEncoding];
        long long offset, length;
        if (range && !TLRange(range, [body length], &offset, &length)) {
            TLLog(@"proxy %@ response=416 total=%lu", kind, (unsigned long)[body length]);
        } else {
            TLLog(@"proxy %@ response=%d total=%lu", kind, range ? 206 : 200, (unsigned long)[body length]);
        }
        NSData *response = TLPlaylistResponse(body, range, head);
        sendAll(fd, [response bytes], (int)[response length]);
        return;
    }
    NSURL *url = nil;
    if (!stream.variant && [key isEqualToString:@"video.mp4"]) url = stream.url;
    else @synchronized(self) {
        url = [[[segments objectForKey:[prefix stringByAppendingString:key]] retain] autorelease];
    }
    if (!url) return [self fail:fd code:404];
    if (range) [fields setObject:range forKey:@"Range"];
    TLHTTP *http = [TLHTTP open:url method:method headers:fields body:nil];
    if (http.status != 200 && http.status != 206 && http.status != 416) return [self fail:fd code:502];
    if (http.status == 206 && ![http.headers objectForKey:@"content-range"]) return [self fail:fd code:502];
    int code = http.status;
    NSDictionary *headers = http.headers;
    long long skip = 0, remaining = -1;
    if (range && code == 200) {
        long long total = [[headers objectForKey:@"content-length"] longLongValue];
        if (total <= 0) return [self fail:fd code:502];
        if (!TLRange(range, total, &skip, &remaining)) {
            TLLog(@"proxy response=416 total=%lld", total);
            sendText(fd, [NSString stringWithFormat:@"HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */%lld\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", total]);
            return;
        }
        code = 206;
        headers = [NSDictionary dictionaryWithObjectsAndKeys:
                   [NSString stringWithFormat:@"bytes %lld-%lld/%lld", skip, skip+remaining-1, total], @"content-range",
                   [NSString stringWithFormat:@"%lld", remaining], @"content-length", nil];
    }
    NSString *status = code == 206 ? @"206 Partial Content" : code == 416 ? @"416 Range Not Satisfiable" : @"200 OK";
    NSMutableString *response = [NSMutableString stringWithFormat:@"HTTP/1.1 %@\r\nConnection: close\r\nContent-Type: %@\r\nAccept-Ranges: bytes\r\n", status, stream.variant ? @"video/MP2T" : @"video/mp4"];
    for (NSString *field in [NSArray arrayWithObjects:@"content-length", @"content-range", nil]) {
        NSString *value = [headers objectForKey:field];
        if (value) [response appendFormat:@"%@: %@\r\n", field, value];
    }
    [response appendString:@"\r\n"];
    TLLog(@"proxy response=%d length=%lld", code, [[headers objectForKey:@"content-length"] longLongValue]);
    if (!sendText(fd, response) || head) return;
    int n;
    while (skip > 0) {
        n = [http read:buffer length:(int)MIN(skip, 4096LL)];
        if (n <= 0) return;
        skip -= n;
        @synchronized(self) { if (stopped) return; }
    }
    unsigned long long sent = 0;
    while (remaining != 0) {
        int size = remaining < 0 ? 4096 : (int)MIN(remaining, 4096LL);
        n = [http read:buffer length:size];
        if (n < 0) {
            @synchronized(self) { failed = YES; }
            TLLog(@"proxy upstream read failed code=%d", n);
            break;
        }
        if (!n || !sendAll(fd, buffer, n)) break;
        sent += n;
        if (remaining > 0) remaining -= n;
        @synchronized(self) {
            bytes += n;
            if (stopped) break;
        }
    }
    TLLog(@"proxy %@ transfer bytes=%llu", kind, sent);
}
@end
