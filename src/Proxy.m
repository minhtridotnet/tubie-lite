#import "Proxy.h"
#import "HTTP.h"
#import "Diagnostics.h"
#import "Paired.h"
#include <errno.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <sys/time.h>
#include <unistd.h>
#include <stdlib.h>
#include <stdio.h>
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
    TLImportantLog(@"proxy response=%d", code);
    sendText(fd, [NSString stringWithFormat:@"HTTP/1.1 %d Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n", code]);
}

- (BOOL)failed {
    @synchronized(self) { return failed; }
}

- (BOOL)sentMedia {
    @synchronized(self) { return bytes > 0; }
}

- (BOOL)endedEarly {
    @synchronized(self) { return finitePair && !requestedLastSegment; }
}

- (NSURL *)start:(TLStream *)source {
    listener = socket(AF_INET, SOCK_STREAM, 0);
    if (listener < 0) {
        TLImportantLog(@"proxy socket failed errno=%d", errno);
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
        TLImportantLog(@"proxy listener failed errno=%d", errno);
        close(listener);
        return nil;
    }
    resolution = [[NSCondition alloc] init];
    playlistLock = [[NSLock alloc] init];
    route = [[NSString alloc] initWithFormat:@"/%08x%08x/", arc4random(), arc4random()];
    prefix = [[NSString alloc] initWithFormat:@"http://127.0.0.1:%u%@", ntohs(address.sin_port), route];
    if (source && ![self publish:source]) {
        close(listener);
        return nil;
    }
    [NSThread detachNewThreadSelector:@selector(acceptRequests) toTarget:self withObject:nil];
    NSString *file = mediaRoute ?: @"pending";
    TLLog(@"proxy listening port=%u type=%@", ntohs(address.sin_port), file);
    return [NSURL URLWithString:[prefix stringByAppendingString:file]];
}

- (BOOL)publish:(TLStream *)source {
    [resolution lock];
    if (!source || stopped || stream) {
        [resolution unlock];
        return NO;
    }
    stream = [source retain];
    if (stream.variant) connections = [[TLConnectionPool alloc] init];
    if (stream.legacy && stream.audio) pairLock = [[NSLock alloc] init];
    videoList = [stream.videoList retain];
    audioList = [stream.audioList retain];
    finitePair = pairLock && videoList.ended;
    refreshed = [NSDate timeIntervalSinceReferenceDate];
    mediaRoute = stream.variant ? (stream.audio && !pairLock ? @"master.m3u8" : @"video.m3u8") : @"video.mp4";
    [resolution broadcast];
    [resolution unlock];
    return YES;
}

- (void)redirectPending:(int)fd {
    [resolution lock];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (!mediaRoute && !stopped && [resolution waitUntilDate:deadline]) {}
    BOOL cancelled = stopped;
    NSString *path = cancelled ? nil : mediaRoute;
    [resolution unlock];
    if (!path) {
        if (!cancelled) [self fail:fd code:504];
        return;
    }
    TLLog(@"proxy pending redirect type=%@", path);
    sendText(fd, [NSString stringWithFormat:@"HTTP/1.1 302 Found\r\nLocation: %@%@\r\nCache-Control: no-store\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", prefix, path]);
}

- (void)clearConnections {
    [resolution lock];
    [connections clear];
    [resolution unlock];
}

- (void)stop {
    [resolution lock];
    [connections close];
    @synchronized(self) {
        if (!stopped && prefix) shutdown(listener, SHUT_RDWR);
        stopped = YES;
    }
    [resolution broadcast];
    [resolution unlock];
}

