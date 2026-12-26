#import "YouTube.h"
#import "HTTP.h"
#import "Diagnostics.h"
#import "Paired.h"
#import "Player.h"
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
    if ([profile hasSuffix:@"EMBEDDED_PLAYER"])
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
    int code = 0;
    NSData *data = [TLHTTP fetch:url headers:headers body:[body dataUsingEncoding:NSUTF8StringEncoding]
                           limit:3*1024*1024 status:&code];
    if (!data) TLImportantLog(@"API %@ client=%@ HTTP=%d request failed", endpoint, profile, code);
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

static NSString *playlist(NSURL *url, NSString *agent, NSURL **base) {
    TLHTTP *http = [TLHTTP playlist:url headers:[NSDictionary dictionaryWithObject:agent forKey:@"User-Agent"]];
    if (base) *base = http.url;
    NSData *body = [http dataWithLimit:1024*1024];
    if (!body) TLImportantLog(@"HLS playlist request failed HTTP=%d", http.status);
    return body ? [[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] autorelease] : nil;
}

@interface TLJob ()
+ (TLJob *)start:(TLAction)kind input:(NSString *)value candidates:(NSArray *)variants
    continuation:(NSString *)token excluding:(NSSet *)excluded delegate:(id<TLJobDelegate>)target;
- (id)load;
- (TLStream *)resolve;
@end

@implementation TLJob
@synthesize action, input, playbackFailure;

+ (TLJob *)start:(TLAction)kind input:(NSString *)value delegate:(id<TLJobDelegate>)target {
    return [self start:kind input:value candidates:nil continuation:nil excluding:nil delegate:target];
}

+ (TLJob *)retry:(NSString *)value candidates:(NSArray *)variants delegate:(id<TLJobDelegate>)target {
    return [self start:TLRetryHLS input:value candidates:variants continuation:nil excluding:nil delegate:target];
}

+ (TLJob *)nextPage:(TLAction)kind input:(NSString *)value continuation:(NSString *)token
          excluding:(NSSet *)excluded delegate:(id<TLJobDelegate>)target {
    return [self start:kind input:value candidates:nil continuation:token excluding:excluded delegate:target];
}

+ (TLJob *)start:(TLAction)kind input:(NSString *)value candidates:(NSArray *)variants
    continuation:(NSString *)token excluding:(NSSet *)excluded delegate:(id<TLJobDelegate>)target {
    TLJob *job = [[[self alloc] init] autorelease];
    job->continuation = [token copy];
    job->excludedIDs = [excluded copy];
    job->candidates = [variants retain];
    job->action = kind;
    job->input = [value copy];
    job->delegate = [target retain];
    job->queued = [NSDate timeIntervalSinceReferenceDate];
    job->forceHLS = kind == TLRetryHLS || [[NSUserDefaults standardUserDefaults] boolForKey:@"ForceHLS"];
    job->showShorts = [[NSUserDefaults standardUserDefaults] boolForKey:@"ShowShortsInSearch"];
    NSString *system = [UIDevice currentDevice].systemVersion;
    job->legacy = [system intValue] < 5;
    job->preferBaseline = [system intValue] == 3 && ![MPMoviePlayerController instancesRespondToSelector:@selector(view)];
    [NSThread detachNewThreadSelector:@selector(run) toTarget:job withObject:nil];
    return job;
}

