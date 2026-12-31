#import <Foundation/Foundation.h>
#import "JSON.h"
#import "Playlist.h"

typedef enum { TLStandard = 0, TLMainHD, TLHighHD } TLVideoTier;
TLVideoTier TLDeviceTier(NSString *model);
TLVideoTier TLHardwareTier(void);
TLVideoTier TLQualityTier(void);
NSString *TLHardwareModel(void);

@interface TLStream : NSObject {
    TLVideoTier tier;
    NSURL *url, *audio;
    NSString *client, *agent, *format, *variant, *duration;
    NSTimeInterval expires;
    BOOL legacy, needsTrackProbe, backgroundAudio;
    BOOL inspect, strictProfile, suspect;
    BOOL directAudio, baselineOnly;
    NSDictionary *videoSettings;
    int profile;
    double seconds;
    int audioFormat, height, bandwidth, requestedHeight;
    NSString *resolution, *rendition;
    NSString *codecs;
    double frameRate;
    NSArray *alternatives;
    TLPlaylist *videoList, *audioList;
}
@property(nonatomic,assign) TLVideoTier tier;
@property(nonatomic,retain) NSURL *url, *audio;
@property(nonatomic,assign) BOOL directAudio, baselineOnly;
@property(nonatomic,retain) NSDictionary *videoSettings;
@property(nonatomic,assign) int profile;
@property(nonatomic,assign) double seconds;
@property(nonatomic,copy) NSString *client, *agent, *format, *variant, *duration;
@property(nonatomic,assign) NSTimeInterval expires;
@property(nonatomic,assign) BOOL legacy, needsTrackProbe, backgroundAudio;
@property(nonatomic,assign) BOOL inspect, strictProfile, suspect;
@property(nonatomic,assign) int audioFormat, height, bandwidth, requestedHeight;
@property(nonatomic,copy) NSString *resolution, *rendition;
@property(nonatomic,copy) NSString *codecs;
@property(nonatomic,assign) double frameRate;
@property(nonatomic,retain) NSArray *alternatives;
@property(nonatomic,retain) TLPlaylist *videoList, *audioList;
@end

typedef enum { TLVideoUnknown, TLVideoUpload, TLVideoLive } TLVideoKind;
typedef struct {
    TLVideoKind kind;
    BOOL repairTried, repairFirst;
} TLVideoRoute;

NSArray *TLClientOrder(NSArray *saved, BOOL live);
NSArray *TLPlaybackOrder(NSArray *saved, BOOL live, BOOL configured, BOOL preferRepair);
BOOL TLDefaultPreferRepair(BOOL armv6, NSString *version);
BOOL TLBaselineOnly(void);
NSDictionary *TLVideoSettings(void);
TLVideoKind TLVideoType(NSDictionary *video);
TLVideoKind TLUpdateVideoType(TLVideoKind kind, TLJSON *json);
BOOL TLCanUseRepair(TLVideoRoute route);
NSString *TLProfileName(int profile);
BOOL TLIsLiveRecording(TLJSON *json, BOOL hint);
typedef enum { TLAccessUnknown, TLAccessNeedsVerification, TLAccessAllowed } TLPlayerAccess;
TLPlayerAccess TLUpdatePlayerAccess(TLPlayerAccess previous, NSString *status, BOOL hasStreams);
int TLResolution(void);
NSURL *TLTubeRepairURL(NSString *pattern, NSString *videoID, int height);
enum { TLDirectMP4 = 1, TLMasterHLS = 2, TLMediaHLS = 3 };
int TLRepairFormat(NSData *prefix);
int TLStreamRejection(NSString *videoID, TLStream *stream);
void TLRejectStream(NSString *videoID, TLStream *stream, int reason);
BOOL TLArmv6(void);
NSString *TLRepairTemplate(NSString *pattern);
NSURL *TLPosterURL(NSString *videoID, BOOL pad);
NSUInteger TLGridRows(NSUInteger count, NSUInteger columns);
int TLApplyVideoInfo(TLStream *stream, TLVideoInfo *info, int status);
NSString *TLSystemName(NSString *version);
NSURL *TLProgressive(TLJSON *json);
NSArray *TLProgressiveCandidates(TLJSON *json, NSString **diagnostic);
NSArray *TLProgressiveForDevice(TLJSON *json, NSString **diagnostic, BOOL preferBaseline);
NSArray *TLProgressiveWithCodecs(TLJSON *json, NSString **diagnostic, BOOL preferBaseline, NSMutableDictionary *metadata);
NSString *TLMP4ProbeFailure(int status, NSString *range, NSData *prefix);
typedef enum { TLCompleted, TLDismissed, TLPlaybackError, TLPreloadExit, TLNetworkError, TLAudioError } TLPlaybackOutcome;
TLPlaybackOutcome TLFinishOutcome(int reason, BOOL error, BOOL ready, BOOL sentMedia, BOOL proxyFailed);
BOOL TLRecoverPausedFinish(BOOL pausedInBackground, BOOL suspended, TLPlaybackOutcome outcome);
typedef enum { TLNoAudioFallback, TLOfferAudio, TLStartAudio } TLAudioFallback;
TLAudioFallback TLChooseAudio(TLPlaybackOutcome outcome, BOOL armv6, BOOL available, BOOL automatic);
NSArray *TLDirectAudio(TLJSON *json);
BOOL TLPreloadAudio(int system, double seconds, BOOL live);
BOOL TLCacheFits(int used, int length);
BOOL TLTryRepair(TLPlaybackOutcome outcome, BOOL armv6, BOOL tried, BOOL configured);
BOOL TLRetryOnDevice(TLVideoRoute route, TLPlaybackOutcome outcome, BOOL alreadyRetried);
BOOL TLRepairRedirect(NSURL *from, NSURL *to);
NSArray *TLPreferBaseline(NSArray *variants);
NSArray *TLVariants(NSString *master, NSURL *base, BOOL legacy);
NSArray *TLVariantsForTier(NSString *master, NSURL *base, BOOL legacy, TLVideoTier tier);
NSArray *TLVariantsForProbe(NSString *master, NSURL *base, BOOL legacy, TLVideoTier tier, BOOL baselineOnly);
NSArray *TLAudioVariants(NSString *master, NSURL *base);
enum { TLTrackH264 = 1, TLTrackAAC = 2 };
int TLTransportTracks(const unsigned char *bytes, NSUInteger length);
NSString *TLSegmentHeaders(long long total, NSString *range, long long *start, long long *length);
NSData *TLPlaylistResponse(NSData *body, NSString *range, BOOL head);
BOOL TLValidRange(NSString *range);
// Normalize a single requested range against a known entity size.
BOOL TLRange(NSString *range, long long total, long long *start, long long *length);
NSString *TLProxyKey(NSString *path, NSString *route);
NSURL *TLThumbnailURL(NSString *videoID);
double TLSeekTime(double position, double duration, int seconds);
double TLPlaybackTime(double sample, double previous, double pending);
BOOL TLHandoffClockReady(double sample, double target, double elapsed);
