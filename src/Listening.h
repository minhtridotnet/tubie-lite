#import "Media.h"
#import <AudioToolbox/AudioQueue.h>
#import <AudioToolbox/AudioFileStream.h>

@class TLListening, TLConnectionPool, TLAudioCache;
@interface TLAudioCache : NSObject {
    TLStream *source;
    NSCondition *gate;
    int file, size, status;
    BOOL cancelled, streaming;
    NSUInteger firstSegment, writing;
    NSMutableData *index;
}
- (id)initWithStream:(TLStream *)stream position:(double)seconds;
- (void)cancel;
- (BOOL)complete;
- (BOOL)reusable;
@end
@protocol TLListeningDelegate <NSObject>
- (void)audioReady:(TLListening *)source;
- (void)audioBufferChanged:(TLListening *)source;
- (void)audioEnded:(TLListening *)source;
@end

@interface TLListening : NSObject {
    id<TLListeningDelegate> delegate;
    TLStream *stream;
    TLAudioCache *cache;
    double skipSeconds;
    TLPlaylist *list;
    TLConnectionPool *connections;
    NSCondition *gate;
    AudioFileStreamID parser;
    AudioQueueRef queue;
    AudioQueueBufferRef freeBuffers[3], filling;
    AudioStreamPacketDescription packets[32];
    int freeCount, packetCount;
    BOOL stopped, paused, started, priming;
    OSStatus error;
    double rate, offset, duration;
    long long sequence;
}
@property(nonatomic,readonly) double duration;
@property(nonatomic,readonly) OSStatus error;
- (id)initWithStream:(TLStream *)source position:(double)seconds cache:(TLAudioCache *)buffer delegate:(id<TLListeningDelegate>)target;
- (void)startPaused:(BOOL)pause;
- (void)prime;
- (void)setPaused:(BOOL)pause;
- (double)position;
- (BOOL)buffering;
- (void)stop;
@end