- (void)dealloc {
    [stream release];
    [playlistLock release];
    [resolution release];
    [videoList release];
    [audioList release];
    [pairLock release];
    [connections release];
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
    [resolution lock];
    @synchronized(self) {
        stopped = YES;
        close(listener);
    }
    [resolution broadcast];
    [resolution unlock];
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

typedef struct {
    TLProxy *proxy;
    int fd;
    BOOL started;
    FILE *temporary;
    long long length;
} PairOutput;

static FILE *rangeFile(void) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"tubie-XXXXXX"];
    char *name = strdup([path fileSystemRepresentation]);
    if (!name) return NULL;
    int fd = mkstemp(name);
    if (fd >= 0 && unlink(name)) {
        close(fd);
        fd = -1;
    }
    free(name);
    if (fd < 0) return NULL;
    FILE *file = fdopen(fd, "w+b");
    if (!file) close(fd);
    return file;
}

- (BOOL)sendPair:(PairOutput *)output data:(const void *)data count:(int)count {
    @synchronized(self) { if (stopped) return NO; }
    if (output->temporary) {
        // A range response needs the final length. Bound temporary storage to one segment.
        if (output->length + count > 8*1024*1024 || fwrite(data, 1, count, output->temporary) != (size_t)count) return NO;
        output->length += count;
        return YES;
    }
    if (!output->started) {
        output->started = YES;
        if (!sendText(output->fd, @"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: video/MP2T\r\n\r\n")) return 0;
    }
    if (!sendAll(output->fd, data, count)) return 0;
    @synchronized(self) { bytes += count; }
    return 1;
}

static int sendPair(void *context, const void *data, int count) {
    PairOutput *output = context;
    return [output->proxy sendPair:output data:data count:count];
}

- (void)sendPairRange:(PairOutput *)output range:(NSString *)range head:(BOOL)head {
    long long start, length;
    if (!TLRange(range, output->length, &start, &length)) {
        sendText(output->fd, [NSString stringWithFormat:@"HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */%lld\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", output->length]);
        return;
    }
    if (fseek(output->temporary, (long)start, SEEK_SET)) return [self fail:output->fd code:502];
    NSString *headers = [NSString stringWithFormat:@"HTTP/1.1 206 Partial Content\r\nContent-Type: video/MP2T\r\nAccept-Ranges: bytes\r\nContent-Range: bytes %lld-%lld/%lld\r\nContent-Length: %lld\r\nConnection: close\r\n\r\n",
                         start, start+length-1, output->length, length];
    if (!sendText(output->fd, headers) || head) return;
    char buffer[4096];
    while (length > 0) {
        @synchronized(self) { if (stopped) return; }
        size_t count = fread(buffer, 1, (size_t)MIN(length, 4096LL), output->temporary);
        if (!count || !sendAll(output->fd, buffer, (int)count)) return;
        length -= count;
        @synchronized(self) { bytes += count; }
    }
}

- (void)servePair:(NSArray *)pair fd:(int)fd head:(BOOL)head range:(NSString *)range
         sequence:(long long)sequence discontinuity:(BOOL)discontinuity {
    if (head && !range) {
        sendText(fd, @"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: video/MP2T\r\n\r\n");
        return;
    }
    [pairLock lock];
    @synchronized(self) {
        if (stopped) {
            [pairLock unlock];
            return;
        }
    }
    PairOutput output = {self, fd, NO, NULL, 0};
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (range) output.temporary = rangeFile();
    TLContinuity local = {0};
    if (range) continuity.valid = 0;
    int result = range && !output.temporary ? TLWriteFailed :
        TLTransferPair(pair, stream.agent, connections, sendPair, &output, range ? &local : &continuity, sequence, discontinuity);
    if (result < 0) continuity.valid = 0;
    [pool drain];
    if (result > 0 && range) [self sendPairRange:&output range:range head:head];
    if (output.temporary) fclose(output.temporary);
    [pairLock unlock];
    if (result < 0 && (result != TLWriteFailed || range)) {
        if (result == TLVideoHTTP || result == TLAudioHTTP) TLImportantLog(@"HLS segment failed: %s", TLPairResult(result));
        if (!output.started) [self fail:fd code:502];
        else @synchronized(self) { failed = YES; }
    } else TLLog(@"HLS segment result=%s", TLPairResult(result));
}

