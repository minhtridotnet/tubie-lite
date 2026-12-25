#import "YouTube.h"
#import "HTTP.h"
#include <string.h>

static NSString *visitor;
static NSString * const Web = @"WEB";
static NSString * const Safari = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";

BOOL TLVideoID(NSString *value) {
    return [value length] == 11 && [value rangeOfCharacterFromSet:
            [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"] invertedSet]].location == NSNotFound;
}

static NSString *quote(NSString *value) {
    NSMutableString *out = [NSMutableString stringWithString:@"\""];
    for (NSUInteger i = 0; i < [value length]; i++) {
        unichar c = [value characterAtIndex:i];
        if (c < 32 || c == '"' || c == '\\') [out appendFormat:@"\\u%04x", c];
        else [out appendFormat:@"%C", c];
    }
    [out appendString:@"\""];
    return out;
}

static NSString *escape(NSString *value) {
    NSMutableString *out = [NSMutableString string];
    const unsigned char *p = (const unsigned char *)[value UTF8String];
    while (*p) {
        if (strchr("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~", *p))
            [out appendFormat:@"%c", *p];
        else [out appendFormat:@"%%%02X", *p];
        p++;
    }
    return out;
}

static TLJSON *call(NSString *endpoint, NSString *parameters, NSString *profile, NSString **agentOut) {
    NSString *agent = Safari, *version = @"2.20250312.04.00", *number = @"1", *device = @"", *extra = @"";
    if ([profile isEqualToString:@"VISIONOS"]) {
        version = @"1.02";
        number = @"101";
        device = @",\"deviceMake\":\"Apple\",\"deviceModel\":\"RealityDevice17,1\",\"osName\":\"visionOS\",\"osVersion\":\"26.5.23O471\"";
    } else if ([profile isEqualToString:@"IOS_PRODUCER"]) {
        version = @"0.147.945";
        number = @"92";
        agent = @"com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";
        device = @",\"deviceMake\":\"Apple\",\"deviceModel\":\"iPhone16,2\",\"osName\":\"iPhone\",\"osVersion\":\"18.3.2.22D82\"";
    } else if ([profile isEqualToString:@"WEB_EMBEDDED_PLAYER"]) {
        version = @"2.20260708.00.00";
        number = @"56";
        extra = @",\"thirdParty\":{\"embedUrl\":\"https://github.com/minhtridotnet/tubie-ios\"}";
    }
    if (agentOut) *agentOut = agent;
    NSMutableDictionary *headers = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        agent, @"User-Agent", number, @"X-YouTube-Client-Name", version, @"X-YouTube-Client-Version",
        @"https://www.youtube.com", @"Origin", @"en", @"Accept-Language", nil];
    if ([profile isEqualToString:@"WEB_EMBEDDED_PLAYER"])
        [headers setObject:@"https://www.youtube.com/embed/" forKey:@"Referer"];
    NSString *visitorField = @"";
    @synchronized([TLJob class]) {
        if (visitor) {
            [headers setObject:visitor forKey:@"X-Goog-Visitor-Id"];
            visitorField = [NSString stringWithFormat:@",\"visitorData\":%@", quote(visitor)];
        }
    }
    NSString *body = [NSString stringWithFormat:@"{\"context\":{\"client\":{\"clientName\":\"%@\",\"clientVersion\":\"%@\",\"hl\":\"en\",\"gl\":\"US\",\"userAgent\":%@%@%@}%@},%@}",
                      profile, version, quote(agent), device, visitorField, extra, parameters];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://www.youtube.com/youtubei/v1/%@?prettyPrint=false", endpoint]];
    TLHTTP *http = [TLHTTP open:url method:@"POST" headers:headers body:[body dataUsingEncoding:NSUTF8StringEncoding]];
    TLJSON *json = [TLJSON parse:[http dataWithLimit:3*1024*1024]];
    NSString *fresh = [json string:[json field:@"visitorData" in:[json field:@"responseContext" in:1]]];
    if ([fresh length]) @synchronized([TLJob class]) {
        [visitor release];
        visitor = [fresh copy];
    }
    return json;
}

static NSString *field(TLJSON *j, int node, NSString *key) {
    return [j string:[j field:key in:node]];
}

static void videos(TLJSON *j, int node, NSMutableArray *items, NSMutableSet *seen) {
    if (!node || [items count] >= 40) return;
    int title = [j field:@"title" in:node];
    NSString *videoID = field(j, node, @"videoId");
    if (!title) {
        int metadata = [j field:@"metadata" in:node];
        title = [j find:@"title" in:metadata];
        if (!title) title = [j field:@"primaryText" in:[j field:@"overlayMetadata" in:node]];
        if (title && !videoID) videoID = [j string:[j find:@"videoId" in:[j field:@"onTap" in:node]]];
    }
    if (TLVideoID(videoID) && title && ![seen containsObject:videoID]) {
        NSString *name = [j text:title];
        if ([name length]) {
            int byline = [j field:@"shortBylineText" in:node];
            if (!byline) byline = [j field:@"ownerText" in:node];
            if (!byline) byline = [j field:@"longBylineText" in:node];
            NSString *channel = [j string:[j find:@"browseId" in:byline]] ?: @"";
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:videoID, @"id", name, @"title",
                [j text:byline], @"author", channel, @"channel", nil]];
            [seen addObject:videoID];
            return;
        }
    }
    for (int child = [j first:node]; child && [items count] < 40; child = [j next:child])
        videos(j, child, items, seen);
}

