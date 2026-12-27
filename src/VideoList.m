#import "YouTube.h"

NSArray *TLRecentSearches(NSArray *previous, NSString *term) {
    NSString *query = [term stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![query length]) return previous;
    NSMutableArray *items = [NSMutableArray arrayWithObject:query];
    for (NSString *old in previous) {
        if ([items count] == 15) break;
        if ([old caseInsensitiveCompare:query] != NSOrderedSame) [items addObject:old];
    }
    return items;
}

static void collectComments(TLJSON *json, int node, NSMutableArray *items) {
    if (!node || [items count] >= 40) return;
    int payload = [json field:@"commentEntityPayload" in:node];
    int legacy = [json field:@"commentRenderer" in:node];
    if (payload || legacy) {
        int content = payload ? [json field:@"content" in:[json field:@"properties" in:payload]] :
                                [json field:@"contentText" in:legacy];
        int author = payload ? [json field:@"displayName" in:[json field:@"author" in:payload]] :
                               [json field:@"authorText" in:legacy];
        NSString *text = [json text:content], *name = [json text:author];
        if ([text length]) [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            text, @"text", [name length] ? name : @"Unknown author", @"author", nil]];
        return;
    }
    for (int i = [json first:node]; i; i = [json next:i]) collectComments(json, i, items);
}

NSArray *TLReadComments(TLJSON *json) {
    NSMutableArray *items = [NSMutableArray array];
    collectComments(json, 1, items);
    return items;
}

