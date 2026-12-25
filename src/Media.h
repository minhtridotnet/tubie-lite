#import <Foundation/Foundation.h>
#import "JSON.h"

@interface TLStream : NSObject {
    NSURL *url, *audio;
    NSString *client, *agent, *format, *variant;
    NSTimeInterval expires;
    BOOL legacy, needsTrackProbe;
}
@property(nonatomic,retain) NSURL *url, *audio;
@property(nonatomic,copy) NSString *client, *agent, *format, *variant;
@property(nonatomic,assign) NSTimeInterval expires;
@property(nonatomic,assign) BOOL legacy, needsTrackProbe;
@end

NSURL *TLProgressive(TLJSON *json);
NSArray *TLVariants(NSString *master, NSURL *base, BOOL legacy);
NSString *TLRewrite(NSString *playlist, NSURL *base, NSString *prefix, NSMutableDictionary *segments, BOOL legacy);
enum { TLTrackH264 = 1, TLTrackAAC = 2 };
int TLTransportTracks(const unsigned char *bytes, NSUInteger length);
NSData *TLPlaylistResponse(NSData *body, NSString *range, BOOL head);
BOOL TLValidRange(NSString *range);
// Normalize a single requested range against a known entity size.
BOOL TLRange(NSString *range, long long total, long long *start, long long *length);
NSString *TLProxyKey(NSString *path, NSString *route);
NSURL *TLThumbnailURL(NSString *videoID);