static NSArray *list(TLJSON *json, int root) {
    NSMutableArray *items = [NSMutableArray array];
    videos(json, root, items, [NSMutableSet set]);
    return items;
}

static NSString *commentToken(TLJSON *json, int node) {
    if (!node) return nil;
    if ([field(json, node, @"sectionIdentifier") isEqualToString:@"comment-item-section"] ||
        [field(json, node, @"panelIdentifier") isEqualToString:@"engagement-panel-comments-section"])
        return field(json, [json find:@"continuationCommand" in:node], @"token");
    for (int i = [json first:node]; i; i = [json next:i]) {
        NSString *token = commentToken(json, i);
        if (token) return token;
    }
    return nil;
}

static void commentText(TLJSON *json, int node, NSMutableArray *items) {
    if (!node || [items count] >= 40) return;
    int payload = [json field:@"commentEntityPayload" in:node];
    int legacy = [json field:@"commentRenderer" in:node];
    if (payload || legacy) {
        int content = payload ? [json field:@"content" in:[json field:@"properties" in:payload]] :
                                [json field:@"contentText" in:legacy];
        NSString *text = [json text:content];
        if ([text length]) [items addObject:text];
        return;
    }
    for (int i = [json first:node]; i; i = [json next:i]) commentText(json, i, items);
}

static NSString *playlist(NSURL *url, NSString *agent, NSURL **base) {
    TLHTTP *http = [TLHTTP open:url method:@"GET" headers:[NSDictionary dictionaryWithObject:agent forKey:@"User-Agent"] body:nil];
    if (base) *base = http.url;
    NSData *body = [http dataWithLimit:1024*1024];
    return body ? [[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] autorelease] : nil;
}

static BOOL validPlaylist(NSURL *url, NSString *agent) {
    NSURL *base = nil;
    NSString *text = playlist(url, agent, &base);
    return TLRewrite(text, base, @"", [NSMutableDictionary dictionary]) != nil;
}

@interface TLJob ()
- (id)load;
- (TLStream *)resolve;
@end

@implementation TLJob
@synthesize action, input;

+ (TLJob *)start:(TLAction)kind input:(NSString *)value delegate:(id<TLJobDelegate>)target {
    TLJob *job = [[[self alloc] init] autorelease];
    job->action = kind;
    job->input = [value copy];
    job->delegate = [target retain];
    job->forceHLS = kind == TLRetryHLS || [[NSUserDefaults standardUserDefaults] boolForKey:@"ForceHLS"];
    [NSThread detachNewThreadSelector:@selector(run) toTarget:job withObject:nil];
    return job;
}

- (void)dealloc {
    [input release];
    [delegate release];
    [result release];
    [super dealloc];
}

- (void)cancel {
    @synchronized(self) { cancelled = YES; }
}

- (BOOL)cancelled {
    @synchronized(self) { return cancelled; }
}

- (void)finish:(id)unused {
    if (![self cancelled]) [delegate job:self finished:result];
    [delegate release];
    delegate = nil;
}

- (void)run {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    // Bound simultaneous TLS and JSON allocations even during rapid searches.
    static NSCondition *slots;
    static int active;
    @synchronized([TLJob class]) {
        if (!slots) slots = [[NSCondition alloc] init];
    }
    [slots lock];
    while (active >= 3 && ![self cancelled]) [slots wait];
    active++;
    [slots unlock];
    if (![self cancelled]) result = [[self load] retain];
    [slots lock];
    active--;
    [slots broadcast];
    [slots unlock];
    [self performSelectorOnMainThread:@selector(finish:) withObject:nil waitUntilDone:NO];
    [pool drain];
}