BOOL TLVideoID(NSString *value) {
    return [value length] == 11 && [value rangeOfCharacterFromSet:
            [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"] invertedSet]].location == NSNotFound;
}

NSString *TLCategory(TLJSON *json, int node) {
    int micro = [json field:@"playerMicroformatRenderer" in:[json field:@"microformat" in:node]];
    NSString *category = [json string:[json field:@"category" in:(micro ?: node)]];
    NSString *identifier = [json string:[json field:@"categoryId" in:node]];
    if ([identifier isEqualToString:@"10"] || [category isEqualToString:@"Music"]) return @"Music";
    return category ?: identifier;
}

NSString *TLDuration(NSString *seconds) {
    if (![seconds length] || [seconds length] > 9 ||
        [seconds rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound)
        return nil;
    int value = [seconds intValue];
    if (value <= 0) return nil;
    if (value >= 3600) return [NSString stringWithFormat:@"%d:%02d:%02d", value/3600, value/60%60, value%60];
    return [NSString stringWithFormat:@"%d:%02d", value/60, value%60];
}

NSString *TLVideoSubtitle(NSDictionary *video) {
    NSString *duration = [video objectForKey:@"duration"], *author = [video objectForKey:@"author"];
    if (![duration length]) return author;
    if (![author length]) return duration;
    return [NSString stringWithFormat:@"%@ \u00b7 %@", duration, author];
}

static BOOL liveBadge(TLJSON *json, int node, NSString **time) {
    if (!node) return NO;
    int badge = [json field:@"thumbnailBadgeViewModel" in:node];
    if (!badge) badge = [json field:@"metadataBadgeRenderer" in:node];
    if (!badge) badge = [json field:@"thumbnailOverlayTimeStatusRenderer" in:node];
    if (badge) {
        NSString *style = [json string:[json field:@"badgeStyle" in:badge]] ?: [json string:[json field:@"style" in:badge]];
        NSString *label = [json text:[json field:@"text" in:badge]] ?: [json text:[json field:@"label" in:badge]];
        if ([style hasSuffix:@"LIVE"] || [style hasSuffix:@"LIVE_NOW"] ||
            ([label length] && [label caseInsensitiveCompare:@"LIVE"] == NSOrderedSame)) return YES;
        if (!*time && [label length] && [label rangeOfString:@":"].location != NSNotFound) *time = label;
        return NO;
    }
    for (int child = [json first:node]; child; child = [json next:child])
        if (liveBadge(json, child, time)) return YES;
    return NO;
}

static NSString *videoDuration(TLJSON *json, int node) {
    NSString *live = [json string:[json field:@"isLive" in:node]];
    NSString *recording = [json string:[json field:@"isLiveContent" in:node]];
    int broadcast = [json field:@"liveBroadcastDetails" in:node];
    if ([live boolValue] || [[json string:[json field:@"isLiveNow" in:node]] boolValue] ||
        [[json string:[json field:@"isLiveNow" in:broadcast]] boolValue]) return @"Live";
    NSString *time = nil;
    BOOL badge = liveBadge(json, [json field:@"badges" in:node], &time) ||
                 liveBadge(json, [json field:@"thumbnailOverlays" in:node], &time) ||
                 liveBadge(json, [json field:@"contentImage" in:node], &time) ||
                 liveBadge(json, [json field:@"thumbnail" in:node], &time);
    NSString *views = [json text:[json field:@"viewCountText" in:node]];
    BOOL watching = [views length] && [views rangeOfString:@"watching" options:NSCaseInsensitiveSearch].location != NSNotFound;
    if ((badge || watching) && ![json field:@"endTimestamp" in:broadcast] &&
        !([recording boolValue] && live && ![live boolValue])) return @"Live";
    NSString *text = [json text:[json field:@"lengthText" in:node]];
    if (![text length]) text = [json text:[json field:@"durationText" in:node]];
    if ([text length] && [text caseInsensitiveCompare:@"LIVE"] == NSOrderedSame &&
        ![json field:@"endTimestamp" in:broadcast]) return @"Live";
    if ([text rangeOfString:@":"].location != NSNotFound) return text;
    return time ?: TLDuration([json string:[json field:@"lengthSeconds" in:node]]);
}

NSDictionary *TLVideoDetails(TLJSON *json) {
    int primary = [json find:@"videoPrimaryInfoRenderer" in:1];
    NSString *title = [json text:[json field:@"title" in:primary]];
    NSString *date = [json text:[json field:@"dateText" in:primary]];
    if (![date length]) date = [json text:[json field:@"relativeDateText" in:primary]];
    int actions = [json field:@"videoActions" in:primary];
    int like = [json find:@"likeButtonViewModel" in:actions];
    int button = [json find:@"buttonViewModel" in:like];
    NSString *count = [json text:[json field:@"title" in:button]];
    if (![count length]) {
        int toggle = [json find:@"toggleButtonRenderer" in:actions];
        NSString *icon = [json string:[json find:@"iconType" in:[json field:@"defaultIcon" in:toggle]]];
        if (![icon length] || [icon isEqualToString:@"LIKE"])
            count = [json text:[json field:@"defaultText" in:toggle]];
    }
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    if ([title length]) [result setObject:title forKey:@"title"];
    if ([date length]) [result setObject:date forKey:@"date"];
    if ([count length] && [count rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location != NSNotFound) {
        if ([count rangeOfString:@"like" options:NSCaseInsensitiveSearch].location == NSNotFound)
            count = [count stringByAppendingString:[count isEqualToString:@"1"] ? @" like" : @" likes"];
        [result setObject:count forKey:@"likes"];
    }
    return result;
}

static BOOL shortDuration(TLJSON *json, int node) {
    int overlay = [json find:@"thumbnailOverlayTimeStatusRenderer" in:[json field:@"thumbnailOverlays" in:node]];
    NSString *seconds = [json string:[json field:@"lengthSeconds" in:node]];
    NSString *duration = [json text:[json field:@"lengthText" in:node]];
    if (![duration length]) duration = [json text:[json field:@"text" in:overlay]];
    NSArray *parts = [seconds length] ? [NSArray arrayWithObject:seconds] : [duration componentsSeparatedByString:@":"];
    if (![parts count] || [parts count] > 2) return NO;
    int total = 0;
    for (NSString *part in parts) {
        if (![part length] || [part length] > 3 ||
            [part rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound) return NO;
        total = total * 60 + [part intValue];
    }
    return total > 0 && total <= 60;
}

static BOOL shortMarker(TLJSON *j, int node) {
    int overlay = [j find:@"thumbnailOverlayTimeStatusRenderer" in:[j field:@"thumbnailOverlays" in:node]];
    NSString *style = [j string:[j field:@"style" in:overlay]];
    if ([style isEqualToString:@"SHORTS"] || [j find:@"reelWatchEndpoint" in:[j field:@"navigationEndpoint" in:node]]) return YES;
    NSString *type = [j string:[j field:@"contentType" in:node]];
    if ([type hasSuffix:@"SHORTS"] || [type hasSuffix:@"SHORT"]) return YES;
    int command = [j field:@"onTap" in:node];
    if (!command) command = [j field:@"rendererContext" in:node];
    return [j find:@"reelWatchEndpoint" in:command] != 0;
}

static void videos(TLJSON *j, int node, NSMutableArray *items, NSMutableSet *seen,
                   TLVideoFilter filter, NSString **continuation, BOOL insideShorts) {
    if (!node) return;
    int renderer = [j field:@"continuationItemRenderer" in:node];
    if (renderer) {
        int command = [j find:@"continuationCommand" in:renderer];
        int endpoint = [j field:@"continuationEndpoint" in:renderer];
        NSString *value = [j string:[j field:@"token" in:(command ?: endpoint)]];
        if ([value length]) *continuation = value;
        return;
    }
    int next = [j field:@"nextContinuationData" in:node];
    if (next) {
        NSString *value = [j string:[j field:@"continuation" in:next]];
        if ([value length]) *continuation = value;
        return;
    }
    int shelf = [j field:@"richShelfRenderer" in:node];
    BOOL shortShelf = [j field:@"reelShelfRenderer" in:node] || [j field:@"shortsShelfRenderer" in:node] ||
                      [[j string:[j field:@"isShorts" in:shelf]] boolValue];
    if (shortShelf && filter == TLHomeVideos) return;
    int shortNode = [j field:@"shortsLockupViewModel" in:node];
    if (!shortNode) shortNode = [j field:@"reelItemRenderer" in:node];
    if (shortNode && filter == TLHomeVideos) return;
    if (shortNode) node = shortNode;
    int lockup = [j field:@"lockupViewModel" in:node];
    if (lockup) {
        NSString *type = [j string:[j field:@"contentType" in:lockup]];
        if ([type length] && ![type hasSuffix:@"VIDEO"] && ![type hasSuffix:@"SHORTS"]) return;
        node = lockup;
    }
    int title = [j field:@"title" in:node];
    if (!title) title = [j field:@"headline" in:node];
    if (!title) title = [j find:@"title" in:[j field:@"metadata" in:node]];
    if (!title) title = [j field:@"primaryText" in:[j field:@"overlayMetadata" in:node]];
    if (!title && shortNode) title = [j field:@"accessibilityText" in:node];
    if (title) {
        NSString *videoID = [j string:[j field:@"videoId" in:node]];
        if (!videoID && lockup) videoID = [j string:[j field:@"contentId" in:node]];
        if (!videoID) videoID = [j string:[j find:@"videoId" in:[j field:@"onTap" in:node]]];
        if (TLVideoID(videoID)) {
            if ([seen containsObject:videoID]) return;
            BOOL marked = insideShorts || shortNode || shortMarker(j, node);
            if (filter == TLHomeVideos && marked) return;
            if (filter == TLShortsOnly && !marked && !shortDuration(j, node)) return;
            NSString *name = [j text:title];
            if (![name length]) return;
            int byline = [j field:@"shortBylineText" in:node];
            if (!byline) byline = [j field:@"ownerText" in:node];
            if (!byline) byline = [j field:@"longBylineText" in:node];
            if (!byline && lockup) {
                int rows = [j find:@"metadataRows" in:[j field:@"metadata" in:node]];
                byline = [j first:[j field:@"metadataParts" in:[j first:rows]]];
            }
            NSString *channel = [j string:[j find:@"browseId" in:byline]] ?: @"";
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:videoID, @"id", name, @"title",
                [j text:byline], @"author", channel, @"channel", videoDuration(j, node) ?: @"", @"duration",
                [NSNumber numberWithBool:marked || filter == TLShortsOnly], @"short", TLCategory(j, node), @"category", nil]];
            [seen addObject:videoID];
            return;
        }
    }
    for (int child = [j first:node]; child; child = [j next:child])
        videos(j, child, items, seen, filter, continuation, insideShorts || shortShelf);
}

enum { PageSize = 40 };

@implementation TLVideoPage
@synthesize continuation;

- (id)initWithVideos:(NSArray *)list offset:(NSUInteger)start continuation:(NSString *)token {
    if ((self = [super init])) {
        videos = [list retain];
        offset = start;
        continuation = [token copy];
    }
    return self;
}

- (void)dealloc {
    [videos release];
    [continuation release];
    [super dealloc];
}

- (NSArray *)items {
    NSUInteger size = MIN((NSUInteger)PageSize, [videos count]-offset);
    return [videos subarrayWithRange:NSMakeRange(offset, size)];
}

- (BOOL)hasNext {
    return offset + PageSize < [videos count] || [continuation length] > 0;
}

- (TLVideoPage *)nextLocalPage {
    if (offset + PageSize >= [videos count]) return nil;
    return [[[TLVideoPage alloc] initWithVideos:videos offset:offset+PageSize continuation:continuation] autorelease];
}

- (TLVideoPage *)pageWithoutContinuation {
    return [[[TLVideoPage alloc] initWithVideos:videos offset:offset continuation:nil] autorelease];
}
@end

TLVideoPage *TLReadVideoPage(TLJSON *json, int root, TLVideoFilter filter, NSSet *excluded) {
    NSMutableArray *items = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    if (excluded) [seen unionSet:excluded];
    NSString *token = nil;
    videos(json, root, items, seen, filter, &token, NO);
    return [[[TLVideoPage alloc] initWithVideos:items offset:0 continuation:token] autorelease];
}

int TLContinuationRoot(TLJSON *json) {
    int root = [json field:@"onResponseReceivedActions" in:1];
    if (!root) root = [json field:@"onResponseReceivedEndpoints" in:1];
    if (!root) root = [json field:@"onResponseReceivedCommands" in:1];
    if (!root) root = [json field:@"continuationContents" in:1];
    return root ?: [json field:@"contents" in:1];
}

NSArray *TLVideos(TLJSON *json, int root, TLVideoFilter filter) {
    return [TLReadVideoPage(json, root, filter, nil) items];
}
