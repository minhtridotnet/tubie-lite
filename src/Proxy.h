#import "Media.h"

@interface TLProxy : NSObject {
    int listener, workers;
    BOOL stopped;
    NSString *prefix;
    TLStream *stream;
    NSMutableDictionary *segments;
    NSUInteger requests;
    unsigned long long bytes;
}
- (NSURL *)start:(TLStream *)source;
- (void)stop;
- (NSString *)statistics;
@end
