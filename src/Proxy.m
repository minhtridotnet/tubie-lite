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

static void logHeaders(NSData *response) {
    if (!TLLogEnabled(NO)) return;
    const unsigned char *bytes = [response bytes];
    NSUInteger limit = MIN([response length], (NSUInteger)512);
    for (NSUInteger i = 0; i+4 <= limit; i++) {
        if (memcmp(bytes+i, "\r\n\r\n", 4)) continue;
        NSString *headers = [[[NSString alloc] initWithBytes:bytes length:i encoding:NSASCIIStringEncoding] autorelease];
        TLLog(@"proxy sent %@", [headers stringByReplacingOccurrencesOfString:@"\r\n" withString:@" | "]);
        return;
    }
}

static BOOL sendText(int fd, NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    BOOL sent = sendAll(fd, [data bytes], (int)[data length]);
    if (sent) logHeaders(data);
    return sent;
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
    @synchronized(self) { return finiteVideo && !requestedLastSegment; }
}

- (NSURL *)start:(TLStream *)source bufferSegments:(BOOL)buffer {
    bufferSegments = buffer;
    if (!source) return nil;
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
    playlistLock = [[NSLock alloc] init];
    route = [[NSString alloc] initWithFormat:@"/%08x%08x/", arc4random(), arc4random()];
    prefix = [[NSString alloc] initWithFormat:@"http://127.0.0.1:%u%@", ntohs(address.sin_port), route];
    stream = [source retain];
    if (stream.variant) connections = [[TLConnectionPool alloc] init];
    if (stream.legacy && stream.audio) pairLock = [[NSLock alloc] init];
    videoList = [stream.videoList retain];
    audioList = [stream.audioList retain];
    finiteVideo = videoList.ended;
    refreshed = [NSDate timeIntervalSinceReferenceDate];
    [NSThread detachNewThreadSelector:@selector(acceptRequests) toTarget:self withObject:nil];
    BOOL master = stream.audio && !pairLock;
    NSString *file = stream.variant ? (master ? @"master.m3u8" : @"video.m3u8") : @"video.mp4";
    TLLog(@"proxy listening port=%u type=%@", ntohs(address.sin_port), file);
    return [NSURL URLWithString:[prefix stringByAppendingString:file]];
}

- (NSURL *)audioURL {
    if (!stream.audio || !stream.audioFormat) return nil;
    return [NSURL URLWithString:[prefix stringByAppendingString:@"audio.m3u8"]];
}

- (void)clearConnections {
    [connections clear];
}

- (void)stop {
    [connections close];
    @synchronized(self) {
        if (!stopped && prefix) shutdown(listener, SHUT_RDWR);
        stopped = YES;
    }
}

