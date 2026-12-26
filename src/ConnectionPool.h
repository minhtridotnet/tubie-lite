#import <Foundation/Foundation.h>

@protocol TLConnection <NSObject>
- (NSURL *)url;
- (BOOL)canReuse;
- (BOOL)stillOpen;
@end

@interface TLConnectionPool : NSObject {
    NSMutableArray *idle;
    BOOL closed;
}
// A checked-out connection belongs to the caller until it is returned.
- (id)take:(NSURL *)target;
- (void)put:(id<TLConnection>)connection;
- (void)clear;
- (void)close;
@end
