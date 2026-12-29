#import "Listening.h"
#import <UIKit/UIKit.h>
#import "HTTP.h"
#import "Paired.h"
#import "Diagnostics.h"
#include <string.h>
#include <unistd.h>
#include <stdlib.h>

@interface TLAudioCache ()
- (BOOL)writeBytes:(const void *)data length:(int)length;
- (int)readSegment:(long long)number offset:(int)offset data:(void *)bytes length:(int)length;
- (void)wake;
@end

static int readAudio(void *input, void *data, int length);

static int storeFrame(void *context, const void *bytes, int length) {
    return [(TLAudioCache *)context writeBytes:bytes length:length];
}

typedef struct {
    int offset, length;
    BOOL finished;
} TLCachedSegment;

@implementation TLAudioCache
- (id)initWithStream:(TLStream *)stream position:(double)position {
    if ((self = [super init])) {
        TLPlaylist *list = stream.audioList ?: stream.videoList;
        double seconds = stream.directAudio ? stream.seconds : [list duration];
        int system = [[[UIDevice currentDevice] systemVersion] intValue];
        file = -1;
        if (TLPreloadAudio(system, seconds, !stream.directAudio && !list.ended)) {
            NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"tubie-aac-XXXXXX"];
            char *name = strdup([path fileSystemRepresentation]);
            if (name) {
                file = mkstemp(name);
                if (file >= 0 && unlink(name)) {
                    close(file);
                    file = -1;
                }
                free(name);
            }
        }
        if (file < 0) {
            [self release];
            return nil;
        }
        gate = [[NSCondition alloc] init];
        NSUInteger count = stream.directAudio ? 1 : list.count;
        if (!count || count > 65536) {
            [self release];
            return nil;
        }
        firstSegment = stream.directAudio ? 0 : [list sequenceForTime:&position] - list.sequence;
        index = [[NSMutableData alloc] initWithLength:count * sizeof(TLCachedSegment)];
        source = [stream retain];
        [NSThread detachNewThreadSelector:@selector(download:) toTarget:self withObject:nil];
    }
    return self;
}

- (void)dealloc {
    if (file >= 0) close(file);
    [index release];
    [gate release];
    [source release];
    [super dealloc];
}

- (void)wake {
    [gate lock];
    [gate broadcast];
    [gate unlock];
}

- (void)cancel {
    [gate lock];
    cancelled = YES;
    [gate broadcast];
    [gate unlock];
}

- (BOOL)reusable {
    [gate lock];
    BOOL valid = !streaming && !cancelled && status >= 0;
    [gate unlock];
    return valid;
}

- (BOOL)complete {
    [gate lock];
    BOOL done = status > 0 && !streaming;
    [gate unlock];
    return done;
}

- (BOOL)writeBytes:(const void *)data length:(int)length {
    [gate lock];
    BOOL ok = !cancelled && TLCacheFits(size, length) && write(file, data, length) == length;
    if (ok) {
        size += length;
        ((TLCachedSegment *)[index mutableBytes])[writing].length += length;
    } else if (!cancelled) {
        streaming = YES;
        TLImportantLog(@"Audio cache unavailable, switching to streaming");
    }
    [gate broadcast];
    [gate unlock];
    return ok;
}

