#import "Listening.h"
#import "HTTP.h"
#import "Paired.h"
#import "Diagnostics.h"
#include <string.h>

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

- (id)initWithStream:(TLStream *)source position:(double)seconds delegate:(id<TLListeningDelegate>)target {
    if ((self = [super init])) {
        stream = [source retain];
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
    [list release];
    [gate release];
    [super dealloc];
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
}

- (void)setPaused:(BOOL)pause {
    [gate lock];
    paused = pause;
    if (queue && started) {
        if (paused) AudioQueuePause(queue);
        else AudioQueueStart(queue, NULL);
    }
    [gate broadcast];
    [gate unlock];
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
    [gate broadcast];
    [gate unlock];
}

- (void)ready:(id)unused {
    [delegate audioReady:self];
}

- (void)enqueue {
    if (!filling || error || stopped) return;
    error = AudioQueueEnqueueBuffer(queue, filling, packetCount, packets);
    filling = NULL;
    packetCount = 0;
    if (!error && !started) {
        started = YES;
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
        if (filling && (packetCount == 32 || filling->mAudioDataByteSize + size > 16384)) [self enqueue];
        while (!stopped && !error && !filling && (!freeCount || paused)) [gate wait];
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
    double total = [list duration];
    double start = offset;
    sequence = [list sequenceForTime:&start];
    if (!list.ended && list.count > 3) sequence += list.count - 3;
    [gate lock];
    duration = total;
    offset = start;
    [gate unlock];
    error = AudioFileStreamOpen(self, property, received, kAudioFileAAC_ADTSType, &parser);
    NSDictionary *fields = [NSDictionary dictionaryWithObject:stream.agent forKey:@"User-Agent"];
    int misses = 0;
    while (!error) {
        [gate lock];
        while (paused && !stopped) [gate wait];
        BOOL done = stopped;
        [gate unlock];
        if (done) break;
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
    while (!stopped && !error && freeCount < 3) [gate wait];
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
