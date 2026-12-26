#import "Media.h"

@class TLConnectionPool;

@interface TLProxy : NSObject {
    int listener, workers;
    BOOL stopped, failed, requestedLastSegment;
    NSString *prefix, *route;
    BOOL finitePair;
    NSTimeInterval refreshed;
    TLStream *stream;
    NSLock *playlistLock;
    NSCondition *resolution;
    NSString *mediaRoute;
    TLPlaylist *videoList, *audioList;
    NSLock *pairLock;
    TLContinuity continuity;
    TLConnectionPool *connections;
    NSUInteger requests;
    unsigned long long bytes;
}
- (NSURL *)start:(TLStream *)source;
- (BOOL)publish:(TLStream *)source;
- (void)stop;
- (void)clearConnections;
- (NSString *)statistics;
- (BOOL)failed;
- (BOOL)sentMedia;
- (BOOL)endedEarly;
@end
