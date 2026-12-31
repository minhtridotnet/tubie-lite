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

static TLJSON *call(NSString *endpoint, NSString *parameters, NSString *profile, NSString *videoID, NSString **agentOut) {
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
        agent = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15,gzip(gfe)";
        extra = @",\"thirdParty\":{\"embedUrl\":\"https://github.com/minhtridotnet/tubie-ios\"}";
    }
    if (agentOut) *agentOut = agent;
    NSMutableDictionary *headers = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        agent, @"User-Agent", number, @"X-YouTube-Client-Name", version, @"X-YouTube-Client-Version",
        @"https://www.youtube.com", @"Origin", @"en", @"Accept-Language", nil];
    if ([profile isEqualToString:@"WEB_EMBEDDED_PLAYER"] && TLVideoID(videoID))
        [headers setObject:[@"https://www.youtube.com/embed/" stringByAppendingString:videoID] forKey:@"Referer"];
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
    if (!data) {
        TLImportantLog(@"API %@ client=%@ HTTP=%d request failed", endpoint, profile, code);
        return nil;
    }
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
    continuation:(NSString *)token excluding:(NSSet *)excluded delegate:(id<TLJobDelegate>)target route:(TLVideoRoute)requestRoute;
- (id)load;
- (TLStream *)resolve;
- (TLStream *)repair;
- (TLStream *)probeRepair;
- (BOOL)playableAudio:(TLStream *)track;
@end

@implementation TLJob
@synthesize action, input, playbackFailure, playerAccess, repairReport, route, profileRejected;

+ (TLJob *)start:(TLAction)kind input:(NSString *)value delegate:(id<TLJobDelegate>)target {
    return [self start:kind input:value candidates:nil continuation:nil excluding:nil delegate:target route:(TLVideoRoute){0}];
}

+ (TLJob *)home:(TLHomeMix *)mix delegate:(id<TLJobDelegate>)target {
    return [self start:TLFeed input:@"FEwhat_to_watch" candidates:[NSArray arrayWithObject:mix]
          continuation:nil excluding:nil delegate:target route:(TLVideoRoute){0}];
}

+ (TLJob *)audio:(NSString *)value live:(BOOL)live fallback:(TLStream *)fallback hlsOnly:(BOOL)hlsOnly delegate:(id<TLJobDelegate>)target {
    return [self start:hlsOnly ? TLAudioHLS : TLAudio input:value candidates:fallback ? [NSArray arrayWithObject:fallback] : nil
          continuation:nil excluding:nil delegate:target route:(TLVideoRoute){.kind=live ? TLVideoLive : TLVideoUnknown}];
}

+ (TLJob *)repair:(NSString *)value route:(TLVideoRoute)requestRoute delegate:(id<TLJobDelegate>)target {
    return [self start:TLRepair input:value candidates:nil continuation:nil excluding:nil delegate:target route:requestRoute];
}

+ (TLJob *)testRepair:(NSString *)pattern video:(NSString *)key delegate:(id<TLJobDelegate>)target {
    return [self start:TLTestRepair input:key candidates:[NSArray arrayWithObject:pattern]
          continuation:nil excluding:nil delegate:target route:(TLVideoRoute){0}];
}

+ (TLJob *)verify:(NSArray *)items delegate:(id<TLJobDelegate>)target {
    return [self start:TLVerifyMusic input:nil candidates:items continuation:nil excluding:nil delegate:target route:(TLVideoRoute){0}];
}

+ (TLJob *)play:(NSString *)value route:(TLVideoRoute)requestRoute retry:(BOOL)retry
       candidates:(NSArray *)variants delegate:(id<TLJobDelegate>)target {
    return [self start:retry ? TLRetryHLS : TLPlay input:value candidates:variants
          continuation:nil excluding:nil delegate:target route:requestRoute];
}

