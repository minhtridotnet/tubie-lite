#import "Media.h"

typedef enum {
    TLFeed, TLSearch, TLShorts, TLSuggest, TLDetail, TLComments, TLPlay, TLRetryHLS, TLThumbnail
} TLAction;

@class TLJob;
@protocol TLJobDelegate <NSObject>
- (void)job:(TLJob *)job finished:(id)result;
@end

@interface TLJob : NSObject {
    TLAction action;
    NSString *input;
    id<TLJobDelegate> delegate;
    BOOL forceHLS, cancelled;
    NSTimeInterval queued;
    id result;
}
@property(nonatomic,readonly) TLAction action;
@property(nonatomic,readonly) NSString *input;
+ (TLJob *)start:(TLAction)action input:(NSString *)input delegate:(id<TLJobDelegate>)delegate;
- (void)cancel;
@end

BOOL TLVideoID(NSString *value);
NSArray *TLVideos(TLJSON *json, int root, BOOL shortsOnly);
