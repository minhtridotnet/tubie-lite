#import <Foundation/Foundation.h>
#import "JSON.h"

@interface TLStream : NSObject {
    NSURL *url, *audio;
    NSString *client, *agent, *format, *variant;
    NSTimeInterval expires;
}
@property(nonatomic,retain) NSURL *url, *audio;
@property(nonatomic,copy) NSString *client, *agent, *format, *variant;
@property(nonatomic,assign) NSTimeInterval expires;
@end

NSURL *TLProgressive(TLJSON *json);
NSArray *TLVariants(NSString *master, NSURL *base);
NSString *TLRewrite(NSString *playlist, NSURL *base, NSString *prefix, NSMutableDictionary *segments);
BOOL TLValidRange(NSString *range);
// Normalize a single requested range against a known entity size.
BOOL TLRange(NSString *range, long long total, long long *start, long long *length);
NSString *TLProxyKey(NSString *path, NSString *route);
NSURL *TLThumbnailURL(NSString *videoID);