+ (TLJob *)nextPage:(TLAction)kind input:(NSString *)value continuation:(NSString *)token
          excluding:(NSSet *)excluded delegate:(id<TLJobDelegate>)target {
    return [self start:kind input:value candidates:nil continuation:token excluding:excluded delegate:target route:(TLVideoRoute){0}];
}

+ (TLJob *)start:(TLAction)kind input:(NSString *)value candidates:(NSArray *)variants
    continuation:(NSString *)token excluding:(NSSet *)excluded delegate:(id<TLJobDelegate>)target route:(TLVideoRoute)requestRoute {
    TLJob *job = [[[self alloc] init] autorelease];
    job->continuation = [token copy];
    job->excludedIDs = [excluded copy];
    job->candidates = [variants retain];
    job->action = kind;
    job->input = [value copy];
    job->delegate = [target retain];
    job->queued = [NSDate timeIntervalSinceReferenceDate];
    if (kind == TLPlay || kind == TLRetryHLS || kind == TLRepair || kind == TLTestRepair || kind == TLAudio || kind == TLAudioHLS) {
        job->route = requestRoute;
        job->videoSettings = [TLVideoSettings() retain];
        job->baselineOnly = [[job->videoSettings objectForKey:@"baseline"] boolValue];
        job->quality = TLResolution();
        job->tier = TLQualityTier();
        job->repairTemplate = [(kind == TLTestRepair ? [variants lastObject] :
                               [job->videoSettings objectForKey:@"server"]) copy];
    }
    job->showShorts = [[NSUserDefaults standardUserDefaults] boolForKey:@"ShowShortsInSearch"];
    NSString *system = [UIDevice currentDevice].systemVersion;
    job->legacy = [system intValue] < 5;
    job->preferBaseline = TLArmv6();
    [NSThread detachNewThreadSelector:@selector(run) toTarget:job withObject:nil];
    return job;
}

- (void)dealloc {
    [input release];
    [delegate release];
    [result release];
    [candidates release];
    [videoSettings release];
    [repairTemplate release];
    [repairReport release];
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
    if (![self cancelled]) {
        TLLog(@"Main thread job callback action=%d", action);
        [delegate job:self finished:result];
    }
    [delegate release];
    delegate = nil;
}