- (void)dealloc {
    [stream release];
    [playlistLock release];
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

typedef struct {
    TLProxy *proxy;
    int fd;
    BOOL started;
    FILE *temporary;
    long long length, delivered;
    NSArray *pair;
    long long sequence;
    BOOL discontinuity;
    TLWriteBytes bufferWrite;
    void *buffer;
} PairOutput;

static FILE *segmentFile(void) {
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
    if (output->bufferWrite) return output->bufferWrite(output->buffer, data, count);
    if (!output->started) {
        output->started = YES;
        if (!sendText(output->fd, @"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: video/MP2T\r\n\r\n")) return 0;
    }
    if (!sendAll(output->fd, data, count)) return 0;
    output->delivered += count;
    @synchronized(self) { bytes += count; }
    return 1;
}

static int sendPair(void *context, const void *data, int count) {
    PairOutput *output = context;
    return [output->proxy sendPair:output data:data count:count];
}

- (int)producePair:(PairOutput *)output state:(TLContinuity *)state {
    @synchronized(self) { if (stopped) return TLWriteFailed; }
    return TLTransferPair(output->pair, stream.agent, connections, sendPair, output, state,
                          output->sequence, output->discontinuity, stream.tier == TLHighHD);
}

static int bufferPair(void *context, TLWriteBytes writeBytes, void *destination, TLContinuity *state) {
    PairOutput *output = context;
    output->bufferWrite = writeBytes;
    output->buffer = destination;
    int result = [output->proxy producePair:output state:state];
    output->bufferWrite = NULL;
    output->buffer = NULL;
    return result;
}

- (BOOL)sendBufferedPair:(PairOutput *)output range:(NSString *)range head:(BOOL)head {
    long long start, length;
    NSString *headers = TLSegmentHeaders(output->length, range, &start, &length);
    if (start && fseek(output->temporary, (long)start, SEEK_SET)) return NO;
    @synchronized(self) { if (stopped) return NO; }
    output->started = YES;
    if (!sendText(output->fd, headers)) return NO;
    if (head) return YES;
    char buffer[4096];
    while (length > 0) {
        @synchronized(self) { if (stopped) return NO; }
        size_t count = fread(buffer, 1, (size_t)MIN(length, 4096LL), output->temporary);
        if (!count || !sendAll(output->fd, buffer, (int)count)) return NO;
        length -= count;
        output->delivered += count;
        @synchronized(self) { bytes += count; }
    }
    return YES;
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
    PairOutput output = {.proxy=self, .fd=fd, .pair=pair, .sequence=sequence, .discontinuity=discontinuity};
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    TLContinuity local = {0};
    if (range) continuity.valid = 0;
    int result;
    BOOL buffered = range || bufferSegments;
    if (buffered) {
        output.temporary = segmentFile();
        result = TLStageSegment(output.temporary, bufferPair, &output, range ? &local : &continuity, &output.length);
        if (result > 0 && ![self sendBufferedPair:&output range:range head:head]) result = TLWriteFailed;
        if (output.temporary) fclose(output.temporary);
        output.temporary = NULL;
        if (result == TLStorageFailed && !range) {
            // The staged attempt sent no headers and left continuity untouched.
            TLImportantLog(@"HLS temporary storage failed sequence=%lld, retrying as stream", sequence);
            [pool drain];
            pool = [[NSAutoreleasePool alloc] init];
            buffered = NO;
            result = [self producePair:&output state:&continuity];
        }
    } else result = [self producePair:&output state:&continuity];
    if (result < 0) continuity.valid = 0;
    [pool drain];
    [pairLock unlock];
    if (result < 0 && (result != TLWriteFailed || range)) {
        if (result == TLVideoHTTP || result == TLAudioHTTP) TLImportantLog(@"HLS segment failed: %s", TLPairResult(result));
        if (!output.started) [self fail:fd code:502];
        else @synchronized(self) { failed = YES; }
    }
    TLLog(@"HLS segment sequence=%lld mode=%@ length=%lld delivered=%lld result=%s", sequence,
          range ? @"range" : buffered ? @"buffered" : @"stream",
          buffered ? output.length : -1LL, output.delivered, TLPairResult(result));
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
    NSString *range = nil;
    for (NSString *line in lines)
        if ([[line lowercaseString] hasPrefix:@"range:"])
            range = [[line substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (range && !TLValidRange(range)) return [self fail:fd code:416];
    BOOL packed = [key hasSuffix:@".aac"];
    BOOL segment = packed || [key hasSuffix:@".ts"];
    NSString *kind = [key hasSuffix:@".m3u8"] ? @"playlist" : segment ? @"segment" : @"mp4";
    if ([key isEqualToString:@"master.m3u8"]) kind = @"master playlist";
    else if ([key isEqualToString:@"video.m3u8"]) kind = @"video playlist";
    else if ([key isEqualToString:@"audio.m3u8"]) kind = @"audio playlist";
    else if (segment) kind = [key hasPrefix:@"a"] ? @"audio segment" : @"video segment";
    TLLog(@"proxy %@ %@ range=%@", method, kind, range ?: @"none");
    NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithObject:stream.agent forKey:@"User-Agent"];
    if ([key hasSuffix:@".m3u8"] && stream.variant) {
        NSData *body = nil;
        if ([key isEqualToString:@"master.m3u8"] && stream.audio && !pairLock) {
            NSString *text = [NSString stringWithFormat:@"#EXTM3U\n#EXT-X-VERSION:4\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Original\",DEFAULT=YES,AUTOSELECT=YES,URI=\"%@audio.m3u8\"\n%@\n%@video.m3u8\n", prefix, stream.variant, prefix];
            body = [text dataUsingEncoding:NSUTF8StringEncoding];
        } else if ([key isEqualToString:@"video.m3u8"]) body = [self playlistBody:NO];
        else if ([key isEqualToString:@"audio.m3u8"] && stream.audio && (!pairLock || stream.audioFormat)) body = [self playlistBody:YES];
        else return [self fail:fd code:404];
        if (!body) return [self fail:fd code:502];
        long long offset, length;
        if (range && !TLRange(range, [body length], &offset, &length)) {
            TLLog(@"proxy %@ response=416 total=%lu", kind, (unsigned long)[body length]);
        } else {
            TLLog(@"proxy %@ response=%d total=%lu", kind, range ? 206 : 200, (unsigned long)[body length]);
        }
        NSData *response = TLPlaylistResponse(body, range, head);
        if (sendAll(fd, [response bytes], (int)[response length])) logHeaders(response);
        return;
    }
    NSURL *url = nil;
    if (!stream.variant && [key isEqualToString:@"video.mp4"]) url = stream.url;
    else if (stream.variant && segment) {
        BOOL audio = [key hasPrefix:@"a"];
        BOOL paired = pairLock && !audio;
        if (packed != (audio && stream.audioFormat == TLPairPackedAAC)) return [self fail:fd code:404];
        NSString *number = [key substringFromIndex:paired ? 0 : 1];
        long long sequence = [number longLongValue];
        NSString *expected = [NSString stringWithFormat:@"%@%lld.%@", paired ? @"" : audio ? @"a" : @"v", sequence, packed ? @"aac" : @"ts"];
        if (![key isEqualToString:expected]) return [self fail:fd code:404];
        [playlistLock lock];
        url = [(audio ? audioList : videoList) URLForSequence:sequence];
        NSArray *pair = nil;
        BOOL discontinuity = [videoList discontinuityAt:sequence];
        if (TLLogEnabled(NO))
            TLLog(@"HLS request sequence=%lld duration=%.3f discontinuity=%d", sequence,
                  [(audio ? audioList : videoList) durationAt:sequence], discontinuity);
        if (!audio && url && !head && videoList.ended && sequence == videoList.sequence+(long long)videoList.count-1) {
            @synchronized(self) { requestedLastSegment = YES; }
            TLLog(@"Final video segment requested index=%lld duration=%.3f", sequence, [videoList durationAt:sequence]);
        }
        if (paired && url) {
            long long sound = videoList.ended ? audioList.sequence + (sequence-videoList.sequence) : sequence;
            NSURL *track = [audioList URLForSequence:sound];
            if (track) pair = [NSArray arrayWithObjects:url, track, nil];
        }
        [playlistLock unlock];
        if (paired) {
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
    NSMutableString *response = [NSMutableString stringWithFormat:@"HTTP/1.1 %@\r\nConnection: close\r\nContent-Type: %@\r\nAccept-Ranges: bytes\r\n", status, packed ? @"audio/aac" : stream.variant ? @"video/MP2T" : @"video/mp4"];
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
    if (remaining > 0 && n == 0) {
        @synchronized(self) { if (!stopped) failed = YES; }
        TLImportantLog(@"Proxy truncated response missing=%lld bytes", remaining);
    }
    if (stream.variant && n >= 0) [http recycle:connections];
    TLLog(@"proxy %@ transfer bytes=%llu elapsed=%ldms", kind, sent, TLMillisSince(start));
}
@end
