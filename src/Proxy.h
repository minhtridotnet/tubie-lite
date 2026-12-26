#import "Media.h"

@class TLConnectionPool;

@interface TLProxy : NSObject {
    int listener, workers;
    BOOL stopped, failed, requestedLastSegment;
    NSString *prefix, *route, *lastSegment;
    TLStream *stream;
    NSMutableDictionary *segments;
    NSLock *pairLock;
    TLConnectionPool *connections;
    NSUInteger requests;
    unsigned long long bytes;
}
- (NSURL *)start:(TLStream *)source;
- (void)stop;
- (void)clearConnections;
- (NSString *)statistics;
- (BOOL)failed;
- (BOOL)sentMedia;
- (BOOL)endedEarly;
@end
