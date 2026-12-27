#import "Media.h"
#import <AudioToolbox/AudioQueue.h>
#import <AudioToolbox/AudioFileStream.h>

@class TLListening, TLConnectionPool;
@protocol TLListeningDelegate <NSObject>
- (void)audioReady:(TLListening *)source;
- (void)audioEnded:(TLListening *)source;
@end

@interface TLListening : NSObject {
    id<TLListeningDelegate> delegate;
    TLStream *stream;
    TLPlaylist *list;
    TLConnectionPool *connections;
    NSCondition *gate;
    AudioFileStreamID parser;
    AudioQueueRef queue;
    AudioQueueBufferRef freeBuffers[3], filling;
    AudioStreamPacketDescription packets[32];
    int freeCount, packetCount;
    BOOL stopped, paused, started;
    OSStatus error;
    double rate, offset, duration;
    long long sequence;
}
@property(nonatomic,readonly) double duration;
@property(nonatomic,readonly) OSStatus error;
- (id)initWithStream:(TLStream *)source position:(double)seconds delegate:(id<TLListeningDelegate>)target;
- (void)startPaused:(BOOL)pause;
- (void)setPaused:(BOOL)pause;
- (double)position;
- (void)stop;
@end
