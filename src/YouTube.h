#import "Media.h"

typedef enum {
    TLFeed, TLSearch, TLShorts, TLSuggest, TLDetail, TLComments, TLPlay, TLRetryHLS, TLThumbnail, TLRelated, TLPhonePoster, TLPadPoster, TLAudio, TLRepair, TLTestRepair, TLVerifyMusic, TLAudioHLS, TLGridThumbnail, TLTopicSearch
} TLAction;

@class TLJob, TLHomeMix;
@protocol TLJobDelegate <NSObject>
- (void)job:(TLJob *)job finished:(id)result;
@optional
- (void)job:(TLJob *)job verified:(NSDictionary *)item;
- (void)job:(TLJob *)job preview:(NSArray *)videos;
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
    int playbackFailure, quality, repairProfile;
    TLPlayerAccess playerAccess;
    TLVideoTier tier;
    TLVideoRoute route;
    NSDictionary *videoSettings;
    BOOL baselineOnly, profileRejected;
    NSString *repairTemplate, *repairReport;
}
@property(nonatomic,readonly) TLAction action;
@property(nonatomic,readonly) NSString *input;
@property(nonatomic,readonly) int playbackFailure;
@property(nonatomic,readonly) TLPlayerAccess playerAccess;
@property(nonatomic,readonly) TLVideoRoute route;
@property(nonatomic,readonly) BOOL profileRejected;
@property(nonatomic,copy) NSString *repairReport;
+ (TLJob *)audio:(NSString *)value live:(BOOL)live fallback:(TLStream *)fallback hlsOnly:(BOOL)hlsOnly delegate:(id<TLJobDelegate>)target;
+ (TLJob *)repair:(NSString *)input route:(TLVideoRoute)route delegate:(id<TLJobDelegate>)target;
+ (TLJob *)testRepair:(NSString *)pattern video:(NSString *)key delegate:(id<TLJobDelegate>)target;
+ (TLJob *)verify:(NSArray *)items delegate:(id<TLJobDelegate>)target;
+ (TLJob *)start:(TLAction)action input:(NSString *)input delegate:(id<TLJobDelegate>)delegate;
+ (TLJob *)home:(TLHomeMix *)mix delegate:(id<TLJobDelegate>)delegate;
+ (TLJob *)play:(NSString *)input route:(TLVideoRoute)route retry:(BOOL)retry
       candidates:(NSArray *)variants delegate:(id<TLJobDelegate>)delegate;
+ (TLJob *)nextPage:(TLAction)action input:(NSString *)input continuation:(NSString *)token
          excluding:(NSSet *)excluded delegate:(id<TLJobDelegate>)delegate;
- (void)cancel;
- (BOOL)cancelled;
@end

NSString *TLCategory(TLJSON *json, int node);
NSString *TLDuration(NSString *seconds);
NSString *TLVideoSubtitle(NSDictionary *video);
NSDictionary *TLVideoDetails(TLJSON *json);
NSArray *TLReadComments(TLJSON *json);
NSArray *TLRecentSearches(NSArray *previous, NSString *term);
NSUInteger TLVideoPageLimit(BOOL pad, int system);
BOOL TLVideoID(NSString *value);
typedef enum { TLAllVideos, TLShortsOnly, TLHomeVideos, TLLiveOnly } TLVideoFilter;
NSArray *TLVideos(TLJSON *json, int root, TLVideoFilter filter);

@interface TLVideoPage : NSObject {
    NSArray *videos;
    NSUInteger offset, pageSize;
    NSString *continuation;
    TLHomeMix *homeMix;
    BOOL topicBrowse, topicSearch;
}
@property(nonatomic,readonly) NSString *continuation;
@property(nonatomic,retain) TLHomeMix *homeMix;
- (id)initWithVideos:(NSArray *)list offset:(NSUInteger)start continuation:(NSString *)token;
- (TLVideoPage *)withPageSize:(NSUInteger)size;
- (NSArray *)items;
- (TLVideoPage *)nextLocalPage;
- (TLVideoPage *)pageWithoutContinuation;
- (TLVideoPage *)avoidingRepeatedTokens:(NSSet *)visited;
- (BOOL)hasNext;
- (void)markTopicPage:(TLAction)action;
- (BOOL)continueWithTopicSearch;
@end

TLVideoPage *TLReadVideoPage(TLJSON *json, int root, TLVideoFilter filter, NSSet *excluded);
int TLContinuationRoot(TLJSON *json);

NSArray *TLTopicNames(void);
NSArray *TLTopicIDs(void);
NSString *TLTopicQuery(NSString *topic);
NSArray *TLRecommendations(NSArray *history, NSDictionary *related);

@interface TLHomeMix : NSObject <NSCopying> {
    NSMutableDictionary *queues, *tokens;
    NSMutableSet *seen;
    NSArray *suggestions;
    NSUInteger limit;
}
- (id)initWithLimit:(NSUInteger)size suggestions:(NSArray *)items;
- (NSString *)tokenForTopic:(NSString *)topic;
- (void)addPage:(TLVideoPage *)page topic:(NSString *)topic;
- (TLVideoPage *)nextPage;
@end
