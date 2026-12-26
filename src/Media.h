#import <Foundation/Foundation.h>
#import "JSON.h"

@interface TLStream : NSObject {
    NSURL *url, *audio;
    NSString *client, *agent, *format, *variant;
    NSTimeInterval expires;
    BOOL legacy, needsTrackProbe;
    NSArray *alternatives;
    NSString *initialPlaylist;
    NSDictionary *initialSegments;
}
@property(nonatomic,retain) NSURL *url, *audio;
@property(nonatomic,copy) NSString *client, *agent, *format, *variant;
@property(nonatomic,assign) NSTimeInterval expires;
@property(nonatomic,assign) BOOL legacy, needsTrackProbe;
@property(nonatomic,retain) NSArray *alternatives;
@property(nonatomic,retain) NSString *initialPlaylist;
@property(nonatomic,retain) NSDictionary *initialSegments;
@end

NSURL *TLProgressive(TLJSON *json);
NSArray *TLProgressiveCandidates(TLJSON *json, NSString **diagnostic);
NSString *TLMP4ProbeFailure(int status, NSString *range, NSData *prefix);
typedef enum { TLCompleted, TLDismissed, TLPlaybackError } TLPlaybackOutcome;
TLPlaybackOutcome TLFinishOutcome(int reason, BOOL error, BOOL ready, BOOL sentMedia, BOOL proxyFailed);
NSArray *TLVariants(NSString *master, NSURL *base, BOOL legacy);
NSString *TLRewrite(NSString *playlist, NSURL *base, NSString *prefix, NSMutableDictionary *segments, BOOL legacy);
NSString *TLPairPlaylist(NSString *video, NSURL *videoBase, NSString *audio, NSURL *audioBase,
                         NSString *prefix, NSMutableDictionary *segments);
enum { TLTrackH264 = 1, TLTrackAAC = 2 };
int TLTransportTracks(const unsigned char *bytes, NSUInteger length);
NSData *TLPlaylistResponse(NSData *body, NSString *range, BOOL head);
BOOL TLValidRange(NSString *range);
// Normalize a single requested range against a known entity size.
BOOL TLRange(NSString *range, long long total, long long *start, long long *length);
NSString *TLProxyKey(NSString *path, NSString *route);
NSURL *TLThumbnailURL(NSString *videoID);
double TLSeekTime(double position, double duration, int seconds);
