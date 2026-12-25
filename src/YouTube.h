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
    BOOL forceHLS, cancelled, legacy;
    NSTimeInterval queued;
    id result;
    NSArray *candidates;
}
@property(nonatomic,readonly) TLAction action;
@property(nonatomic,readonly) NSString *input;
+ (TLJob *)start:(TLAction)action input:(NSString *)input delegate:(id<TLJobDelegate>)delegate;
+ (TLJob *)retry:(NSString *)input candidates:(NSArray *)variants delegate:(id<TLJobDelegate>)delegate;
- (void)cancel;
@end

BOOL TLVideoID(NSString *value);
typedef enum { TLAllVideos, TLShortsOnly, TLHomeVideos } TLVideoFilter;
NSArray *TLVideos(TLJSON *json, int root, TLVideoFilter filter);
