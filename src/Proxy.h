#import "Media.h"

@interface TLProxy : NSObject {
    int listener, workers;
    BOOL stopped, failed;
    NSString *prefix, *route;
    TLStream *stream;
    NSMutableDictionary *segments;
    NSLock *pairLock;
    NSUInteger requests;
    unsigned long long bytes;
}
- (NSURL *)start:(TLStream *)source;
- (void)stop;
- (NSString *)statistics;
- (BOOL)failed;
- (BOOL)sentMedia;
@end