- (int)readSegment:(long long)number offset:(int)offset data:(void *)bytes length:(int)length {
    TLPlaylist *list = source.audioList ?: source.videoList;
    NSUInteger i = source.directAudio ? 0 : (NSUInteger)(number-list.sequence);
    if (i >= [index length]/sizeof(TLCachedSegment)) return TLTruncated;
    [gate lock];
    const TLCachedSegment *part = (const TLCachedSegment *)[index bytes] + i;
    if (offset >= part->length && !part->finished && !status && !cancelled && !streaming)
        [gate waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    int n = MIN(length, part->length-offset);
    if (cancelled) n = TLTruncated;
    else if (n > 0) {
        if (pread(file, bytes, n, part->offset+offset) != n) n = TLStorageFailed;
    } else if (part->finished) n = -1;
    else if (streaming) n = TLStorageFailed;
    else if (status) n = TLTruncated;
    [gate unlock];
    return n;
}

- (void)download:(id)unused {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    TLConnectionPool *connections = [[TLConnectionPool alloc] init];
    TLPlaylist *list = source.audioList ?: source.videoList;
    NSDictionary *fields = [NSDictionary dictionaryWithObject:source.agent forKey:@"User-Agent"];
    int result = 0;
    NSUInteger count = source.directAudio ? 1 : list.count;
    for (NSUInteger i = 0; i < count; i++) {
        [gate lock];
        BOOL stop = cancelled;
        // Start at the requested segment. Fill the earlier part for replay afterwards.
        writing = (firstSegment+i) % count;
        ((TLCachedSegment *)[index mutableBytes])[writing].offset = size;
        [gate unlock];
        if (stop) break;
        NSAutoreleasePool *segment = [[NSAutoreleasePool alloc] init];
        NSURL *url = source.directAudio ? source.url : [list URLForSequence:list.sequence+writing];
        TLHTTP *http = url ? [TLHTTP segment:url headers:fields pool:connections] : nil;
        result = TLAudioHTTP;
        if (http.status == 200 && source.directAudio) {
            unsigned char data[4096];
            int n;
            while ((n = [http read:data length:sizeof(data)]) > 0 && [self writeBytes:data length:n]) {}
            result = n == 0 ? 1 : TLAudioHTTP;
        } else if (http.status == 200) {
            result = TLExtractAAC(readAudio, http, storeFrame, self);
        }
        if (result > 0) [http recycle:connections];
        [segment drain];
        if (result <= 0) break;
        [gate lock];
        ((TLCachedSegment *)[index mutableBytes])[writing].finished = YES;
        [gate broadcast];
        [gate unlock];
    }
    [gate lock];
    status = size && result > 0 && !cancelled && !streaming ? 1 : result < 0 ? result : TLTruncated;
    TLImportantLog(@"audio preload bytes=%d status=%d", size, status);
    [gate broadcast];
    [gate unlock];
    [connections close];
    [connections release];
    [pool drain];
}
@end

@interface TLListening ()
- (void)configure;
- (void)recycle:(AudioQueueBufferRef)buffer;
- (void)append:(const unsigned char *)bytes length:(UInt32)length count:(UInt32)count
  descriptions:(AudioStreamPacketDescription *)descriptions;
- (BOOL)parsing:(const void *)bytes length:(int)length;
@end

static void property(void *context, AudioFileStreamID file, AudioFileStreamPropertyID idValue, UInt32 *flags) {
    if (idValue == kAudioFileStreamProperty_ReadyToProducePackets) [(TLListening *)context configure];
}

static void received(void *context, UInt32 bytes, UInt32 count, const void *data,
                     AudioStreamPacketDescription *descriptions) {
    [(TLListening *)context append:data length:bytes count:count descriptions:descriptions];
}

static void returned(void *context, AudioQueueRef queue, AudioQueueBufferRef buffer) {
    [(TLListening *)context recycle:buffer];
}

static int readAudio(void *input, void *data, int length) {
    return [(TLHTTP *)input read:data length:length];
}

static int parseFrame(void *context, const void *bytes, int length) {
    return [(TLListening *)context parsing:bytes length:length];
}

@implementation TLListening
@synthesize error;

- (double)duration {
    [gate lock];
    double seconds = duration;
    [gate unlock];
    return seconds;
}

- (id)initWithStream:(TLStream *)source position:(double)seconds cache:(TLAudioCache *)buffer delegate:(id<TLListeningDelegate>)target {
    if ((self = [super init])) {
        stream = [source retain];
        cache = [buffer retain];
        list = [(source.audioList ?: source.videoList) retain];
        gate = [[NSCondition alloc] init];
        connections = [[TLConnectionPool alloc] init];
        delegate = target;
        offset = seconds;
    }
    return self;
}

- (void)dealloc {
    [connections release];
    [stream release];
    [cache release];
    [list release];
    [gate release];
    [super dealloc];
}

- (void)prime {
    priming = YES;
    [self startPaused:YES];
}

- (void)startPaused:(BOOL)pause {
    paused = pause;
    [NSThread detachNewThreadSelector:@selector(run:) toTarget:self withObject:nil];
}

- (void)stop {
    delegate = nil;
    [gate lock];
    stopped = YES;
    if (queue) AudioQueuePause(queue);
    [gate broadcast];
    [gate unlock];
    [connections close];
    [cache wake];
}

- (void)setPaused:(BOOL)pause {
    [gate lock];
    paused = pause;
    priming = NO;
    if (queue && started) {
        if (paused) AudioQueuePause(queue);
        else {
            OSStatus status = AudioQueueStart(queue, NULL);
            if (status) {
                error = status;
                TLImportantLog(@"audio queue resume failed code=%ld", (long)status);
            }
        }
    }
    [gate broadcast];
    [gate unlock];
}

- (BOOL)buffering {
    [gate lock];
    BOOL waiting = !stopped && !paused && (!started || freeCount == 3);
    [gate unlock];
    return waiting;
}

- (double)position {
    [gate lock];
    AudioTimeStamp stamp = {0};
    double time = offset;
    if (queue && rate > 0 && !AudioQueueGetCurrentTime(queue, NULL, &stamp, NULL) &&
        (stamp.mFlags & kAudioTimeStampSampleTimeValid) && stamp.mSampleTime > 0)
        time += stamp.mSampleTime/rate;
    [gate unlock];
    return time;
}

- (void)configure {
    [gate lock];
    if (!queue && !stopped) {
        AudioStreamBasicDescription format = {0};
        UInt32 size = sizeof(format);
        error = AudioFileStreamGetProperty(parser, kAudioFileStreamProperty_DataFormat, &size, &format);
        if (!error && format.mFormatID != kAudioFormatMPEG4AAC && format.mFormatID != kAudioFormatMPEG4AAC_HE)
            error = TLBadAudio;
        if (!error) error = AudioQueueNewOutput(&format, returned, self, NULL, NULL, 0, &queue);
        if (!error) {
            rate = format.mSampleRate;
            unsigned char cookie[256];
            size = sizeof(cookie);
            if (!AudioFileStreamGetProperty(parser, kAudioFileStreamProperty_MagicCookieData, &size, cookie))
                error = AudioQueueSetProperty(queue, kAudioQueueProperty_MagicCookie, cookie, size);
        }
        while (!error && freeCount < 3) {
            error = AudioQueueAllocateBuffer(queue, 16384, &freeBuffers[freeCount]);
            if (!error) freeCount++;
        }
    }
    [gate unlock];
}

- (void)recycle:(AudioQueueBufferRef)buffer {
    [gate lock];
    if (freeCount < 3) freeBuffers[freeCount++] = buffer;
    if (freeCount == 3 && !stopped && !paused)
        [self performSelectorOnMainThread:@selector(bufferChanged:) withObject:nil waitUntilDone:NO];
    [gate broadcast];
    [gate unlock];
}

- (void)bufferChanged:(id)unused {
    [delegate audioBufferChanged:self];
}

- (void)ready:(id)unused {
    [delegate audioReady:self];
}

- (void)enqueue {
    if (!filling || error || stopped) return;
    BOOL resuming = started && freeCount == 2;
    error = AudioQueueEnqueueBuffer(queue, filling, packetCount, packets);
    filling = NULL;
    packetCount = 0;
    if (!error && resuming)
        [self performSelectorOnMainThread:@selector(bufferChanged:) withObject:nil waitUntilDone:NO];
    if (!error && !started) {
        started = YES;
        priming = NO;
        if (!paused) error = AudioQueueStart(queue, NULL);
        if (!error) [self performSelectorOnMainThread:@selector(ready:) withObject:nil waitUntilDone:NO];
    }
}

- (void)append:(const unsigned char *)bytes length:(UInt32)length count:(UInt32)count
  descriptions:(AudioStreamPacketDescription *)descriptions {
    [gate lock];
    if (!queue || !descriptions) error = TLBadAudio;
    for (UInt32 i = 0; i < count && !error && !stopped; i++) {
        AudioStreamPacketDescription packet = descriptions[i];
        UInt32 size = packet.mDataByteSize;
        if (packet.mStartOffset < 0 || packet.mStartOffset > length || size > length-packet.mStartOffset ||
            size > 16384 || !size) {
            error = TLBadAudio;
            break;
        }
        if (skipSeconds > 0 && rate > 0) {
            skipSeconds -= (packet.mVariableFramesInPacket ?: 1024)/rate;
            continue;
        }
        if (filling && (packetCount == 32 || filling->mAudioDataByteSize + size > 16384)) [self enqueue];
        while (!stopped && !error && !filling && (!freeCount || (paused && !priming))) [gate wait];
        if (stopped || error) break;
        if (!filling) {
            filling = freeBuffers[--freeCount];
            filling->mAudioDataByteSize = 0;
        }
        UInt32 pos = filling->mAudioDataByteSize;
        memcpy((unsigned char *)filling->mAudioData+pos, bytes+packet.mStartOffset, size);
        packet.mStartOffset = pos;
        packets[packetCount++] = packet;
        filling->mAudioDataByteSize += size;
    }
    [gate unlock];
}

- (BOOL)parsing:(const void *)bytes length:(int)length {
    [gate lock];
    BOOL active = !stopped && !error;
    [gate unlock];
    if (!active) return NO;
    OSStatus status = AudioFileStreamParseBytes(parser, length, bytes, 0);
    if (status) error = status;
    return !error;
}

- (void)ended:(id)unused {
    [delegate audioEnded:self];
}

- (void)run:(id)unused {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    double total = stream.directAudio ? stream.seconds : [list duration];
    [gate lock];
    duration = total;
    if (total > 0 && offset >= total) offset = MAX(0, total-0.1);
    double requested = offset;
    [gate unlock];
    double start = requested;
    sequence = [list sequenceForTime:&start];
    int cursor = 0;
    // Start at the closest segment, discarding only the frames before the requested time.
    skipSeconds = stream.directAudio ? requested : MAX(0, requested-start);
    TLLog(@"audio start position=%.2f segment=%.2f index=%lld cache=%d", requested, start, sequence, cache != nil);
    if (!list.ended && list.count > 3) sequence += list.count - 3;
    error = AudioFileStreamOpen(self, property, received,
                                stream.directAudio ? kAudioFileM4AType : kAudioFileAAC_ADTSType, &parser);
    NSDictionary *fields = [NSDictionary dictionaryWithObject:stream.agent forKey:@"User-Agent"];
    int misses = 0;
    BOOL useCache = cache != nil;
    while (!error) {
        [gate lock];
        while (paused && !priming && !stopped) [gate wait];
        BOOL done = stopped;
        [gate unlock];
        if (done) break;
        if (useCache) {
            unsigned char data[4096];
            int n = [cache readSegment:sequence offset:cursor data:data length:sizeof(data)];
            if (n > 0) {
                cursor += n;
                [self parsing:data length:n];
            } else if (n == -1) {
                [gate lock];
                [self enqueue];
                [gate unlock];
                if (stream.directAudio || ++sequence >= list.sequence+(long long)list.count) break;
                cursor = 0;
            } else if (n == TLStorageFailed && !cursor) {
                useCache = NO;
            } else if (n < 0) {
                error = n;
                break;
            }
            continue;
        }
        if (stream.directAudio) {
            TLHTTP *http = [TLHTTP open:stream.url method:@"GET" headers:fields body:nil];
            unsigned char data[4096];
            int n = -1;
            if (http.status == 200) {
                while ((n = [http read:data length:sizeof(data)]) > 0 && [self parsing:data length:n]) {}
            }
            if (n < 0) error = TLAudioHTTP;
            [gate lock];
            [self enqueue];
            [gate unlock];
            break;
        }
        NSAutoreleasePool *segment = [[NSAutoreleasePool alloc] init];
        if (sequence >= list.sequence+(long long)list.count) {
            if (list.ended) {
                [segment drain];
                break;
            }
            TLPlaylist *updated = TLRefreshAudio(stream);
            if (updated) {
                [list release];
                list = [updated retain];
                if (sequence < list.sequence) sequence = list.sequence;
            }
            if (sequence >= list.sequence+(long long)list.count) {
                if (++misses > 15) error = TLAudioHTTP;
                [gate lock];
                if (!stopped) [gate waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:2]];
                [gate unlock];
                [segment drain];
                continue;
            }
        }
        NSURL *url = [list URLForSequence:sequence];
        TLHTTP *http = url ? [TLHTTP segment:url headers:fields pool:connections] : nil;
        int result = http.status == 200 ? TLExtractAAC(readAudio, http, parseFrame, self) : TLAudioHTTP;
        if (result > 0) {
            [gate lock];
            [self enqueue];
            [gate unlock];
            [http recycle:connections];
            sequence++;
            misses = 0;
        } else if (!error) error = result;
        [segment drain];
    }
    [gate lock];
    if (!started && !error) error = TLBadAudio;
    while (!stopped && !error && paused) [gate wait];
    if (!stopped && !error && queue) {
        // A returned buffer can still be in the device's output pipeline.
        [gate unlock];
        OSStatus drain = AudioQueueStop(queue, FALSE);
        [gate lock];
        if (drain) error = drain;
        UInt32 running = 1;
        while (!stopped && !error && running) {
            UInt32 length = sizeof(running);
            error = AudioQueueGetProperty(queue, kAudioQueueProperty_IsRunning, &running, &length);
            if (running && !error) [gate waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        TLLog(@"Audio drain duration=%.2f segment=%lld status=%ld", duration, sequence, (long)error);
    }
    AudioQueueRef output = queue;
    queue = NULL;
    BOOL notify = !stopped;
    [gate unlock];
    if (output) {
        AudioQueueStop(output, YES);
        AudioQueueDispose(output, YES);
    }
    if (parser) AudioFileStreamClose(parser);
    [connections close];
    if (notify) [self performSelectorOnMainThread:@selector(ended:) withObject:nil waitUntilDone:NO];
    [pool drain];
}
@end