- (void)run {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    // Bound simultaneous TLS and JSON allocations even during rapid searches.
    static NSCondition *slots;
    static int active, playing, verifying;
    BOOL playback = action == TLPlay || action == TLRetryHLS || action == TLRepair || action == TLAudio || action == TLAudioHLS;
    @synchronized([TLJob class]) {
        if (!slots) slots = [[NSCondition alloc] init];
    }
    BOOL verification = action == TLVerifyMusic;
    [slots lock];
    while ((playback ? playing : verification ? verifying || active : active >= 2) && ![self cancelled])
        [slots waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    if (playback) playing++;
    else if (verification) verifying++;
    else active++;
    [slots unlock];
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    if (![self cancelled]) {
        static NSString * const actions[] = {@"feed", @"search", @"shorts", @"suggest", @"detail",
                                             @"comments", @"play", @"retry-hls", @"thumbnail", @"related", @"phone-poster", @"pad-poster", @"audio", @"repair", @"test-repair", @"music", @"audio-hls", @"grid-thumbnail", @"topic-search"};
        TLLog(@"job action=%@ queue=%ldms", actions[action], TLMillisSince(queued));
        [TLHTTP setCurrentJob:self];
        result = [[self load] retain];
        if (result && (action == TLPlay || action == TLRetryHLS || action == TLRepair))
            [(TLStream *)result setVideoSettings:videoSettings];
        [TLHTTP setCurrentJob:nil];
        TLLog(@"job action=%@ success=%d cancelled=%d elapsed=%ldms", actions[action], result != nil, [self cancelled], TLMillisSince(start));
    }
    [slots lock];
    if (playback) playing--;
    else if (verification) verifying--;
    else active--;
    [slots broadcast];
    [slots unlock];
    [self performSelectorOnMainThread:@selector(finish:) withObject:nil waitUntilDone:NO];
    [pool drain];
}

- (TLVideoFilter)videoFilter {
    if (action == TLShorts) return TLShortsOnly;
    if (action == TLTopicSearch || action == TLFeed) {
        if ([input isEqualToString:[TLTopicIDs() lastObject]]) return TLLiveOnly;
        if ([TLTopicIDs() containsObject:input]) return TLHomeVideos;
    }
    if (action == TLSearch && !showShorts) return TLHomeVideos;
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
        TLJSON *json = call(endpoint, [@"\"continuation\":" stringByAppendingString:quote(token)], Web, nil, NULL);
        int root = TLContinuationRoot(json);
        TLVideoPage *batch = root ? [TLReadVideoPage(json, root, filter, excludedIDs) retain] : nil;
        [pool drain];
        if (!batch) return nil;
        TLVideoPage *last = [batch avoidingRepeatedTokens:visited];
        if (last != batch) {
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

- (void)deliverMusic:(NSDictionary *)item {
    if (![self cancelled]) [delegate job:self verified:item];
}

- (id)verifyMusic {
    static NSMutableDictionary *categories;
    for (NSDictionary *item in candidates) {
        if ([self cancelled]) break;
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSString *key = [item objectForKey:@"id"];
        NSString *category = [item objectForKey:@"category"] ?: [categories objectForKey:key];
        if (!category && TLVideoID(key)) {
            NSString *params = [@"\"videoId\":" stringByAppendingString:quote(key)];
            TLJSON *json = call(@"player", params, Web, nil, NULL);
            category = TLCategory(json, 1);
            if (!category && ![self cancelled]) category = TLCategory(call(@"player", params, @"VISIONOS", nil, NULL), 1);
            if (category) {
                if (!categories) categories = [[NSMutableDictionary alloc] init];
                if ([categories count] >= 256) [categories removeAllObjects];
                [categories setObject:category forKey:key];
            }
        }
        if ([category isEqualToString:@"Music"]) {
            NSMutableDictionary *confirmed = [NSMutableDictionary dictionaryWithDictionary:item];
            [confirmed setObject:category forKey:@"category"];
            [self performSelectorOnMainThread:@selector(deliverMusic:) withObject:confirmed waitUntilDone:YES];
        }
        [pool drain];
    }
    return nil;
}

- (TLVideoPage *)browse:(NSString *)topic token:(NSString *)token {
    NSString *field = [token length] ? @"continuation" : @"browseId";
    NSString *params = [NSString stringWithFormat:@"\"%@\":%@", field, quote([token length] ? token : topic)];
    TLJSON *json = call(@"browse", params, Web, nil, NULL);
    if (!json) return nil;
    int root = [token length] ? TLContinuationRoot(json) : [json field:@"contents" in:1];
    TLVideoPage *batch = TLReadVideoPage(json, root, [self videoFilter], nil);
    TLLog(@"browse source=%@ results=%lu", topic, (unsigned long)[[batch items] count]);
    return batch;
}

- (void)deliverPreview:(NSArray *)videos {
    if (![self cancelled] && [delegate respondsToSelector:@selector(job:preview:)])
        [delegate job:self preview:videos];
}

- (TLVideoPage *)loadHome {
    TLHomeMix *mix = [[[candidates lastObject] copy] autorelease];
    BOOL received = NO;
    for (NSString *topic in TLTopicIDs()) {
        if ([self cancelled]) return nil;
        NSString *token = [mix tokenForTopic:topic];
        if (!token) continue;
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        TLVideoPage *batch = [self browse:topic token:token];
        if (batch) received = YES;
        [mix addPage:batch topic:topic];
        if ([[batch items] count]) {
            TLHomeMix *preview = [mix copy];
            NSArray *videos = [[preview nextPage] items];
            [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:videos waitUntilDone:YES];
            [preview release];
        }
        [pool drain];
    }
    TLVideoPage *page = [mix nextPage];
    return received || [[page items] count] ? page : nil;
}

- (TLVideoPage *)searchTopic {
    NSString *query = TLTopicQuery(input);
    if (!query) return nil;
    TLJSON *json = call(@"search", [@"\"query\":" stringByAppendingString:quote(query)], Web, nil, NULL);
    if (!json) return nil;
    TLVideoPage *batch = TLReadVideoPage(json, [json field:@"contents" in:1], [self videoFilter], excludedIDs);
    [batch markTopicPage:TLTopicSearch];
    return batch;
}

- (id)load {
    if (action == TLRepair || action == TLTestRepair) return [self repair];
    if (action == TLVerifyMusic) return [self verifyMusic];
    if ([continuation length]) {
        TLVideoPage *batch = [self loadContinuation];
        if (action == TLTopicSearch || (action == TLFeed && TLTopicQuery(input))) {
            [batch markTopicPage:action];
            if (batch && ![[batch items] count] && ![batch.continuation length] && action == TLFeed)
                return [self searchTopic];
        }
        return batch;
    }
    if (action == TLTopicSearch) return [self searchTopic];
    if (action == TLThumbnail || action == TLGridThumbnail || action == TLPhonePoster || action == TLPadPoster) {
        NSURL *url = action == TLThumbnail ? TLThumbnailURL(input) : TLPosterURL(input, action == TLPadPoster);
        NSData *image = [TLHTTP fetch:url headers:nil body:nil limit:action == TLThumbnail ? 64*1024 : 256*1024];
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
        TLJSON *j = call(@"search", [@"\"query\":" stringByAppendingString:quote(input)], Web, nil, NULL);
        if (!j) return nil;
        NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
        TLVideoPage *batch = TLReadVideoPage(j, [j field:@"contents" in:1], [self videoFilter], nil);
        TLLog(@"search shorts=%d results=%lu extract=%ldms", action == TLShorts, (unsigned long)[[batch items] count], TLMillisSince(start));
        return batch;
    }
    if (action == TLFeed) {
        if ([input isEqualToString:@"FEwhat_to_watch"]) return [self loadHome];
        TLVideoPage *batch = [self browse:input token:nil];
        if (TLTopicQuery(input)) {
            if (batch && ![[batch items] count] && ![batch.continuation length]) return [self searchTopic];
            [batch markTopicPage:TLFeed];
        }
        return batch;
    }
    if (action == TLComments) {
        TLJSON *j = call(@"next", [@"\"continuation\":" stringByAppendingString:quote(input)], Web, nil, NULL);
        if (!j) return nil;
        NSArray *comments = TLReadComments(j);
        TLLog(@"comments count=%lu", (unsigned long)[comments count]);
        return comments;
    }
    if (action == TLDetail) {
        TLJSON *j = call(@"next", [@"\"videoId\":" stringByAppendingString:quote(input)], Web, nil, NULL);
        if (!j) return nil;
        NSMutableDictionary *detail = [NSMutableDictionary dictionaryWithDictionary:TLVideoDetails(j)];
        int info = [j find:@"videoSecondaryInfoRenderer" in:1];
        int description = [j field:@"description" in:info];
        if (!description) description = [j field:@"attributedDescription" in:info];
        int owner = [j field:@"owner" in:info];
        NSString *channel = [j string:[j find:@"browseId" in:owner]] ?: @"";
        NSString *author = [j text:[j find:@"title" in:owner]];
        [detail setObject:[j text:description] ?: @"" forKey:@"description"];
        [detail setObject:author ?: @"" forKey:@"author"];
        [detail setObject:channel forKey:@"channel"];
        [detail setObject:commentToken(j, 1) ?: @"" forKey:@"comments"];
        [detail setObject:TLReadVideoPage(j, [j find:@"secondaryResults" in:1], TLAllVideos, nil) forKey:@"related"];
        return detail;
    }
    return [self resolve];
}

- (void)recordFailure:(int)status stream:(TLStream *)stream {
    if (status == TLFilteredProfile || status == TLUnverifiedProfile) {
        profileRejected = YES;
        if (playbackFailure != TLFilteredProfile) playbackFailure = status;
        return;
    }
    if (profileRejected) return;
    if (status == TLQualityUnavailable && !quality) status = TLBadPlaylist;
    if (!playbackFailure || playbackFailure == TLBadPlaylist || playbackFailure == TLQualityUnavailable ||
        status == TLBadProfile || (playbackFailure != TLBadProfile && (status == TLMP4 || status == TLEncrypted)))
        playbackFailure = status;
}

- (BOOL)skipStream:(TLStream *)stream {
    int reason = TLStreamRejection(input, stream);
    if (!reason) return NO;
    TLLog(@"skipping failed client=%@ format=%@ reason=%s", stream.client, stream.format, TLPairResult(reason));
    [self recordFailure:reason stream:stream];
    return YES;
}

- (TLStream *)selectVariant:(NSArray *)variants {
    NSUInteger index = 0;
    NSMutableDictionary *shared = [NSMutableDictionary dictionary];
    for (TLStream *variant in variants) {
        index++;
        if ([self cancelled]) return nil;
        if (variant.tier != tier || (quality && variant.height && variant.height != quality)) continue;
        if (action != TLTestRepair && [self skipStream:variant]) continue;
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        BOOL paired = variant.legacy && variant.audio;
        variant.backgroundAudio = variant.audio && TLBackgroundSupported();
        variant.baselineOnly = baselineOnly;
        variant.requestedHeight = quality;
        if (variant.audio && !variant.audioList) variant.audioList = [shared objectForKey:variant.audio];
        int status = TLLoadPlaylists(variant, self);
        if ([variant.client isEqualToString:@"TubeRepair"] && variant.profile) repairProfile = variant.profile;
        if (variant.audio && variant.audioList.ended) [shared setObject:variant.audioList forKey:variant.audio];
        if ([self cancelled]) {
            [pool drain];
            return nil;
        }
        if (status > 0) {
            variant.alternatives = [variants subarrayWithRange:NSMakeRange(index, [variants count]-index)];
            for (TLStream *other in variant.alternatives)
                if (other.audio && [other.audio isEqual:variant.audio] && variant.audioList.ended)
                    other.audioList = variant.audioList;
            TLLog(@"HLS rendition height=%d codecs=%@ fps=%.3f", variant.height,
                  variant.codecs ?: @"unknown", variant.frameRate);
            TLImportantLog(@"HLS candidate client=%@ format=%@ audio=%@", variant.client, variant.format,
                           paired ? @"local pair" : variant.audio ? @"separate" : @"combined");
        } else {
            TLImportantLog(@"HLS rejected client=%@ format=%@ reason=%s", variant.client, variant.format, TLPairResult(status));
            [self recordFailure:status stream:variant];
        }
        [pool drain];
        if (status > 0) {
            if (variant.suspect) TLImportantLog(@"Trying video despite decoder flags client=%@ format=%@", variant.client, variant.format);
            return variant;
        }
    }
    return nil;
}

- (NSArray *)variantsFor:(TLStream *)source {
    NSURL *base = nil;
    NSString *master = playlist(source.url, source.agent, &base);
    BOOL audioOnly = action == TLAudio || action == TLAudioHLS;
    NSArray *variants = audioOnly ? TLAudioVariants(master, base) :
        TLVariantsForProbe(master, base, legacy, tier, baselineOnly);
    if (![variants count]) {
        int reason = master ? TLPlaylistFailure(master) : TLVideoHTTP;
        [self recordFailure:reason stream:source];
        TLImportantLog(@"HLS client=%@ rejected master reason=%s", source.client, TLPairResult(reason));
    }
    TLImportantLog(@"HLS client=%@ legacy=%d compatible variants=%lu", source.client, legacy, (unsigned long)[variants count]);
    NSMutableArray *matches = [NSMutableArray array];
    for (TLStream *variant in variants) {
        if (!audioOnly && quality && variant.height != quality) continue;
        variant.agent = source.agent;
        variant.client = source.client;
        variant.duration = source.duration;
        variant.seconds = source.seconds;
        variant.expires = source.expires;
        variant.inspect = source.inspect || tier != TLStandard;
        variant.strictProfile = source.strictProfile;
        variant.requestedHeight = quality;
        [matches addObject:variant];
    }
    return matches;
}

- (TLStream *)repair {
    if (action != TLTestRepair && !TLCanUseRepair(route)) return nil;
    if (![repairTemplate length] || [self cancelled]) return nil;
    route.repairTried = YES;
    TLStream *selected = [self probeRepair];
    if (action == TLTestRepair && [repairReport length] && (selected || repairProfile || profileRejected)) {
        int detected = selected ? selected.profile : repairProfile;
        NSString *profile = TLProfileName(detected);
        NSString *filter = @"Filter off";
        if (baselineOnly) {
            if (profileRejected && !selected) filter = @"Filtered";
            else filter = detected == 66 ? @"Baseline accepted" : @"Baseline required";
        }
        self.repairReport = [NSString stringWithFormat:@"%@\nH.264 %@ - %@", repairReport, profile, filter];
        TLImportantLog(@"TubeRepair profile=%@ filter=%@", profile, filter);
    }
    return selected;
}

- (TLStream *)probeRepair {
    NSURL *url = TLTubeRepairURL(repairTemplate, input, quality);
    if (!url || [self cancelled]) return nil;
    TLStream *source = [[[TLStream alloc] init] autorelease];
    source.client = @"TubeRepair";
    source.url = url;
    source.agent = @"TubieLite/0.1.0";
    source.legacy = legacy;
    source.strictProfile = preferBaseline;
    source.baselineOnly = baselineOnly;
    source.inspect = YES;
    source.requestedHeight = quality;
    source.tier = tier;
    source.expires = [NSDate timeIntervalSinceReferenceDate] + 300;
    source.rendition = [NSString stringWithFormat:@"MP4 direct %d", quality];
    TLImportantLog(@"TubeRepair request video=%@ quality=%d scheme=%@", input, quality, [url scheme]);
    int status = TLProbeDirect(source, self, YES);
    repairProfile = source.profile;
    if ([self cancelled]) return nil;
    if (status == TLMediaHLS) {
        // Let the streaming playlist reader handle long VOD lists. The first TS supplies the dimensions.
        source.variant = @"#EXT-X-STREAM-INF:BANDWIDTH=500000";
        source.rendition = [NSString stringWithFormat:@"HLS direct %d", quality];
        source.needsTrackProbe = YES;
        return [self selectVariant:[NSArray arrayWithObject:source]];
    }
    if (status == TLMasterHLS) {
        NSArray *variants = [self variantsFor:source];
        return [self selectVariant:preferBaseline ? TLPreferBaseline(variants) : variants];
    }
    if (status == TLDirectMP4 && (action == TLTestRepair || ![self skipStream:source])) return source;
    if (status < 0) [self recordFailure:status stream:source];
    TLImportantLog(@"TubeRepair rejected result=%s", status < 0 ? TLPairResult(status) : "excluded MP4");
    return nil;
}

- (TLStream *)resolve {
    TLImportantLog(@"resolve video=%@ legacy=%d live=%d quality=%d tier=%d", input, legacy, route.kind == TLVideoLive, quality, tier);
    if (quality) playbackFailure = TLQualityUnavailable;
    BOOL audioOnly = action == TLAudio || action == TLAudioHLS;
    if (candidates && !audioOnly) {
        TLStream *selected = [self selectVariant:candidates];
        return selected ?: [self repair];
    }
    NSString *params = [NSString stringWithFormat:@"\"videoId\":%@,\"contentCheckOk\":true,\"racyCheckOk\":true", quote(input)];
    NSArray *uploads = [videoSettings objectForKey:@"uploads"];
    NSArray *live = [videoSettings objectForKey:@"live"];
    NSArray *order = route.kind == TLVideoLive ? live : uploads;
    NSMutableSet *visited = [NSMutableSet set];
    NSMutableArray *audioSources = [NSMutableArray array];
    BOOL deferredRepair = NO;
    NSMutableArray *tracks = [NSMutableArray array];
    while (![self cancelled]) {
        NSString *client = nil;
        for (NSString *name in order) {
            if (![visited containsObject:name]) {
                client = name;
                break;
            }
        }
        if (!client) break;
        [visited addObject:client];
        if ([client isEqualToString:@"TubeRepair"]) {
            if (audioOnly || route.repairTried) continue;
            route.repairFirst = [visited count] == 1;
            // Keep the first player response for local playback if the server fails.
            if (route.kind == TLVideoUnknown) {
                deferredRepair = YES;
                continue;
            }
            TLStream *selected = [self repair];
            if (selected) return selected;
            continue;
        }
        NSAutoreleasePool *page = [[NSAutoreleasePool alloc] init];
        NSString *agent = nil;
        TLJSON *json = call(@"player", params, client, input, &agent);
        int streaming = [json field:@"streamingData" in:1];
        int details = [json field:@"videoDetails" in:1];
        route.kind = TLUpdateVideoType(route.kind, json);
        if (route.kind == TLVideoLive) order = live;
        if (deferredRepair && TLCanUseRepair(route)) {
            deferredRepair = NO;
            TLStream *selected = [[self repair] retain];
            if (selected) {
                [page drain];
                return [selected autorelease];
            }
        }
        NSString *status = field(json, [json field:@"playabilityStatus" in:1], @"status");
        playerAccess = TLUpdatePlayerAccess(playerAccess, status, streaming != 0);
        NSString *hls = field(json, streaming, @"hlsManifestUrl");
        NSString *diagnostic = json ? @"skipped" : @"unavailable";
        BOOL allowMP4 = !audioOnly && action != TLRetryHLS && (!quality || quality == 360);
        NSMutableDictionary *codecs = baselineOnly && allowMP4 ? [NSMutableDictionary dictionary] : nil;
        NSArray *urls = allowMP4 && json ? TLProgressiveWithCodecs(json, &diagnostic, preferBaseline, codecs) : nil;
        TLImportantLog(@"player client=%@ status=%@ itag18=%@ hls=%d live=%d", client, status ?: @"missing",
                       diagnostic, [hls length] > 0, order == live);
        TLStream *stream = [[TLStream alloc] init];
        stream.agent = agent;
        stream.client = client;
        stream.duration = [field(json, details, @"isLive") boolValue] ? @"Live" :
                          TLDuration(field(json, details, @"lengthSeconds"));
        stream.seconds = [field(json, details, @"lengthSeconds") doubleValue];
        stream.strictProfile = preferBaseline;
        stream.inspect = preferBaseline || quality != 0 || tier != TLStandard;
        stream.tier = tier;
        stream.requestedHeight = quality;
        double ttl = [field(json, streaming, @"expiresInSeconds") doubleValue];
        stream.expires = [NSDate timeIntervalSinceReferenceDate] + (ttl > 0 ? ttl : 300);
        if ([hls hasPrefix:@"https://"]) stream.url = [NSURL URLWithString:hls];
        BOOL preferHLS = !audioOnly && tier != TLStandard && stream.url;
        if (preferHLS) {
            TLStream *selected = [[self selectVariant:[self variantsFor:stream]] retain];
            if (selected) {
                [stream release];
                [page drain];
                return [selected autorelease];
            }
        }
        NSUInteger index = 0;
        for (NSURL *url in urls) {
            if ([self cancelled]) break;
            TLStream *mp4 = [[[TLStream alloc] init] autorelease];
            mp4.agent = agent;
            mp4.client = client;
            mp4.duration = stream.duration;
            mp4.expires = stream.expires;
            mp4.inspect = stream.inspect;
            mp4.strictProfile = stream.strictProfile;
            mp4.baselineOnly = baselineOnly;
            mp4.codecs = [codecs objectForKey:url];
            mp4.requestedHeight = quality;
            mp4.tier = tier;
            mp4.height = 360;
            mp4.format = @"MP4 360p (itag 18)";
            mp4.rendition = [NSString stringWithFormat:@"MP4 itag 18, track %lu", (unsigned long)index++];
            if ([self skipStream:mp4]) continue;
            mp4.url = url;
            int result = TLProbeDirect(mp4, self, NO);
            TLImportantLog(@"itag18 client=%@ result=%s", client, result > 0 ? "MP4" : TLPairResult(result));
            if (result > 0) {
                [mp4 retain];
                [stream release];
                [page drain];
                return [mp4 autorelease];
            }
            if (result < 0) [self recordFailure:result stream:mp4];
        }
        TLStream *selected = nil;
        if (audioOnly) {
            for (TLStream *track in (action == TLAudio ? TLDirectAudio(json) : nil)) {
                track.client = client;
                if ([stream.duration isEqualToString:@"Live"]) continue;
                track.agent = agent;
                track.seconds = stream.seconds;
                track.duration = stream.duration;
                track.expires = stream.expires;
                [tracks addObject:track];
                if (track.bandwidth >= 120000 && [self playableAudio:track]) {
                    selected = track;
                    break;
                }
            }
            if (stream.url) [audioSources addObject:stream];
        } else if (stream.url && !preferHLS) {
            NSArray *variants = [self variantsFor:stream];
            selected = [self selectVariant:preferBaseline ? TLPreferBaseline(variants) : variants];
        }
        [selected retain];
        [stream release];
        [page drain];
        if (selected) return [selected autorelease];
    }
    if (!audioOnly) return nil;
    for (TLStream *track in tracks)
        if (track.bandwidth >= 96000 && track.bandwidth < 120000 && [self playableAudio:track]) return track;
    TLStream *fallback = [candidates lastObject];
    if (fallback.expires > [NSDate timeIntervalSinceReferenceDate]+10 && [fallback.codecs length] &&
        [fallback.codecs rangeOfString:@"mp4a.40.2"].location != NSNotFound)
        return fallback;
    for (TLStream *source in audioSources) {
        if ([self cancelled]) return nil;
        NSMutableSet *tested = [NSMutableSet set];
        NSArray *variants = [self variantsFor:source];
        for (int tier = 0; tier < 2; tier++) {
            for (TLStream *variant in variants) {
                BOOL lc = [variant.codecs length] && [variant.codecs rangeOfString:@"mp4a.40.2"].location != NSNotFound;
                if (lc != (tier == 0)) continue;
                NSURL *url = variant.audio ?: variant.url;
                if ([tested containsObject:url]) continue;
                [tested addObject:url];
                if (TLLoadAudioList(variant, self) > 0) return variant;
            }
        }
    }
    for (TLStream *track in tracks)
        if (track.bandwidth < 96000 && [self playableAudio:track]) return track;
    return fallback.expires > [NSDate timeIntervalSinceReferenceDate]+10 ? fallback : nil;
}

- (BOOL)playableAudio:(TLStream *)track {
    if ([self cancelled]) return NO;
    int status = TLProbeDirect(track, self, NO);
    TLLog(@"audio probe client=%@ format=%@ result=%s", track.client, track.format,
          status > 0 ? "AAC" : TLPairResult(status));
    return status > 0;
}
@end