- (void)dealloc {
    [input release];
    [delegate release];
    [result release];
    [candidates release];
    [continuation release];
    [excludedIDs release];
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
    static int active, playing;
    BOOL playback = action == TLPlay || action == TLRetryHLS;
    @synchronized([TLJob class]) {
        if (!slots) slots = [[NSCondition alloc] init];
    }
    [slots lock];
    while ((playback ? playing : active >= 2) && ![self cancelled])
        [slots waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    if (playback) playing++;
    else active++;
    [slots unlock];
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    if (![self cancelled]) {
        static NSString * const actions[] = {@"feed", @"search", @"shorts", @"suggest", @"detail",
                                             @"comments", @"play", @"retry-hls", @"thumbnail", @"related"};
        TLLog(@"job action=%@ queue=%ldms", actions[action], TLMillisSince(queued));
        [TLHTTP setCurrentJob:self];
        result = [[self load] retain];
        [TLHTTP setCurrentJob:nil];
        TLLog(@"job action=%@ success=%d cancelled=%d elapsed=%ldms", actions[action], result != nil, [self cancelled], TLMillisSince(start));
    }
    [slots lock];
    if (playback) playing--;
    else active--;
    [slots broadcast];
    [slots unlock];
    [self performSelectorOnMainThread:@selector(finish:) withObject:nil waitUntilDone:NO];
    [pool drain];
}

- (TLVideoFilter)videoFilter {
    if (action == TLShorts) return TLShortsOnly;
    if ((action == TLSearch && !showShorts) || (action == TLFeed && [input isEqualToString:@"FEwhat_to_watch"]))
        return TLHomeVideos;
    return TLAllVideos;
}

- (TLVideoPage *)loadContinuation {
    NSString *endpoint = action == TLFeed ? @"browse" : action == TLRelated ? @"next" : @"search";
    TLVideoFilter filter = [self videoFilter];
    NSString *token = continuation;
    NSMutableSet *visited = [NSMutableSet set];
    // Skip empty filtered batches without following a repeated token indefinitely.
    for (int attempt = 0; attempt < 3 && ![self cancelled]; attempt++) {
        [visited addObject:token];
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        TLJSON *json = call(endpoint, [@"\"continuation\":" stringByAppendingString:quote(token)], Web, NULL);
        int root = TLContinuationRoot(json);
        TLVideoPage *batch = root ? [TLReadVideoPage(json, root, filter, excludedIDs) retain] : nil;
        [pool drain];
        if (!batch) return nil;
        if ([batch.continuation length] && [visited containsObject:batch.continuation]) {
            TLVideoPage *last = [batch pageWithoutContinuation];
            [batch release];
            return last;
        }
        if ([[batch items] count] || ![batch hasNext]) return [batch autorelease];
        if (attempt == 2) {
            [batch release];
            return nil;
        }
        token = [[batch.continuation retain] autorelease];
        [batch release];
    }
    return nil;
}

- (id)load {
    if ([continuation length]) return [self loadContinuation];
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
        TLVideoPage *batch = TLReadVideoPage(j, [j field:@"contents" in:1], [self videoFilter], nil);
        TLLog(@"search shorts=%d results=%lu extract=%ldms", action == TLShorts, (unsigned long)[[batch items] count], TLMillisSince(start));
        return batch;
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
            TLVideoPage *batch = [TLReadVideoPage(j, [j field:@"contents" in:1], home ? TLHomeVideos : TLAllVideos, nil) retain];
            TLLog(@"browse results=%lu extract=%ldms", (unsigned long)[[batch items] count], TLMillisSince(start));
            [page drain];
            if ([[batch items] count] || [batch hasNext]) return [batch autorelease];
            [batch release];
        }
        return received ? TLReadVideoPage(nil, 0, TLAllVideos, nil) : nil;
    }
    if (action == TLComments) {
        TLJSON *j = call(@"next", [@"\"continuation\":" stringByAppendingString:quote(input)], Web, NULL);
        if (!j) return nil;
        NSArray *comments = TLReadComments(j);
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
                commentToken(j, 1) ?: @"", @"comments",
                TLReadVideoPage(j, [j find:@"secondaryResults" in:1], TLAllVideos, nil), @"related", nil];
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
        variant.backgroundAudio = variant.audio && TLBackgroundSupported();
        int status = TLLoadPlaylists(variant, self);
        if ([self cancelled]) {
            [pool drain];
            return nil;
        }
        if (status > 0) {
            variant.alternatives = [variants subarrayWithRange:NSMakeRange(index, [variants count]-index)];
            TLLog(@"HLS rendition height=%d codecs=%@ fps=%.3f", variant.height,
                  variant.codecs ?: @"unknown", variant.frameRate);
            TLImportantLog(@"HLS selected client=%@ format=%@ audio=%@", variant.client, variant.format,
                           paired ? @"local pair" : variant.audio ? @"separate" : @"combined");
        } else {
            TLImportantLog(@"HLS rejected client=%@ format=%@ reason=%s", variant.client, variant.format, TLPairResult(status));
            if (!playbackFailure || playbackFailure == TLBadPlaylist || status == TLMP4 || status == TLEncrypted)
                playbackFailure = status;
        }
        [pool drain];
        if (status > 0) return variant;
    }
    return nil;
}