- (id)load {
    if (action == TLThumbnail) {
        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/mqdefault.jpg", input]];
        return [[TLHTTP open:url method:@"GET" headers:nil body:nil] dataWithLimit:128*1024];
    }
    if (action == TLSuggest) {
        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://suggestqueries-clients6.youtube.com/complete/search?client=youtube&ds=yt&hl=en&gl=US&q=%@", escape(input)]];
        NSData *body = [[TLHTTP open:url method:@"GET" headers:nil body:nil] dataWithLimit:65536];
        NSString *text = [[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] autorelease];
        NSRange start = [text rangeOfString:@"["], end = [text rangeOfString:@"]" options:NSBackwardsSearch];
        if (!text || start.location == NSNotFound || end.location <= start.location) return nil;
        TLJSON *j = [TLJSON parse:[[text substringWithRange:NSMakeRange(start.location, end.location-start.location+1)] dataUsingEncoding:NSUTF8StringEncoding]];
        int suggestions = [j next:[j first:1]];
        NSMutableArray *items = [NSMutableArray array];
        for (int i = [j first:suggestions]; i; i = [j next:i]) {
            NSString *name = [j string:i] ?: [j string:[j first:i]];
            if (name) [items addObject:name];
        }
        return items;
    }
    if (action == TLSearch) {
        TLJSON *j = call(@"search", [@"\"query\":" stringByAppendingString:quote(input)], Web, NULL);
        return list(j, [j field:@"contents" in:1]);
    }
    if (action == TLFeed) {
        NSArray *ids = [NSArray arrayWithObject:input];
        if ([input isEqualToString:@"FEwhat_to_watch"] || [input isEqualToString:@"FEtrending"])
            ids = [NSArray arrayWithObjects:input, @"UC-9-kyTW8ZkZNDHQJ6FgpwQ", @"UCYfdidRxbB8Qhf0Nx7ioOYw", @"UC4R8DWoMoI7CAwX8_LjQHig", nil];
        for (NSString *browse in ids) {
            if ([self cancelled]) break;
            NSAutoreleasePool *page = [[NSAutoreleasePool alloc] init];
            TLJSON *j = call(@"browse", [@"\"browseId\":" stringByAppendingString:quote(browse)], Web, NULL);
            NSArray *items = [list(j, [j field:@"contents" in:1]) retain];
            [page drain];
            if ([items count]) return [items autorelease];
            [items release];
        }
        return nil;
    }
    if (action == TLComments) {
        TLJSON *j = call(@"next", [@"\"continuation\":" stringByAppendingString:quote(input)], Web, NULL);
        NSMutableArray *comments = [NSMutableArray array];
        commentText(j, 1, comments);
        return comments;
    }
    if (action == TLDetail) {
        TLJSON *j = call(@"next", [@"\"videoId\":" stringByAppendingString:quote(input)], Web, NULL);
        int info = [j find:@"videoSecondaryInfoRenderer" in:1];
        int description = [j field:@"description" in:info];
        if (!description) description = [j field:@"attributedDescription" in:info];
        int owner = [j field:@"owner" in:info];
        NSString *channel = [j string:[j find:@"browseId" in:owner]] ?: @"";
        NSString *author = [j text:[j find:@"title" in:owner]];
        NSString *title = [j text:[j field:@"title" in:[j find:@"videoPrimaryInfoRenderer" in:1]]];
        if (!j) return nil;
        return [NSDictionary dictionaryWithObjectsAndKeys:[j text:description] ?: @"", @"description",
                title ?: @"", @"title", author ?: @"", @"author", channel, @"channel",
                commentToken(j, 1) ?: @"", @"comments", list(j, [j find:@"secondaryResults" in:1]), @"related", nil];
    }
    return [self resolve];
}

- (TLStream *)resolve {
    NSMutableArray *fallbacks = [NSMutableArray array];
    NSString *params = [NSString stringWithFormat:@"\"videoId\":%@,\"contentCheckOk\":true,\"racyCheckOk\":true", quote(input)];
    for (NSString *client in [NSArray arrayWithObjects:@"VISIONOS", @"IOS_PRODUCER", @"WEB_EMBEDDED_PLAYER", nil]) {
        if ([self cancelled]) return nil;
        NSAutoreleasePool *page = [[NSAutoreleasePool alloc] init];
        NSString *agent = nil;
        TLJSON *json = call(@"player", params, client, &agent);
        NSURL *mp4 = forceHLS ? nil : TLProgressive(json);
        TLStream *stream = [[TLStream alloc] init];
        stream.agent = agent;
        stream.client = client;
        if (mp4) {
            stream.url = mp4;
            stream.format = @"MP4 360p (itag 18)";
            [page drain];
            return [stream autorelease];
        }
        NSString *hls = field(json, [json field:@"streamingData" in:1], @"hlsManifestUrl");
        if ([hls hasPrefix:@"https://"]) {
            stream.url = [NSURL URLWithString:hls];
            [fallbacks addObject:stream];
        }
        [stream release];
        [page drain];
    }
    for (TLStream *source in fallbacks) {
        if ([self cancelled]) return nil;
        NSURL *base = nil;
        NSString *master = playlist(source.url, source.agent, &base);
        for (TLStream *variant in TLVariants(master, base)) {
            if ([self cancelled]) return nil;
            if (!validPlaylist(variant.url, source.agent) ||
                (variant.audio && !validPlaylist(variant.audio, source.agent))) continue;
            variant.agent = source.agent;
            variant.client = source.client;
            return variant;
        }
    }
    return nil;
}
@end