- (NSData *)playlistBody:(BOOL)audio {
    [playlistLock lock];
    TLPlaylist *list = audio ? audioList : videoList;
    if (list && !list.ended && [NSDate timeIntervalSinceReferenceDate] - refreshed >= 2) {
        if (TLLoadPlaylists(stream, nil) > 0) {
            [videoList release];
            [audioList release];
            videoList = [stream.videoList retain];
            audioList = [stream.audioList retain];
            list = audio ? audioList : videoList;
            refreshed = [NSDate timeIntervalSinceReferenceDate];
        } else list = nil;
    }
    NSData *data = [[list.body retain] autorelease];
    [playlistLock unlock];
    return data;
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
    if ([key isEqualToString:@"pending"]) return [self redirectPending:fd];
    [resolution lock];
    BOOL available = stream != nil;
    [resolution unlock];
    if (!available) return [self fail:fd code:404];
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
        NSData *body = nil;
        if ([key isEqualToString:@"master.m3u8"] && stream.audio && !pairLock) {
            NSString *text = [NSString stringWithFormat:@"#EXTM3U\n#EXT-X-VERSION:4\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Original\",DEFAULT=YES,AUTOSELECT=YES,URI=\"%@audio.m3u8\"\n%@\n%@video.m3u8\n", prefix, stream.variant, prefix];
            body = [text dataUsingEncoding:NSUTF8StringEncoding];
        } else if ([key isEqualToString:@"video.m3u8"]) body = [self playlistBody:NO];
        else if ([key isEqualToString:@"audio.m3u8"] && stream.audio && !pairLock) body = [self playlistBody:YES];
        else return [self fail:fd code:404];
        if (!body) return [self fail:fd code:502];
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
    else if (stream.variant && [key hasSuffix:@".ts"]) {
        BOOL audio = [key hasPrefix:@"a"];
        NSString *number = [key substringFromIndex:pairLock ? 0 : 1];
        long long sequence = [number longLongValue];
        NSString *expected = [NSString stringWithFormat:@"%@%lld.ts", pairLock ? @"" : audio ? @"a" : @"v", sequence];
        if (![key isEqualToString:expected]) return [self fail:fd code:404];
        [playlistLock lock];
        url = [(audio ? audioList : videoList) URLForSequence:sequence];
        NSArray *pair = nil;
        BOOL discontinuity = [videoList discontinuityAt:sequence];
        if (pairLock && url) {
            long long sound = videoList.ended ? audioList.sequence + (sequence-videoList.sequence) : sequence;
            NSURL *track = [audioList URLForSequence:sound];
            if (track) pair = [NSArray arrayWithObjects:url, track, nil];
            if (!head && videoList.ended && sequence == videoList.sequence+(long long)videoList.count-1)
                @synchronized(self) { requestedLastSegment = YES; }
        }
        [playlistLock unlock];
        if (pairLock) {
            if (!pair) return [self fail:fd code:404];
            return [self servePair:pair fd:fd head:head range:range sequence:sequence discontinuity:discontinuity];
        }
    }
    if (!url) return [self fail:fd code:404];
    if (range) [fields setObject:range forKey:@"Range"];
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    TLHTTP *http = stream.variant && !head ? [TLHTTP segment:url headers:fields pool:connections] :
                                            [TLHTTP open:url method:method headers:fields body:nil];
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
    n = 0;
    while (remaining != 0) {
        int size = remaining < 0 ? 4096 : (int)MIN(remaining, 4096LL);
        n = [http read:buffer length:size];
        if (n < 0) {
            @synchronized(self) { failed = YES; }
            TLImportantLog(@"proxy upstream read failed code=%d", n);
            break;
        }
        if (!n) break;
        if (!sendAll(fd, buffer, n)) return;
        sent += n;
        if (remaining > 0) remaining -= n;
        @synchronized(self) {
            bytes += n;
            if (stopped) break;
        }
    }
    if (stream.variant && n >= 0) [http recycle:connections];
    TLLog(@"proxy %@ transfer bytes=%llu elapsed=%ldms", kind, sent, TLMillisSince(start));
}
@end