- (TLStream *)resolve {
    if (candidates) return [self selectVariant:candidates];
    TLImportantLog(@"resolve video=%@ forceHLS=%d legacy=%d", input, forceHLS, legacy);
    NSMutableArray *fallbacks = [NSMutableArray array];
    NSString *duration = nil;
    NSString *params = [NSString stringWithFormat:@"\"videoId\":%@,\"contentCheckOk\":true,\"racyCheckOk\":true", quote(input)];
    NSArray *clients = [NSArray arrayWithObjects:@"VISIONOS", @"IOS_PRODUCER", @"WEB_EMBEDDED_PLAYER", nil];
    if (legacy) clients = [clients arrayByAddingObjectsFromArray:[NSArray arrayWithObjects:@"IOS", @"ANDROID", nil]];
    for (NSString *client in clients) {
        if ([self cancelled]) {
            [duration release];
            return nil;
        }
        NSAutoreleasePool *page = [[NSAutoreleasePool alloc] init];
        NSString *agent = nil;
        TLJSON *json = call(@"player", params, client, &agent);
        int streaming = [json field:@"streamingData" in:1];
        int details = [json field:@"videoDetails" in:1];
        if (!duration) {
            NSString *value = [field(json, details, @"isLive") boolValue] ? @"Live" :
                               TLDuration(field(json, details, @"lengthSeconds"));
            if (value) duration = [value copy];
        }
        NSString *status = field(json, [json field:@"playabilityStatus" in:1], @"status");
        NSString *hls = field(json, streaming, @"hlsManifestUrl");
        NSString *diagnostic = json ? @"skipped" : @"unavailable";
        NSArray *urls = forceHLS || !json ? nil : TLProgressiveForDevice(json, &diagnostic, preferBaseline);
        TLImportantLog(@"player client=%@ status=%@ itag18=%@ hls=%d", client, status ?: @"missing", diagnostic, [hls length] > 0);
        NSURL *mp4 = nil;
        for (NSURL *url in urls) {
            if ([self cancelled]) break;
            NSDictionary *fields = [NSDictionary dictionaryWithObjectsAndKeys:agent, @"User-Agent", @"bytes=0-1023", @"Range", nil];
            TLHTTP *http = [TLHTTP open:url method:@"GET" headers:fields body:nil];
            unsigned char bytes[1024];
            int used = 0;
            BOOL readFailed = NO;
            while (used < (int)sizeof(bytes) && (http.status == 200 || http.status == 206) && ![self cancelled]) {
                int n = [http read:bytes+used length:(int)sizeof(bytes)-used];
                if (n < 0) readFailed = YES;
                if (n <= 0) break;
                used += n;
            }
            NSString *failure = readFailed ? @"read failed" :
                TLMP4ProbeFailure(http.status, [http.headers objectForKey:@"content-range"],
                                  [NSData dataWithBytes:bytes length:used]);
            TLImportantLog(@"itag18 client=%@ HTTP=%d bytes=%d result=%@", client, http.status, used, failure ?: @"MP4");
            if (!failure) {
                mp4 = url;
                break;
            }
        }
        TLStream *stream = [[TLStream alloc] init];
        stream.agent = agent;
        stream.client = client;
        stream.duration = duration;
        double ttl = [field(json, streaming, @"expiresInSeconds") doubleValue];
        stream.expires = [NSDate timeIntervalSinceReferenceDate] + (ttl > 0 ? ttl : 300);
        if (mp4) {
            stream.url = mp4;
            stream.height = 360;
            stream.format = @"MP4 360p (itag 18)";
            [page drain];
            [duration release];
            return [stream autorelease];
        }
        if ([hls hasPrefix:@"https://"]) {
            stream.url = [NSURL URLWithString:hls];
            if (stream.url) [fallbacks addObject:stream];
        }
        [stream release];
        [page drain];
    }
    [duration release];
    NSMutableArray *combined = [NSMutableArray array], *paired = [NSMutableArray array];
    for (TLStream *source in fallbacks) {
        if ([self cancelled]) return nil;
        NSAutoreleasePool *page = [[NSAutoreleasePool alloc] init];
        NSURL *base = nil;
        NSString *master = playlist(source.url, source.agent, &base);
        NSArray *variants = TLVariants(master, base, legacy);
        if (![variants count] && !playbackFailure) {
            int reason = master ? TLPlaylistFailure(master) : TLVideoHTTP;
            if (reason != TLBadPlaylist) {
                playbackFailure = reason;
                TLImportantLog(@"HLS client=%@ rejected master reason=%s", source.client, TLPairResult(reason));
            }
        }
        TLImportantLog(@"HLS client=%@ legacy=%d compatible variants=%lu", source.client, legacy, (unsigned long)[variants count]);
        for (TLStream *variant in variants) {
            variant.agent = source.agent;
            variant.client = source.client;
            variant.duration = source.duration;
            variant.expires = source.expires;
            [(legacy && variant.audio ? paired : combined) addObject:variant];
        }
        [page drain];
    }
    [combined addObjectsFromArray:paired];
    return [self selectVariant:preferBaseline ? TLPreferBaseline(combined) : combined];
}
@end
