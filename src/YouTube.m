#import "YouTube.h"
#import "HTTP.h"
#import "Diagnostics.h"
#import "Paired.h"
#import <UIKit/UIKit.h>
#include <string.h>

static NSString *visitor;
static NSString * const Web = @"WEB";
static NSString * const Safari = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";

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
    } else if ([profile isEqualToString:@"IOS"]) {
        version = @"21.26.4";
        number = @"5";
        agent = @"com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";
        device = @",\"deviceMake\":\"Apple\",\"deviceModel\":\"iPhone16,2\",\"osName\":\"iPhone\",\"osVersion\":\"18.3.2.22D82\"";
    } else if ([profile isEqualToString:@"ANDROID"]) {
        version = @"21.26.364";
        number = @"3";
        agent = @"com.google.android.youtube/21.26.364 (Linux; U; Android 11) gzip";
        device = @",\"androidSdkVersion\":30,\"osName\":\"Android\",\"osVersion\":\"11\"";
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
    TLLog(@"API %@ client=%@", endpoint, profile);
    NSData *data = [TLHTTP fetch:url headers:headers body:[body dataUsingEncoding:NSUTF8StringEncoding] limit:3*1024*1024];
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    TLJSON *json = [TLJSON parse:data];
    TLLog(@"API %@ parsed=%d elapsed=%ldms", endpoint, json != nil, TLMillisSince(start));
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

static BOOL validPlaylist(NSURL *url, NSString *agent, BOOL legacy, BOOL probe) {
    NSURL *base = nil;
    NSString *text = playlist(url, agent, &base);
    NSMutableDictionary *segments = [NSMutableDictionary dictionary];
    NSString *rewritten = TLRewrite(text, base, @"", segments, legacy);
    if (!rewritten || !probe) return rewritten != nil;
    NSURL *first = nil;
    for (NSString *line in [rewritten componentsSeparatedByString:@"\n"]) {
        if ([line hasSuffix:@".ts"]) {
            first = [segments objectForKey:line];
            break;
        }
    }
    if (!first) return NO;
    NSDictionary *fields = [NSDictionary dictionaryWithObjectsAndKeys:agent, @"User-Agent",
                            @"bytes=0-16383", @"Range", nil];
    TLHTTP *http = [TLHTTP open:first method:@"GET" headers:fields body:nil];
    if (http.status != 200 && http.status != 206) return NO;
    NSMutableData *prefix = [NSMutableData dataWithCapacity:16384];
    unsigned char buffer[4096];
    int tracks = 0;
    while ([prefix length] < 16384 && !tracks) {
        int n = [http read:buffer length:(int)MIN(sizeof(buffer), 16384-[prefix length])];
        if (n <= 0) break;
        [prefix appendBytes:buffer length:n];
        tracks = TLTransportTracks([prefix bytes], [prefix length]);
    }
    TLImportantLog(@"HLS probe bytes=%lu H264=%d AAC=%d", (unsigned long)[prefix length],
          (tracks & TLTrackH264) != 0, (tracks & TLTrackAAC) != 0);
    return tracks == (TLTrackH264 | TLTrackAAC);
}

@interface TLJob ()
+ (TLJob *)start:(TLAction)kind input:(NSString *)value candidates:(NSArray *)variants delegate:(id<TLJobDelegate>)target;
- (id)load;
- (TLStream *)resolve;
@end

@implementation TLJob
@synthesize action, input;

+ (TLJob *)start:(TLAction)kind input:(NSString *)value delegate:(id<TLJobDelegate>)target {
    return [self start:kind input:value candidates:nil delegate:target];
}

+ (TLJob *)retry:(NSString *)value candidates:(NSArray *)variants delegate:(id<TLJobDelegate>)target {
    return [self start:TLRetryHLS input:value candidates:variants delegate:target];
}

+ (TLJob *)start:(TLAction)kind input:(NSString *)value candidates:(NSArray *)variants delegate:(id<TLJobDelegate>)target {
    TLJob *job = [[[self alloc] init] autorelease];
    job->candidates = [variants retain];
    job->action = kind;
    job->input = [value copy];
    job->delegate = [target retain];
    job->queued = [NSDate timeIntervalSinceReferenceDate];
    job->forceHLS = kind == TLRetryHLS || [[NSUserDefaults standardUserDefaults] boolForKey:@"ForceHLS"];
    job->legacy = [[[UIDevice currentDevice] systemVersion] intValue] < 5;
    [NSThread detachNewThreadSelector:@selector(run) toTarget:job withObject:nil];
    return job;
}

- (void)dealloc {
    [input release];
    [delegate release];
    [result release];
    [candidates release];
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
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    if (![self cancelled]) {
        static NSString * const actions[] = {@"feed", @"search", @"shorts", @"suggest", @"detail",
                                             @"comments", @"play", @"retry-hls", @"thumbnail"};
        TLLog(@"job action=%@ queue=%ldms", actions[action], TLMillisSince(queued));
        result = [[self load] retain];
        TLLog(@"job action=%@ success=%d cancelled=%d elapsed=%ldms", actions[action], result != nil, [self cancelled], TLMillisSince(start));
    }
    [slots lock];
    active--;
    [slots broadcast];
    [slots unlock];
    [self performSelectorOnMainThread:@selector(finish:) withObject:nil waitUntilDone:NO];
    [pool drain];
}

- (id)load {
    if (action == TLThumbnail) {
        NSData *image = [TLHTTP fetch:TLThumbnailURL(input) headers:nil body:nil limit:64*1024];
        if (!image) TLImportantLog(@"thumbnail failed video=%@", input);
        return image;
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
    if (action == TLSearch || action == TLShorts) {
        TLJSON *j = call(@"search", [@"\"query\":" stringByAppendingString:quote(input)], Web, NULL);
        if (!j) return nil;
        NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
        NSArray *items = TLVideos(j, [j field:@"contents" in:1], action == TLShorts ? TLShortsOnly : TLAllVideos);
        TLLog(@"search shorts=%d results=%lu extract=%ldms", action == TLShorts, (unsigned long)[items count], TLMillisSince(start));
        return items;
    }
    if (action == TLFeed) {
        NSArray *ids = [NSArray arrayWithObject:input];
        BOOL home = [input isEqualToString:@"FEwhat_to_watch"];
        if (home)
            ids = [NSArray arrayWithObjects:@"UCYfdidRxbB8Qhf0Nx7ioOYw", @"UC-9-kyTW8ZkZNDHQJ6FgpwQ", nil];
        else if ([input isEqualToString:@"FEtrending"])
            ids = [NSArray arrayWithObjects:input, @"UC4R8DWoMoI7CAwX8_LjQHig", nil];
        BOOL received = NO;
        for (NSString *browse in ids) {
            if ([self cancelled]) break;
            NSAutoreleasePool *page = [[NSAutoreleasePool alloc] init];
            TLLog(@"browse source=%@", browse);
            TLJSON *j = call(@"browse", [@"\"browseId\":" stringByAppendingString:quote(browse)], Web, NULL);
            if (j) received = YES;
            NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
            NSArray *items = [TLVideos(j, [j field:@"contents" in:1], home ? TLHomeVideos : TLAllVideos) retain];
            TLLog(@"browse results=%lu extract=%ldms", (unsigned long)[items count], TLMillisSince(start));
            [page drain];
            if ([items count]) return [items autorelease];
            [items release];
        }
        return received ? [NSArray array] : nil;
    }
    if (action == TLComments) {
        TLJSON *j = call(@"next", [@"\"continuation\":" stringByAppendingString:quote(input)], Web, NULL);
        if (!j) return nil;
        NSMutableArray *comments = [NSMutableArray array];
        commentText(j, 1, comments);
        TLLog(@"comments count=%lu", (unsigned long)[comments count]);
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
                commentToken(j, 1) ?: @"", @"comments", TLVideos(j, [j find:@"secondaryResults" in:1], TLAllVideos), @"related", nil];
    }
    return [self resolve];
}

- (TLStream *)selectVariant:(NSArray *)variants {
    NSUInteger index = 0;
    for (TLStream *variant in variants) {
        index++;
        if ([self cancelled]) return nil;
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        BOOL paired = variant.legacy && variant.audio;
        BOOL valid = paired ? TLProbePair(variant) :
            validPlaylist(variant.url, variant.agent, legacy, variant.needsTrackProbe || legacy) &&
            (!variant.audio || validPlaylist(variant.audio, variant.agent, NO, NO));
        if (valid) {
            variant.alternatives = [variants subarrayWithRange:NSMakeRange(index, [variants count]-index)];
            TLImportantLog(@"HLS selected client=%@ format=%@ audio=%@", variant.client, variant.format,
                           paired ? @"local pair" : variant.audio ? @"separate" : @"combined");
        } else TLImportantLog(@"HLS rejected client=%@ format=%@", variant.client, variant.format);
        [pool drain];
        if (valid) return variant;
    }
    return nil;
}

- (TLStream *)resolve {
    if (candidates) return [self selectVariant:candidates];
    TLImportantLog(@"resolve video=%@ forceHLS=%d legacy=%d", input, forceHLS, legacy);
    NSMutableArray *fallbacks = [NSMutableArray array];
    NSString *params = [NSString stringWithFormat:@"\"videoId\":%@,\"contentCheckOk\":true,\"racyCheckOk\":true", quote(input)];
    NSArray *clients = [NSArray arrayWithObjects:@"VISIONOS", @"IOS_PRODUCER", @"WEB_EMBEDDED_PLAYER", nil];
    if (legacy) clients = [clients arrayByAddingObjectsFromArray:[NSArray arrayWithObjects:@"IOS", @"ANDROID", nil]];
    for (NSString *client in clients) {
        if ([self cancelled]) return nil;
        NSAutoreleasePool *page = [[NSAutoreleasePool alloc] init];
        NSString *agent = nil;
        TLJSON *json = call(@"player", params, client, &agent);
        int streaming = [json field:@"streamingData" in:1];
        NSString *status = field(json, [json field:@"playabilityStatus" in:1], @"status");
        NSString *hls = field(json, streaming, @"hlsManifestUrl");
        NSURL *mp4 = forceHLS ? nil : TLProgressive(json);
        TLImportantLog(@"player client=%@ status=%@ progressive=%d hls=%d", client, status ?: @"missing", mp4 != nil, [hls length] > 0);
        TLStream *stream = [[TLStream alloc] init];
        stream.agent = agent;
        stream.client = client;
        double ttl = [field(json, streaming, @"expiresInSeconds") doubleValue];
        stream.expires = [NSDate timeIntervalSinceReferenceDate] + (ttl > 0 ? ttl : 300);
        if (mp4) {
            stream.url = mp4;
            stream.format = @"MP4 360p (itag 18)";
            [page drain];
            return [stream autorelease];
        }
        if ([hls hasPrefix:@"https://"]) {
            stream.url = [NSURL URLWithString:hls];
            if (stream.url) [fallbacks addObject:stream];
        }
        [stream release];
        [page drain];
    }
    NSMutableArray *combined = [NSMutableArray array], *paired = [NSMutableArray array];
    for (TLStream *source in fallbacks) {
        if ([self cancelled]) return nil;
        NSAutoreleasePool *page = [[NSAutoreleasePool alloc] init];
        NSURL *base = nil;
        NSString *master = playlist(source.url, source.agent, &base);
        NSArray *variants = TLVariants(master, base, legacy);
        TLImportantLog(@"HLS client=%@ legacy=%d compatible variants=%lu", source.client, legacy, (unsigned long)[variants count]);
        for (TLStream *variant in variants) {
            variant.agent = source.agent;
            variant.client = source.client;
            variant.expires = source.expires;
            [(legacy && variant.audio ? paired : combined) addObject:variant];
        }
        [page drain];
    }
    [combined addObjectsFromArray:paired];
    return [self selectVariant:combined];
}
@end
