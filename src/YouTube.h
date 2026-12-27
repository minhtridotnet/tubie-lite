#import "Media.h"

typedef enum {
    TLFeed, TLSearch, TLShorts, TLSuggest, TLDetail, TLComments, TLPlay, TLRetryHLS, TLThumbnail, TLRelated, TLPhonePoster, TLPadPoster
} TLAction;

@class TLJob;
@protocol TLJobDelegate <NSObject>
- (void)job:(TLJob *)job finished:(id)result;
@end

@interface TLJob : NSObject {
    TLAction action;
    NSString *input;
    id<TLJobDelegate> delegate;
    BOOL cancelled, legacy, showShorts, preferBaseline;
    NSTimeInterval queued;
    id result;
    NSArray *candidates;
    NSString *continuation;
    NSSet *excludedIDs;
    int playbackFailure, quality;
    BOOL liveHint;
    NSString *repairTemplate;
}
@property(nonatomic,readonly) TLAction action;
@property(nonatomic,readonly) NSString *input;
@property(nonatomic,readonly) int playbackFailure;
+ (TLJob *)start:(TLAction)action input:(NSString *)input delegate:(id<TLJobDelegate>)delegate;
+ (TLJob *)play:(NSString *)input live:(BOOL)live retry:(BOOL)retry
       candidates:(NSArray *)variants delegate:(id<TLJobDelegate>)delegate;
+ (TLJob *)nextPage:(TLAction)action input:(NSString *)input continuation:(NSString *)token
          excluding:(NSSet *)excluded delegate:(id<TLJobDelegate>)delegate;
- (void)cancel;
- (BOOL)cancelled;
@end

NSString *TLDuration(NSString *seconds);
NSString *TLVideoSubtitle(NSDictionary *video);
NSArray *TLReadComments(TLJSON *json);
NSArray *TLRecentSearches(NSArray *previous, NSString *term);
BOOL TLVideoID(NSString *value);
typedef enum { TLAllVideos, TLShortsOnly, TLHomeVideos } TLVideoFilter;
NSArray *TLVideos(TLJSON *json, int root, TLVideoFilter filter);

@interface TLVideoPage : NSObject {
    NSArray *videos;
    NSUInteger offset;
    NSString *continuation;
}
@property(nonatomic,readonly) NSString *continuation;
- (NSArray *)items;
- (TLVideoPage *)nextLocalPage;
- (TLVideoPage *)pageWithoutContinuation;
- (BOOL)hasNext;
@end

TLVideoPage *TLReadVideoPage(TLJSON *json, int root, TLVideoFilter filter, NSSet *excluded);
int TLContinuationRoot(TLJSON *json);
