#import "YouTube.h"
#import "Diagnostics.h"
#import "ConnectionPool.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static TLJSON *parse(NSString *text) {
    return [TLJSON parse:[text dataUsingEncoding:NSUTF8StringEncoding]];
}

@interface TestConnection : NSObject <TLConnection> {
    NSURL *url;
    BOOL complete, open;
}
- (id)initWithURL:(NSURL *)target complete:(BOOL)finished open:(BOOL)connected;
@end

@implementation TestConnection
- (id)initWithURL:(NSURL *)target complete:(BOOL)finished open:(BOOL)connected {
    if ((self = [super init])) {
        url = [target retain];
        complete = finished;
        open = connected;
    }
    return self;
}
- (NSURL *)url { return url; }
- (BOOL)canReuse { return complete; }
- (BOOL)stillOpen { return open; }
- (void)dealloc {
    [url release];
    [super dealloc];
}
@end

static void checkConnections(void) {
    TLConnectionPool *pool = [[[TLConnectionPool alloc] init] autorelease];
    NSURL *first = [NSURL URLWithString:@"https://a.googlevideo.com/1.ts"];
    NSURL *next = [NSURL URLWithString:@"https://a.googlevideo.com/2.ts"];
    NSURL *other = [NSURL URLWithString:@"https://b.googlevideo.com/2.ts"];
    TestConnection *socket = [[[TestConnection alloc] initWithURL:first complete:YES open:YES] autorelease];
    [pool put:socket];
    assert(![pool take:other]);
    id reused = [pool take:next];
    assert(reused == socket && ![pool take:next]);
    [reused release];
    [pool put:[[[TestConnection alloc] initWithURL:first complete:NO open:YES] autorelease]];
    assert(![pool take:next]);
    [pool put:[[[TestConnection alloc] initWithURL:first complete:YES open:NO] autorelease]];
    assert(![pool take:next]);
    [pool put:socket];
    [pool clear];
    assert(![pool take:next]);
    [pool close];
    [pool put:socket];
    assert(![pool take:next]);
}

static void checkPlayback(void) {
    TLPlayerAccess access = TLUpdatePlayerAccess(TLAccessUnknown, @"LOGIN_REQUIRED", NO);
    assert(access == TLAccessNeedsVerification);
    assert(TLUpdatePlayerAccess(access, @"ERROR", NO) == TLAccessNeedsVerification);
    assert(TLUpdatePlayerAccess(access, @"OK", NO) == TLAccessAllowed);
    assert(TLUpdatePlayerAccess(TLAccessAllowed, @"LOGIN_REQUIRED", NO) == TLAccessAllowed);
    assert(TLUpdatePlayerAccess(access, nil, YES) == TLAccessAllowed);
    assert(TLUpdatePlayerAccess(TLAccessUnknown, @"ERROR", NO) == TLAccessUnknown);
    assert(TLFinishOutcome(0, NO, YES, YES, YES) == TLCompleted);
    assert(TLFinishOutcome(-1, NO, YES, YES, YES) == TLCompleted);
    assert(TLFinishOutcome(2, NO, YES, YES, YES) == TLDismissed);
    assert(TLFinishOutcome(1, NO, YES, YES, NO) == TLPlaybackError);
    assert(TLFinishOutcome(-1, YES, YES, YES, NO) == TLPlaybackError);
    assert(TLFinishOutcome(-1, NO, NO, NO, YES) == TLPlaybackError);
    assert(TLFinishOutcome(-1, NO, NO, YES, NO) == TLPreloadExit);
    assert(TLFinishOutcome(-1, NO, NO, NO, NO) == TLPreloadExit);
    assert(TLFinishOutcome(-1, NO, YES, NO, NO) == TLPlaybackError);
    assert(TLFinishOutcome(-1, NO, NO, YES, YES) == TLPlaybackError);
    assert(TLFinishOutcome(2, NO, NO, YES, NO) == TLDismissed);
    assert(TLRecoverPausedFinish(YES, NO, TLNetworkError));
    assert(TLRecoverPausedFinish(YES, YES, TLCompleted));
    assert(TLRecoverPausedFinish(YES, NO, TLPlaybackError));
    assert(!TLRecoverPausedFinish(YES, NO, TLCompleted));
    assert(!TLRecoverPausedFinish(YES, YES, TLDismissed));
    assert(!TLRecoverPausedFinish(NO, NO, TLNetworkError));
    NSData *header = [NSData dataWithBytes:"\0\0\0\x18" "ftypisom" length:12];
    assert(!TLMP4ProbeFailure(206, @"bytes 0-11/40000", header));
    assert(TLMP4ProbeFailure(206, @"bytes 0-1023/40000", header));
    assert(!TLMP4ProbeFailure(200, nil, header));
    assert(TLMP4ProbeFailure(206, @"bytes 1-1023/40000", header));
    assert(TLMP4ProbeFailure(403, nil, header));
    assert(TLMP4ProbeFailure(200, nil, [NSMutableData dataWithLength:4]));
    assert(TLMP4ProbeFailure(200, nil, [NSMutableData dataWithLength:1024]));
    NSString *reason = nil;
    TLJSON *json = parse(@"{\"streamingData\":{\"formats\":[{\"itag\":18,\"mimeType\":\"video/mp4; codecs=avc1.42001e,mp4a.40.2\",\"signatureCipher\":\"opaque\"}]}}");
    assert(![TLProgressiveCandidates(json, &reason) count] && [reason isEqualToString:@"cipher only"]);
    json = parse(@"{\"streamingData\":{\"formats\":[{\"itag\":18,\"mimeType\":\"video/mp4; codecs=avc1.64001e,mp4a.40.2\",\"url\":\"https://example.org/a\"}]}}");
    assert(![TLProgressiveCandidates(json, &reason) count] && [reason isEqualToString:@"incompatible codecs"]);
    json = parse(@"{\"streamingData\":{\"formats\":[{\"itag\":18,\"mimeType\":\"video/mp4; codecs=avc1.42001e,mp4a.40.2\",\"isEncrypted\":true,\"url\":\"https://example.org/a\"}]}}");
    assert(![TLProgressiveCandidates(json, &reason) count] && [reason isEqualToString:@"protected"]);
    NSArray *comments = TLReadComments(parse(@"["
        "{\"commentEntityPayload\":{\"author\":{\"displayName\":\"Alice\"},\"properties\":{\"content\":{\"content\":\"One\"}}}},"
        "{\"commentRenderer\":{\"authorText\":{\"simpleText\":\"Bob\"},\"contentText\":{\"runs\":[{\"text\":\"Two\"}]}}}]"));
    assert([comments count] == 2);
    assert([[[comments objectAtIndex:0] objectForKey:@"author"] isEqualToString:@"Alice"]);
    assert([[[comments objectAtIndex:1] objectForKey:@"author"] isEqualToString:@"Bob"]);
    assert([[[comments objectAtIndex:1] objectForKey:@"text"] isEqualToString:@"Two"]);
}

typedef struct {
    const unsigned char *bytes;
    NSUInteger length, position;
    BOOL interrupted;
} FixtureInput;

static int readFixture(void *context, void *bytes, int length) {
    FixtureInput *input = context;
    if (input->position == input->length) return input->interrupted ? -1 : 0;
    NSUInteger count = MIN((NSUInteger)length, input->length-input->position);
    memcpy(bytes, input->bytes+input->position, count);
    input->position += count;
    return (int)count;
}

static TLPlaylist *parsePlaylist(NSString *text, NSURL *base) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    FixtureInput input = {[data bytes], [data length], 0, NO};
    int failure;
    return [TLPlaylist read:readFixture input:&input base:base failure:&failure];
}

static void checkLongPlaylist(NSURL *base) {
    NSMutableData *data = [NSMutableData data];
    [data appendBytes:"#EXTM3U\n" length:8];
    for (int i = 0; i < 7200; i++) {
        char line[1200];
        int length = snprintf(line, sizeof(line), "#EXTINF:5,\n%d.ts?padding=%01150d\n", i, i);
        [data appendBytes:line length:length];
    }
    [data appendBytes:"#EXT-X-ENDLIST\n" length:15];
    assert([data length] > 8*1024*1024);
    FixtureInput input = {[data bytes], [data length], 0, NO};
    int failure;
    TLPlaylist *list = [TLPlaylist read:readFixture input:&input base:base failure:&failure];
    assert(list.ended && list.count == 7200 && [list renderWithAudio:nil prefix:@"v" legacy:YES]);
    assert([list.body length] < 256*1024);
    assert([[[list URLForSequence:7199] path] hasSuffix:@"7199.ts"]);
    assert(![list URLForSequence:7200]);
    NSData *reply = TLPlaylistResponse(list.body, @"bytes=-15", NO);
    NSString *text = [[[NSString alloc] initWithData:reply encoding:NSUTF8StringEncoding] autorelease];
    assert([text hasSuffix:@"#EXT-X-ENDLIST\n"]);
    input.position = 0;
    input.length = 0;
    input.interrupted = YES;
    assert(![TLPlaylist read:readFixture input:&input base:base failure:&failure] && failure == TLTruncated);
    input.position = 0;
    input.length = 4198;
    input.interrupted = YES;
    assert(![TLPlaylist read:readFixture input:&input base:base failure:&failure] && failure == TLTruncated);
    input.position = 0;
    input.interrupted = NO;
    input.bytes = (const unsigned char *)"#EXTM3U\n#EXTINF:5,\n";
    input.length = strlen((const char *)input.bytes);
    assert(![TLPlaylist read:readFixture input:&input base:base failure:&failure] && failure == TLTruncated);
}

static void checkSearch(void) {
    NSArray *recent = [NSArray array];
    for (int i = 0; i < 20; i++) recent = TLRecentSearches(recent, [NSString stringWithFormat:@"Term %d", i]);
    assert([recent count] == 15 && [[recent lastObject] isEqualToString:@"Term 5"]);
    recent = TLRecentSearches(recent, @" term 6 ");
    assert([recent count] == 15 && [[recent objectAtIndex:0] isEqualToString:@"term 6"]);
    assert(![recent containsObject:@"Term 6"] && TLRecentSearches(recent, @" \n") == recent);
    assert([TLDuration(@"222") isEqualToString:@"3:42"]);
    assert([TLDuration(@"36005") isEqualToString:@"10:00:05"]);
    assert(!TLDuration(@"0") && !TLDuration(@"bad"));
    NSDictionary *video = [NSDictionary dictionaryWithObjectsAndKeys:@"3:42", @"duration", @"Channel", @"author", nil];
    assert([TLVideoSubtitle(video) isEqualToString:@"3:42 \u00b7 Channel"]);
}

static void checkLog(void) {
    NSException *missing = [NSException exceptionWithName:NSInvalidArgumentException
        reason:@"-[TLPlayer setValue:]: unrecognized selector sent to instance 0x1234" userInfo:nil];
    assert([TLExceptionSummary(missing) isEqualToString:@"NSInvalidArgumentException -[TLPlayer setValue:]"]);
    NSException *other = [NSException exceptionWithName:NSRangeException reason:@"private text" userInfo:nil];
    assert([TLExceptionSummary(other) isEqualToString:NSRangeException]);
    NSString *name = [[NSProcessInfo processInfo] globallyUniqueString];
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    NSString *path = [directory stringByAppendingPathComponent:@"TubieLite.log"];
    assert(![[NSFileManager defaultManager] fileExistsAtPath:directory]);
    NSString *backup = [path stringByAppendingString:@".1"];
    TLWriteLogEntry(path, @"request elapsed=32ms");
    BOOL isDirectory = NO;
    assert([[NSFileManager defaultManager] fileExistsAtPath:directory isDirectory:&isDirectory] && isDirectory);
    TLWriteLogEntry(path, @"https://example.org/media?sig=private");
    TLWriteLogEntry(path, @"visitorData=private");
    TLWriteLogEntry(path, @"proxy token=private");
    TLWriteLogEntry(path, @"TubeRepair https://example.org/media/private");
    TLWriteLogEntry(path, @"proxy sent HTTP/1.1 206 Partial Content | Content-Length: 120");
    TLWriteLogEntry(path, @"proxy sent Set-Cookie: private");
    TLWriteLogEntry(path, @"player error=private\nother");
    TLWriteLogEntry(path, @"H264 profile_idc=77 weighted_bipred_idc=1");
    NSString *log = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    assert([log rangeOfString:@"request elapsed=32ms"].location != NSNotFound);
    assert([log rangeOfString:@"private"].location == NSNotFound);
    assert([[log componentsSeparatedByString:@"[redacted]"] count] == 7);
    assert([log rangeOfString:@"Content-Length: 120"].location != NSNotFound);
    assert([log rangeOfString:@"weighted_bipred_idc=1"].location != NSNotFound);
    assert([[NSMutableData dataWithLength:256*1024] writeToFile:path atomically:YES]);
    TLWriteLogEntry(path, @"rotated");
    assert([[NSData dataWithContentsOfFile:backup] length] == 256*1024);
    log = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    assert([log hasSuffix:@"rotated\n"]);
    long long before = -1;
    NSString *page = TLReadLogPage(path, &before);
    assert([page hasSuffix:@"rotated\n"] && !before);
    NSMutableString *history = [NSMutableString string];
    for (int i = 0; i < 22770; i++) [history appendFormat:@"entry %d\n", i];
    assert([history writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    TLWriteLogEntry(path, @"last");
    before = -1;
    page = TLReadLogPage(path, &before);
    assert([page hasSuffix:@"last\n"] && !before);
    before = -1;
    page = TLReadLogPage(backup, &before);
    assert([page hasPrefix:@"entry 22769\n"] && before > 0 && [page length] <= 32768);
    assert([page rangeOfString:@"entry 22769\n"].location < [page rangeOfString:@"entry 22768\n"].location);
    NSString *older = TLReadLogPage(backup, &before);
    assert([older length] && [older length] <= 32768);
    while (before > 0) {
        long long offset = before;
        older = TLReadLogPage(backup, &before);
        assert(before < offset);
    }
    assert([older hasSuffix:@"entry 0\n"]);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults removeObjectForKey:@"LogLevel"];
    assert(TLLogEnabled(YES) && !TLLogEnabled(NO));
    [defaults setInteger:TLLogFull forKey:@"LogLevel"];
    assert(TLLogEnabled(YES) && TLLogEnabled(NO));
    [defaults setInteger:TLLogOff forKey:@"LogLevel"];
    assert(!TLLogEnabled(YES) && !TLLogEnabled(NO));
    assert(TLClearLogs(path) && TLClearLogs(path));
    assert(![[NSFileManager defaultManager] fileExistsAtPath:path]);
    assert(![[NSFileManager defaultManager] fileExistsAtPath:backup]);
    assert([[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]);
    [defaults removeObjectForKey:@"LogLevel"];
}

static NSDictionary *feedVideo(NSString *key, BOOL shortVideo) {
    return [NSDictionary dictionaryWithObjectsAndKeys:key, @"id", [NSNumber numberWithBool:shortVideo], @"short", nil];
}

static void checkHomeMix(void) {
    NSDictionary *a = feedVideo(@"aaaaaaaaaaa", NO), *b = feedVideo(@"bbbbbbbbbbb", NO);
    NSDictionary *c = feedVideo(@"ccccccccccc", NO), *d = feedVideo(@"ddddddddddd", NO);
    NSDictionary *shortVideo = feedVideo(@"eeeeeeeeeee", YES);
    NSArray *history = [NSArray arrayWithObject:a];
    NSArray *related = [NSArray arrayWithObjects:a, shortVideo, d, d, nil];
    NSArray *suggestions = TLRecommendations(history, [NSDictionary dictionaryWithObject:related forKey:@"aaaaaaaaaaa"]);
    assert([suggestions count] == 1 && [suggestions lastObject] == d);
    assert(![TLRecommendations(nil, nil) count]);
    NSArray *topics = TLTopicIDs();
    assert([topics count] == 5 && [TLTopicNames() count] == 5);
    NSString *music = [topics objectAtIndex:1], *news = [topics objectAtIndex:2];
    TLHomeMix *mix = [[[TLHomeMix alloc] initWithLimit:3 suggestions:suggestions] autorelease];
    TLVideoPage *first = [[[TLVideoPage alloc] initWithVideos:[NSArray arrayWithObjects:a, c, nil]
                                                      offset:0 continuation:@"music-next"] autorelease];
    TLVideoPage *second = [[[TLVideoPage alloc] initWithVideos:[NSArray arrayWithObjects:a, shortVideo, b, nil]
                                                       offset:0 continuation:@"news-next"] autorelease];
    [mix addPage:first topic:music];
    [mix addPage:second topic:news];
    [mix addPage:nil topic:[topics objectAtIndex:3]];
    [mix addPage:nil topic:[topics objectAtIndex:4]];
    TLHomeMix *preview = [[mix copy] autorelease];
    TLVideoPage *page = [mix nextPage];
    NSArray *expected = [NSArray arrayWithObjects:a, b, d, nil];
    assert([[page items] isEqualToArray:expected] && [[[preview nextPage] items] isEqualToArray:expected]);
    assert([page hasNext] && ![mix tokenForTopic:music]);
    assert([[mix tokenForTopic:news] isEqualToString:@"news-next"]);
    TLHomeMix *next = [[page.homeMix copy] autorelease];
    [next addPage:second topic:news];
    TLVideoPage *overflow = [next nextPage];
    assert([[overflow items] count] == 1 && [[overflow items] lastObject] == c);
    assert([[overflow.homeMix tokenForTopic:music] isEqualToString:@"music-next"]);
    assert(![overflow.homeMix tokenForTopic:news]);
    [next addPage:nil topic:music];
    assert(![[next nextPage] hasNext]);
}

static void checkTopicPages(void) {
    NSArray *topics = TLTopicIDs();
    assert(!TLTopicQuery([topics objectAtIndex:0]) && !TLTopicQuery(@"channel"));
    for (NSUInteger i = 1; i < [topics count]; i++) assert([TLTopicQuery([topics objectAtIndex:i]) length]);

    TLJSON *feed = parse(@"[{\"videoRenderer\":{\"title\":\"Broadcast\",\"videoId\":\"abcdefghij1\",\"isLive\":true}},"
                         "{\"videoRenderer\":{\"title\":\"Replay\",\"videoId\":\"abcdefghij2\",\"isLive\":false}},"
                         "{\"reelItemRenderer\":{\"headline\":\"Short\",\"videoId\":\"abcdefghij3\",\"isLive\":true}},"
                         "{\"continuationItemRenderer\":{\"continuationCommand\":{\"token\":\"more\"}}}]");
    TLVideoPage *page = TLReadVideoPage(feed, 1, TLLiveOnly, nil);
    assert([[page items] count] == 1 && [page.continuation isEqualToString:@"more"]);
    [page markTopicPage:TLFeed];
    assert([page hasNext] && ![page continueWithTopicSearch]);
    TLVideoPage *repeated = [page avoidingRepeatedTokens:[NSSet setWithObject:@"more"]];
    assert(![repeated hasNext] && [[repeated items] isEqualToArray:[page items]]);
    [repeated markTopicPage:TLFeed];
    assert([repeated hasNext] && [repeated continueWithTopicSearch]);

    NSSet *excluded = [NSSet setWithObject:@"abcdefghij1"];
    TLVideoPage *search = TLReadVideoPage(feed, 1, TLHomeVideos, excluded);
    [search markTopicPage:TLTopicSearch];
    assert([[search items] count] == 1 && [search hasNext] && [search continueWithTopicSearch]);
    assert(![[search avoidingRepeatedTokens:[NSSet setWithObject:@"more"]] hasNext]);
    assert(![[TLReadVideoPage(feed, 1, TLLiveOnly, excluded) items] count]);

    NSMutableArray *overflow = [NSMutableArray array];
    for (int i = 0; i < 81; i++) [overflow addObject:feedVideo([NSString stringWithFormat:@"%011d", i], NO)];
    TLVideoPage *browse = [[[TLVideoPage alloc] initWithVideos:overflow offset:0 continuation:nil] autorelease];
    [browse withPageSize:80];
    [browse markTopicPage:TLFeed];
    TLVideoPage *last = [browse nextLocalPage];
    assert([[last items] count] == 1 && [last continueWithTopicSearch] && [last hasNext]);
}

static void checkPages(void) {
    for (NSUInteger count = 79; count <= 81; count++) {
        NSMutableArray *videos = [NSMutableArray array];
        for (NSUInteger i = 0; i < count; i++) [videos addObject:[NSNumber numberWithUnsignedInteger:i]];
        TLVideoPage *first = [[[TLVideoPage alloc] initWithVideos:videos offset:0 continuation:nil] autorelease];
        [first withPageSize:80];
        assert([[first items] count] == MIN(count, 80) && [first hasNext] == (count > 80));
        TLVideoPage *next = [first nextLocalPage];
        assert([[next items] count] == (count > 80 ? 1 : 0) && ![next hasNext]);
        if (next) assert([[[next items] lastObject] intValue] == 80);
    }
    assert(TLGridRows(80, 3) == 27 && TLGridRows(80, 4) == 20);
    for (int total = 39; total <= 41; total++) {
        NSMutableString *feed = [NSMutableString stringWithString:@"{\"contents\":["];
        for (int i = 0; i < total; i++) {
            if (i) [feed appendString:@","];
            [feed appendFormat:@"{\"videoRenderer\":{\"videoId\":\"%011d\",\"title\":\"Item %d\"}}", i, i];
        }
        if (total == 41) [feed appendString:@",{\"continuationItemRenderer\":{\"continuationEndpoint\":"
                             "{\"continuationCommand\":{\"token\":\"page-two\"}}}}"];
        [feed appendString:@"]}"];
        TLJSON *json = parse(feed);
        TLVideoPage *first = TLReadVideoPage(json, [json field:@"contents" in:1], TLAllVideos, nil);
        assert([[first items] count] == MIN(total, 40));
        assert([first hasNext] == (total == 41));
        TLVideoPage *second = [first nextLocalPage];
        if (total == 41) {
            assert([[second items] count] == 1 && [second hasNext]);
            assert([[[[second items] objectAtIndex:0] objectForKey:@"title"] isEqualToString:@"Item 40"]);
            assert([second.continuation isEqualToString:@"page-two"] && ![second nextLocalPage]);
            assert(![[second pageWithoutContinuation] hasNext]);
            assert([[first items] count] == 40);
        } else assert(!second);
    }
    TLJSON *json = parse(@"{\"onResponseReceivedActions\":[{\"appendContinuationItemsAction\":{\"continuationItems\":["
                         "{\"videoRenderer\":{\"videoId\":\"abcdefghijk\",\"title\":\"Duplicate\"}},"
                         "{\"reelItemRenderer\":{\"videoId\":\"abcdefghij1\",\"headline\":\"Short\"}},"
                         "{\"continuationItemRenderer\":{\"continuationCommand\":{\"token\":\"page-three\"}}}]}}]}");
    NSSet *seen = [NSSet setWithObject:@"abcdefghijk"];
    TLVideoPage *home = TLReadVideoPage(json, TLContinuationRoot(json), TLHomeVideos, seen);
    assert(![[home items] count] && [home.continuation isEqualToString:@"page-three"]);
    TLVideoPage *shorts = TLReadVideoPage(json, TLContinuationRoot(json), TLShortsOnly, seen);
    assert([[shorts items] count] == 1 && [shorts hasNext]);
    json = parse(@"{\"onResponseReceivedEndpoints\":[{\"reloadContinuationItemsCommand\":{\"continuationItems\":["
                 "{\"compactVideoRenderer\":{\"videoId\":\"abcdefghij2\",\"title\":\"Related\"}}]}}]}");
    TLVideoPage *related = TLReadVideoPage(json, TLContinuationRoot(json), TLAllVideos, nil);
    assert([[related items] count] == 1 && ![related hasNext]);
    json = parse(@"{\"continuationContents\":{\"gridContinuation\":{\"continuations\":["
                 "{\"nextContinuationData\":{\"continuation\":\"next-grid\"}}]}}}");
    TLVideoPage *grid = TLReadVideoPage(json, TLContinuationRoot(json), TLAllVideos, nil);
    assert([grid.continuation isEqualToString:@"next-grid"]);
    assert(!TLContinuationRoot(parse(@"{\"error\":{}}")));
}

static void checkAdvanced(void) {
    NSArray *uploads = TLClientOrder(nil, NO), *live = TLClientOrder(nil, YES);
    assert([uploads count] == 6 && [live count] == 5);
    assert([[uploads lastObject] isEqualToString:@"TubeRepair"]);
    assert(TLDefaultPreferRepair(YES, @"3.0") && TLDefaultPreferRepair(YES, @"3.1.3"));
    assert(TLDefaultPreferRepair(YES, @"4.2.1") && !TLDefaultPreferRepair(YES, @"4.2.2"));
    assert(!TLDefaultPreferRepair(YES, @"4.3") && !TLDefaultPreferRepair(YES, @"10.3.4"));
    assert(!TLDefaultPreferRepair(NO, @"3.2.2") && !TLDefaultPreferRepair(NO, @"4.2.1"));
    NSArray *orderedClients = [NSArray arrayWithObjects:@"IOS", @"TubeRepair", @"ANDROID", nil];
    assert([[TLPlaybackOrder(orderedClients, NO, YES, NO) objectAtIndex:1] isEqualToString:@"TubeRepair"]);
    assert([[TLPlaybackOrder(orderedClients, NO, YES, YES) objectAtIndex:0] isEqualToString:@"TubeRepair"]);
    assert([[TLPlaybackOrder(orderedClients, NO, YES, YES) objectAtIndex:1] isEqualToString:@"IOS"]);
    assert(![TLPlaybackOrder(orderedClients, NO, NO, YES) containsObject:@"TubeRepair"]);
    assert(![TLPlaybackOrder(orderedClients, YES, YES, YES) containsObject:@"TubeRepair"]);
    assert([[TLClientOrder([NSArray arrayWithObject:@"IOS"], NO) lastObject] isEqualToString:@"TubeRepair"]);
    TLVideoRoute route = {0};
    assert(!TLCanUseRepair(route) && TLVideoType(nil) == TLVideoUnknown);
    route.kind = TLUpdateVideoType(route.kind, parse(@"{}"));
    assert(!TLCanUseRepair(route));
    route.kind = TLUpdateVideoType(route.kind, parse(@"{\"videoDetails\":{\"lengthSeconds\":\"215\",\"isLiveContent\":false}}"));
    assert(TLCanUseRepair(route));
    route.repairTried = YES;
    assert(!TLCanUseRepair(route));
    assert(!TLRetryOnDevice(route, TLPlaybackError, NO));
    route.repairFirst = YES;
    assert(TLRetryOnDevice(route, TLPlaybackError, NO));
    assert(TLRetryOnDevice(route, TLNetworkError, NO));
    assert(!TLRetryOnDevice(route, TLPlaybackError, YES));
    assert(!TLRetryOnDevice(route, TLPreloadExit, NO));
    assert(!TLRetryOnDevice(route, TLDismissed, NO));
    route.repairTried = NO;
    route.kind = TLUpdateVideoType(route.kind, parse(@"{\"videoDetails\":{\"isLiveContent\":true,\"lengthSeconds\":\"215\"}}"));
    assert(route.kind == TLVideoLive && !TLCanUseRepair(route));
    assert(TLUpdateVideoType(route.kind, parse(@"{\"videoDetails\":{\"isLiveContent\":false}}")) == TLVideoLive);
    assert([[uploads objectAtIndex:0] isEqualToString:@"VISIONOS"]);
    assert([[live objectAtIndex:0] isEqualToString:@"ANDROID"]);
    NSArray *saved = [NSArray arrayWithObjects:@"IOS", @"IOS", @"unknown", @"VISIONOS", nil];
    NSArray *custom = TLClientOrder(saved, YES);
    assert([custom count] == 5 && [[custom objectAtIndex:0] isEqualToString:@"IOS"]);
    assert([[custom objectAtIndex:1] isEqualToString:@"VISIONOS"]);
    assert(TLIsLiveRecording(nil, YES) && !TLIsLiveRecording(nil, NO));
    assert(TLIsLiveRecording(parse(@"{\"videoDetails\":{\"isLive\":true}}"), NO));
    assert(TLIsLiveRecording(parse(@"{\"videoDetails\":{\"isLive\":false,\"isLiveContent\":true}}"), NO));
    assert(TLIsLiveRecording(parse(@"{\"microformat\":{\"playerMicroformatRenderer\":{\"liveBroadcastDetails\":{}}}}"), NO));
    assert(!TLIsLiveRecording(parse(@"{\"videoDetails\":{\"isLiveContent\":false}}"), YES));

    NSString *video = @"abcdefghijk";
    NSString *pattern = @"https://example.org/{id}?quality={height}";
    assert([[TLTubeRepairURL(pattern, video, 240) absoluteString] isEqualToString:
            @"https://example.org/abcdefghijk?quality=240"]);
    assert([[TLTubeRepairURL(pattern, video, 0) query] isEqualToString:@"quality=auto"]);
    assert([[TLTubeRepairURL(@"https://example.org/", video, 0) path] isEqualToString:@"/getvideo/abcdefghijk"]);
    NSURL *plain = TLTubeRepairURL(@"http://example.org/%id%", video, 0);
    NSURL *secure = TLTubeRepairURL(@"https://example.org", video, 0);
    assert([[plain scheme] isEqualToString:@"http"]);
    assert(TLRepairRedirect(plain, secure) && TLRepairRedirect(plain, plain));
    assert(!TLRepairRedirect(secure, plain));
    assert(!TLRepairRedirect(plain, [NSURL URLWithString:@"http://other.org/getvideo/abcdefghijk"]));
    for (NSString *invalid in [NSArray arrayWithObjects:@"", @"http://example.org:443/{id}", @"https://example.org?x=1",
            @"https://u:p@example.org/{id}", @"https://example.org/{id}/{unknown}", @"https://example.org/{id}#frag", nil])
        assert(!TLTubeRepairURL(invalid, video, 0));
    assert(!TLTubeRepairURL(pattern, @"bad ID", 0));
    assert(TLRepairFormat([@"#EXTM3U\n#EXTINF:4.0," dataUsingEncoding:NSUTF8StringEncoding]) == TLMediaHLS);
    assert(TLRepairFormat([@"#EXTM3U\n#EXT-X-STREAM-INF:" dataUsingEncoding:NSUTF8StringEncoding]) == TLMasterHLS);
    assert(TLRepairFormat([NSData dataWithBytes:"\0\0\0\x18""ftypisom" length:12]) == TLDirectMP4);
    assert(!TLRepairFormat([@"<!DOCTYPE html>" dataUsingEncoding:NSUTF8StringEncoding]));

    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
    [settings removeObjectForKey:@"Resolution"];
    assert(!TLResolution());
    [settings setInteger:720 forKey:@"Resolution"];
    assert(!TLResolution());
    [settings setInteger:144 forKey:@"Resolution"];
    assert(TLResolution() == 144);
    [settings removeObjectForKey:@"Resolution"];
    TLStream *stream = [[[TLStream alloc] init] autorelease];
    stream.client = @"VISIONOS";
    stream.rendition = @"360p";
    stream.requestedHeight = 240;
    TLVideoInfo info = {.profile=77, .level=31, .width=640, .height=360};
    assert(TLApplyVideoInfo(stream, &info, 1) == TLQualityUnavailable);
    info.width = 426;
    info.height = 240;
    assert(TLApplyVideoInfo(stream, &info, 1) == 1 && stream.height == 240);
    assert(TLChooseAudio(TLPreloadExit, YES, YES, YES) == TLOfferAudio);
    assert(TLChooseAudio(TLPlaybackError, YES, YES, NO) == TLOfferAudio);
    assert(TLChooseAudio(TLPlaybackError, YES, YES, YES) == TLStartAudio);
    assert(TLChooseAudio(TLPlaybackError, NO, YES, YES) == TLNoAudioFallback);
    assert(TLChooseAudio(TLPlaybackError, YES, NO, YES) == TLNoAudioFallback);
    assert(TLChooseAudio(TLNetworkError, YES, YES, YES) == TLNoAudioFallback);
    assert(TLChooseAudio(TLCompleted, YES, YES, YES) == TLNoAudioFallback);
    assert(TLChooseAudio(TLDismissed, YES, YES, YES) == TLNoAudioFallback);
    stream.strictProfile = YES;
    info.weightedBipred = 1;
    assert(TLApplyVideoInfo(stream, &info, TLBadProfile) == 1 && stream.suspect);
    info.profile = 100;
    assert(TLApplyVideoInfo(stream, &info, TLBadProfile) == TLBadProfile);
    TLStream *filtered = [[[TLStream alloc] init] autorelease];
    filtered.client = @"TubeRepair";
    filtered.strictProfile = filtered.baselineOnly = YES;
    filtered.codecs = @"avc1.42e01e,mp4a.40.2";
    assert(TLApplyVideoInfo(filtered, &info, TLBadProfile) == TLFilteredProfile);
    info.profile = 77;
    assert(TLApplyVideoInfo(filtered, &info, TLBadProfile) == TLFilteredProfile);
    assert([TLProfileName(filtered.profile) isEqualToString:@"Main"]);
    info.profile = 66;
    filtered.codecs = @"avc1.4d401e,mp4a.40.2";
    assert(TLApplyVideoInfo(filtered, &info, 1) == 1);
    TLVideoInfo missing = {0};
    filtered.variant = @"#EXT-X-STREAM-INF";
    filtered.codecs = nil;
    assert(TLApplyVideoInfo(filtered, &missing, TLNoParameters) == TLUnverifiedProfile);
    filtered.codecs = @"avc1.4D401E,mp4a.40.2";
    assert(TLApplyVideoInfo(filtered, &missing, TLNoParameters) == TLFilteredProfile);
    filtered.codecs = @"avc1.42E01E,mp4a.40.2";
    assert(TLApplyVideoInfo(filtered, &missing, TLNoParameters) == 1);
    filtered.baselineOnly = NO;
    assert(TLApplyVideoInfo(filtered, &info, 1) == 1);
    assert([TLRepairTemplate(pattern) isEqualToString:@"https://example.org/%id%?quality=%height%"]);
    assert([[TLTubeRepairURL(@"https://example.org/%id%?q=%height%&x=%20", video, 360) absoluteString]
            isEqualToString:@"https://example.org/abcdefghijk?q=360&x=%20"]);
    assert([[TLPosterURL(video, NO) path] hasSuffix:@"mqdefault.jpg"]);
    assert([[TLPosterURL(video, YES) path] hasSuffix:@"sddefault.jpg"]);
    assert(TLVideoPageLimit(YES, 3) == 40 && TLVideoPageLimit(YES, 4) == 80);
    assert(TLVideoPageLimit(NO, 3) == 40 && TLVideoPageLimit(NO, 6) == 40);
    assert(TLGridRows(40, 3) == 14 && TLGridRows(40, 4) == 10);
    assert(TLGridRows(0, 3) == 0 && TLGridRows(1, 4) == 1 && TLGridRows(5, 4) == 2);
    [settings removeObjectForKey:@"SkipFailedStreams"];
    TLRejectStream(video, stream, TLBadProfile);
    [settings setBool:YES forKey:@"SkipFailedStreams"];
    assert(!TLStreamRejection(video, stream));
    TLRejectStream(video, stream, TLBadProfile);
    assert(TLStreamRejection(video, stream) == TLBadProfile);
    assert(!TLStreamRejection(@"abcdefghij0", stream));
    stream.client = @"ANDROID";
    assert(!TLStreamRejection(video, stream));
    stream.client = @"VISIONOS";
    stream.rendition = @"240p";
    assert(!TLStreamRejection(video, stream));
    [settings removeObjectForKey:@"SkipFailedStreams"];
    stream.rendition = @"360p";
    assert(!TLStreamRejection(video, stream));
}

static void checkAudioMode(void) {
    TLJSON *json = parse(@"{\"streamingData\":{\"adaptiveFormats\":["
        "{\"mimeType\":\"audio/mp4; codecs=\\\"mp4a.40.5\\\"\",\"bitrate\":48000,\"url\":\"https://example.org/low\"},"
        "{\"mimeType\":\"audio/mp4; codecs=\\\"mp4a.40.2\\\"\",\"bitrate\":128000,\"url\":\"https://example.org/lc\"},"
        "{\"mimeType\":\"audio/mp4; codecs=\\\"mp4a.40.2\\\"\",\"bitrate\":160000,\"url\":\"https://example.org/dub\","
        "\"audioTrack\":{\"displayName\":\"Dubbed\"}},"
        "{\"mimeType\":\"audio/webm; codecs=\\\"opus\\\"\",\"url\":\"https://example.org/webm\"}]}}");
    NSArray *tracks = TLDirectAudio(json);
    assert([tracks count] == 2);
    assert([[[[tracks objectAtIndex:0] url] path] isEqualToString:@"/lc"]);
    assert([[[[tracks lastObject] url] path] isEqualToString:@"/low"]);
    NSString *master = @"#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Original\",URI=\"sound.m3u8\"\n"
                        "#EXT-X-STREAM-INF:RESOLUTION=1920x1080,CODECS=\"vp09,mp4a.40.2\",AUDIO=\"a\"\nvideo.m3u8\n";
    NSURL *base = [NSURL URLWithString:@"https://example.org/master.m3u8"];
    assert(![TLVariants(master, base, YES) count]);
    TLStream *sound = [TLAudioVariants(master, base) lastObject];
    assert([[sound.audio path] isEqualToString:@"/sound.m3u8"]);
    TLPlaylist *audio = parsePlaylist(@"#EXTM3U\n#EXTINF:4,\na.aac\n#EXT-X-ENDLIST\n", base);
    assert([audio storeIndex]);
    TLPlaylist *video = parsePlaylist(@"#EXTM3U\n#EXTINF:4,\nv.ts\n#EXT-X-ENDLIST\n", base);
    assert([video renderWithAudio:audio prefix:@"" legacy:YES]);
    assert(TLPreloadAudio(4, 900, NO) && !TLPreloadAudio(4, 901, NO));
    assert(!TLPreloadAudio(3, 60, NO) && !TLPreloadAudio(4, 0, NO) && !TLPreloadAudio(4, 30, YES));
    assert(TLCacheFits(24*1024*1024-1, 1) && !TLCacheFits(24*1024*1024, 1));
    assert(!TLCacheFits(-1, 1) && !TLCacheFits(0, -1));
    assert(TLTryRepair(TLPlaybackError, YES, NO, YES));
    assert(!TLTryRepair(TLPlaybackError, YES, YES, YES));
    assert(!TLTryRepair(TLPlaybackError, YES, NO, NO));
    assert(!TLTryRepair(TLPreloadExit, YES, NO, YES));
    assert([TLCategory(parse(@"{\"microformat\":{\"playerMicroformatRenderer\":{\"category\":\"Music\"}}}"), 1)
            isEqualToString:@"Music"]);
    assert([TLCategory(parse(@"{\"categoryId\":10}"), 1) isEqualToString:@"Music"]);
    assert(!TLCategory(parse(@"{\"title\":\"Music\"}"), 1));
    NSMutableArray *history = [NSMutableArray array];
    for (int i = 0; i < 100; i++) [history addObject:[NSNumber numberWithInt:i]];
    TLVideoPage *first = [[[TLVideoPage alloc] initWithVideos:history offset:0 continuation:nil] autorelease];
    TLVideoPage *second = [first nextLocalPage], *third = [second nextLocalPage];
    assert([[first items] count] == 40 && [[second items] count] == 40 && [[third items] count] == 20);
    assert(![third hasNext] && ![third nextLocalPage]);
    assert([[[third items] lastObject] intValue] == 99);
}

static void checkHD(void) {
    assert(TLDeviceTier(@"iPhone2,1") == TLStandard && TLDeviceTier(@"iPod3,1") == TLStandard);
    assert(TLDeviceTier(@"iPhone3,3") == TLMainHD && TLDeviceTier(@"iPad1,1") == TLMainHD);
    assert(TLDeviceTier(@"iPod4,1") == TLMainHD && TLDeviceTier(@"iPod5,1") == TLHighHD);
    assert(TLDeviceTier(@"iPhone4,1") == TLHighHD && TLDeviceTier(@"iPad2,1") == TLHighHD);
    assert(TLDeviceTier(@"unknown") == TLStandard && TLDeviceTier(@"iPhone3,x") == TLStandard);
    NSURL *base = [NSURL URLWithString:@"https://example.org/master.m3u8"];
    NSString *master = @"#EXTM3U\n"
        "#EXT-X-STREAM-INF:RESOLUTION=640x360,CODECS=\"avc1.4d401f,mp4a.40.2\"\nsd.m3u8\n"
        "#EXT-X-STREAM-INF:RESOLUTION=1280x720,CODECS=\"avc1.640028,mp4a.40.2\",FRAME-RATE=30\nhigh.m3u8\n"
        "#EXT-X-STREAM-INF:RESOLUTION=854x480,CODECS=\"avc1.4d401f,mp4a.40.2\"\n480.m3u8\n"
        "#EXT-X-STREAM-INF:RESOLUTION=1280x720,CODECS=\"avc1.4d401f,mp4a.40.2\",FRAME-RATE=60\nfast.m3u8\n";
    assert([TLVariants(master, base, NO) count] == 1);
    NSString *highSD = @"#EXTM3U\n#EXT-X-STREAM-INF:RESOLUTION=640x360,CODECS=\"avc1.64001e,mp4a.40.2\"\nmain.m3u8\n";
    assert([TLVariants(highSD, base, YES) count] == 0);
    assert([TLVariantsForProbe(highSD, base, YES, TLStandard, YES) count] == 1);
    NSArray *main = TLVariantsForTier(master, base, YES, TLMainHD);
    assert([main count] == 2 && [(TLStream *)[main objectAtIndex:0] height] == 480);
    NSArray *high = TLVariantsForTier(master, base, YES, TLHighHD);
    assert([high count] == 3 && [(TLStream *)[high objectAtIndex:0] height] == 720);
    TLStream *stream = [high objectAtIndex:0];
    TLVideoInfo info = {.profile=100, .level=40, .width=1280, .height=720};
    assert(TLApplyVideoInfo(stream, &info, 1) == 1);
    stream.frameRate = 0;
    assert(TLApplyVideoInfo(stream, &info, 1) == TLQualityUnavailable);
    info.fps = 30;
    assert(TLApplyVideoInfo(stream, &info, 1) == 1);
    info.fps = 60;
    assert(TLApplyVideoInfo(stream, &info, 1) == TLQualityUnavailable);
    info.fps = 30;
    stream.tier = TLMainHD;
    assert(TLApplyVideoInfo(stream, &info, 1) == TLBadProfile);
    info.profile = 77;
    assert(TLApplyVideoInfo(stream, &info, 1) == TLBadProfile);
    info.level = 31;
    assert(TLApplyVideoInfo(stream, &info, 1) == 1);
}

static void checkDetailMetadata(void) {
    NSDictionary *info = TLVideoDetails(parse(@"{\"videoPrimaryInfoRenderer\":{"
        "\"dateText\":{\"simpleText\":\"Oct 25, 2009\"},\"videoActions\":{\"likeButtonViewModel\":{"
        "\"buttonViewModel\":{\"title\":\"12K\"}}}}}"));
    assert([[info objectForKey:@"date"] isEqualToString:@"Oct 25, 2009"]);
    assert([[info objectForKey:@"likes"] isEqualToString:@"12K likes"]);
    info = TLVideoDetails(parse(@"{\"videoPrimaryInfoRenderer\":{\"relativeDateText\":{\"runs\":[{\"text\":\"Yesterday\"}]},"
        "\"videoActions\":{\"toggleButtonRenderer\":{\"defaultText\":{\"simpleText\":\"1\"}}}}}"));
    assert([[info objectForKey:@"date"] isEqualToString:@"Yesterday"]);
    assert([[info objectForKey:@"likes"] isEqualToString:@"1 like"]);
    info = TLVideoDetails(parse(@"{\"videoPrimaryInfoRenderer\":{\"videoActions\":{\"likeButtonViewModel\":{"
        "\"buttonViewModel\":{\"title\":\"Like\"}}}}}"));
    assert(![info objectForKey:@"likes"] && ![info objectForKey:@"date"]);
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    checkLog();
    checkDetailMetadata();
    checkHD();
    checkAdvanced();
    checkPages();
    checkHomeMix();
    checkTopicPages();
    checkAudioMode();
    checkPlayback();
    checkConnections();
    checkSearch();
    TLJSON *liveSearch = parse(@"[{\"videoRenderer\":{\"videoId\":\"abcdefghij0\",\"title\":\"Live\","
        "\"lengthText\":\"1:10\",\"badges\":[{\"metadataBadgeRenderer\":{\"style\":\"BADGE_STYLE_TYPE_LIVE_NOW\"}}]}},"
        "{\"lockupViewModel\":{\"contentId\":\"abcdefghij1\",\"metadata\":{\"title\":\"Multi\"},"
        "\"contentImage\":[{\"thumbnailBadgeViewModel\":{\"text\":\"1:00\"}},"
        "{\"thumbnailBadgeViewModel\":{\"badgeStyle\":\"THUMBNAIL_BADGE_STYLE_LIVE\"}}]}},"
        "{\"videoRenderer\":{\"videoId\":\"abcdefghij2\",\"title\":\"Archive\",\"lengthText\":\"10:04\","
        "\"isLiveContent\":true,\"isLive\":false}},"
        "{\"videoRenderer\":{\"videoId\":\"abcdefghij3\",\"title\":\"Watching\",\"viewCountText\":\"34 watching\"}}]");
    NSArray *results = TLVideos(liveSearch, 1, TLHomeVideos);
    assert([results count] == 4);
    assert([[[results objectAtIndex:0] objectForKey:@"duration"] isEqualToString:@"Live"]);
    assert([[[results objectAtIndex:1] objectForKey:@"duration"] isEqualToString:@"Live"]);
    assert([[[results objectAtIndex:2] objectForKey:@"duration"] isEqualToString:@"10:04"]);
    assert(TLVideoType([results objectAtIndex:2]) == TLVideoLive);
    assert([[[results objectAtIndex:3] objectForKey:@"duration"] isEqualToString:@"Live"]);
    assert([[TLThumbnailURL(@"abcdefghijk") absoluteString] isEqualToString:@"https://i.ytimg.com/vi/abcdefghijk/default.jpg"]);
    NSString *route = @"/abcd1234/";
    assert([TLProxyKey(@"/abcd1234/video.mp4", route) isEqualToString:@"video.mp4"]);
    assert([TLProxyKey(@"/abcd1234/video.m3u8", route) isEqualToString:@"video.m3u8"]);
    assert([TLProxyKey(@"/abcd1234/v34.ts", route) isEqualToString:@"v34.ts"]);
    assert(!TLProxyKey(@"/abcd12345/video.mp4", route) && !TLProxyKey(route, route));
    assert(!TLProxyKey(@"/abcd1234/video.mp4", @"/abcd1234"));
    TLJSON *json = parse(@"{}");
    assert(json && ![json first:1]);
    NSMutableString *feed = [NSMutableString stringWithString:@"{\"contents\":["];
    for (int i = 0; i < 1024; i++) {
        if (i) [feed appendString:@","];
        [feed appendFormat:@"{\"videoRenderer\":{\"index\":%d}}", i];
    }
    [feed appendString:@"]}"];
    json = parse(feed);
    int row = [json first:[json field:@"contents" in:1]];
    for (int i = 0; i < 1024; i++) {
        int video = [json field:@"videoRenderer" in:row];
        assert(video && [[json string:[json field:@"index" in:video]] intValue] == i);
        row = [json next:row];
    }
    assert(!row);
    json = parse(@"{\"contents\":["
        "{\"videoRenderer\":{\"videoId\":\"abcdefghijk\",\"title\":\"One minute\",\"lengthText\":{\"simpleText\":\"1:00\"}}},"
        "{\"videoRenderer\":{\"videoId\":\"abcdefghij1\",\"title\":\"Too long\",\"lengthSeconds\":\"61\"}},"
        "{\"videoRenderer\":{\"videoId\":\"abcdefghij2\",\"title\":\"Unknown duration\"}},"
        "{\"reelItemRenderer\":{\"videoId\":\"abcdefghij3\",\"headline\":{\"simpleText\":\"Reel\"}}},"
        "{\"shortsLockupViewModel\":{\"onTap\":{\"reelWatchEndpoint\":{\"videoId\":\"abcdefghij4\"}},"
        "\"overlayMetadata\":{\"primaryText\":{\"content\":\"Short\"}}}}]}");
    int contents = [json field:@"contents" in:1];
    assert([TLVideos(json, contents, TLAllVideos) count] == 5);
    NSArray *normal = TLVideos(json, contents, TLHomeVideos);
    assert([normal count] == 3);
    assert([[[normal objectAtIndex:0] objectForKey:@"duration"] isEqualToString:@"1:00"]);
    assert([[[normal objectAtIndex:1] objectForKey:@"duration"] isEqualToString:@"1:01"]);
    assert(![[[normal objectAtIndex:0] objectForKey:@"short"] boolValue]);
    NSArray *shorts = TLVideos(json, contents, TLShortsOnly);
    assert([shorts count] == 3);
    assert([[[shorts objectAtIndex:2] objectForKey:@"short"] boolValue]);
    assert([[[shorts objectAtIndex:0] objectForKey:@"title"] isEqualToString:@"One minute"]);
    assert([[[shorts objectAtIndex:1] objectForKey:@"title"] isEqualToString:@"Reel"]);
    assert([[[shorts objectAtIndex:2] objectForKey:@"title"] isEqualToString:@"Short"]);
    json = parse(@"{\"contents\":["
        "{\"reelShelfRenderer\":{\"items\":[{\"videoId\":\"abcdefghij1\",\"title\":\"Shelf\"}]}},"
        "{\"videoRenderer\":{\"videoId\":\"abcdefghij2\",\"title\":\"Marked\",\"thumbnailOverlays\":[{\"thumbnailOverlayTimeStatusRenderer\":{\"style\":\"SHORTS\"}}]}},"
        "{\"lockupViewModel\":{\"contentType\":\"LOCKUP_CONTENT_TYPE_VIDEO\",\"contentId\":\"abcdefghij3\",\"metadata\":{\"lockupMetadataViewModel\":{\"title\":{\"content\":\"Normal\"}}}}}]}");
    NSArray *home = TLVideos(json, [json field:@"contents" in:1], TLHomeVideos);
    assert([home count] == 1 && [[[home objectAtIndex:0] objectForKey:@"title"] isEqualToString:@"Normal"]);
    json = parse(@"{\"onResponseReceivedCommands\":[{\"appendContinuationItemsAction\":{\"continuationItems\":["
        "{\"videoRenderer\":{\"videoId\":\"abcdefghij1\",\"title\":\"Clip\",\"lengthSeconds\":15}},"
        "{\"reelItemRenderer\":{\"videoId\":\"abcdefghij2\",\"title\":\"Short\"}},"
        "{\"lockupViewModel\":{\"contentType\":\"LOCKUP_CONTENT_TYPE_VIDEO\",\"contentId\":\"abcdefghij3\","
        "\"metadata\":{\"lockupMetadataViewModel\":{\"title\":{\"content\":\"Long\"}}},"
        "\"contentImage\":{\"thumbnailBadgeViewModel\":{\"text\":\"3:42\"}}}},"
        "{\"videoRenderer\":{\"videoId\":\"abcdefghij4\",\"title\":\"Stream\",\"thumbnailOverlays\":["
        "{\"thumbnailOverlayTimeStatusRenderer\":{\"style\":\"LIVE\"}}]}}]}}]}");
    int continuation = TLContinuationRoot(json);
    NSArray *filtered = TLVideos(json, continuation, TLHomeVideos);
    assert([filtered count] == 3 && [TLVideos(json, continuation, TLAllVideos) count] == 4);
    assert([[[filtered objectAtIndex:0] objectForKey:@"duration"] isEqualToString:@"0:15"]);
    assert([[[filtered objectAtIndex:1] objectForKey:@"duration"] isEqualToString:@"3:42"]);
    assert([[[filtered objectAtIndex:2] objectForKey:@"duration"] isEqualToString:@"Live"]);
    json = parse(@" { \"a\": [1, {\"x\":\"\\uD83D\\uDE00\"}, 3], \"b\":false }");
    int first = [json first:[json field:@"a" in:1]];
    int second = [json next:first];
    assert([[json string:[json field:@"x" in:second]] isEqualToString:@"\U0001f600"]);
    assert([[json string:[json next:second]] intValue] == 3 && ![json next:[json next:second]]);
    assert(!parse(@"[1,]") && !parse(@"{\"key\":\"\\u006\"}"));
    json = parse(@"{\"streamingData\":{\"formats\":["
                 "{\"itag\":18,\"mimeType\":\"video/mp4; codecs=avc1.42001e,mp4a.40.2\",\"url\":\"https://example.org/default\",\"audioTrack\":{\"audioIsDefault\":true}},"
                 "{\"itag\":18,\"mimeType\":\"video/mp4; codecs=avc1.4d401e,mp4a.40.2\",\"url\":\"https://example.org/original\",\"audioTrack\":{\"audioIsOriginal\":true}}]}}");
    assert([[TLProgressive(json) path] isEqualToString:@"/original"]);
    assert([[[TLProgressiveForDevice(json, NULL, YES) objectAtIndex:0] path] isEqualToString:@"/original"]);
    json = parse(@"{\"streamingData\":{\"formats\":["
                 "{\"itag\":18,\"mimeType\":\"video/mp4; codecs=avc1.4d401e,mp4a.40.2\",\"url\":\"https://example.org/main\"},"
                 "{\"itag\":18,\"mimeType\":\"video/mp4; codecs=avc1.42E01E,mp4a.40.2\",\"url\":\"https://example.org/base\"}]}}");
    NSMutableDictionary *codecs = [NSMutableDictionary dictionary];
    NSArray *preferred = TLProgressiveWithCodecs(json, NULL, YES, codecs);
    assert([[codecs objectForKey:[preferred lastObject]] hasPrefix:@"avc1.4d"]);
    assert([preferred count] == 2 && [[[preferred objectAtIndex:0] path] isEqualToString:@"/base"]);
    assert([[[preferred objectAtIndex:1] path] isEqualToString:@"/main"]);
    assert([[TLProgressive(json) path] isEqualToString:@"/main"]);
    assert([TLSystemName(@"3.2.2") isEqualToString:@"iPhone OS 3.2.2"]);
    assert([TLSystemName(@"4.0") isEqualToString:@"iOS 4.0"]);
    assert([TLSystemName(@"10.3.4") isEqualToString:@"iOS 10.3.4"]);
    assert(!TLProgressive(parse(@"{\"streamingData\":{\"adaptiveFormats\":[{\"itag\":18}]}}")));
    NSURL *base = [NSURL URLWithString:@"https://example.org/a/master.m3u8"];
    NSString *master = @"#EXTM3U\n"
        "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"English\",DEFAULT=YES,URI=\"en.m3u8\"\n"
        "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"French (Original)\",URI=\"fr.m3u8\"\n"
        "#EXT-X-STREAM-INF:RESOLUTION=640x360,CODECS=\"avc1.4d401e,mp4a.40.2\",AUDIO=\"a\"\n360.m3u8\n"
        "#EXT-X-STREAM-INF:RESOLUTION=1280x720,CODECS=\"avc1.4d401e,mp4a.40.2\"\n720.m3u8\n"
        "#EXT-X-STREAM-INF:RESOLUTION=320x180,CODECS=\"avc1.64001e,mp4a.40.2\"\nhigh.m3u8\n";
    NSArray *variants = TLVariants(master, base, NO);
    assert([variants count] == 1);
    TLStream *stream = [variants objectAtIndex:0];
    assert([[stream.audio path] isEqualToString:@"/a/fr.m3u8"]);
    TLStream *pair = [[TLVariants(master, base, YES) lastObject] retain];
    assert(pair.legacy && [[pair.audio path] isEqualToString:@"/a/fr.m3u8"]);
    [pair release];
    NSString *combined = [master stringByAppendingString:
        @"#EXT-X-STREAM-INF:RESOLUTION=320x180,CODECS=\"avc1.42001e,mp4a.40.2\"\n180.m3u8\n"
        "#EXT-X-STREAM-INF:RESOLUTION=256x144,CODECS=\"avc1.42001e\"\n144.m3u8\n"];
    variants = TLVariants(combined, base, YES);
    assert([variants count] == 3);
    TLStream *one = [variants objectAtIndex:0], *two = [variants objectAtIndex:1];
    assert(one.legacy && !one.audio && !one.needsTrackProbe && two.needsTrackProbe);
    assert([[variants lastObject] audio]);
    TLStream *selected = [variants lastObject];
    selected.client = @"VISIONOS";
    one.client = @"IOS_PRODUCER";
    two.client = @"VISIONOS";
    TLStream *same = [TLVariants(combined, base, YES) objectAtIndex:0];
    same.client = selected.client;
    NSArray *ordered = TLPreferBaseline([NSArray arrayWithObjects:selected, two, one, nil]);
    assert([ordered count] == 3 && [ordered objectAtIndex:0] == one &&
           [ordered objectAtIndex:1] == selected && [ordered objectAtIndex:2] == two);
    assert([[TLPreferBaseline([NSArray arrayWithObject:selected]) lastObject] isEqual:selected]);
    one.bandwidth = 650000;
    same.bandwidth = 420000;
    ordered = TLPreferBaseline([NSArray arrayWithObjects:one, selected, same, nil]);
    assert([ordered objectAtIndex:0] == same && [ordered objectAtIndex:1] == one);
    assert([ordered lastObject] == selected);
    assert(TLPlaybackTime(0, 0, -1) == 0);
    assert(TLPlaybackTime(0, 77.37, -1) == 77.37);
    assert(TLPlaybackTime(-1, 77.37, -1) == 77.37);
    assert(TLPlaybackTime(78.1, 77.37, -1) == 78.1);
    assert(TLPlaybackTime(77.37, 77.37, 0) == 0);
    assert(TLPlaybackTime(0, 77.37, 25) == 25);
    assert(!TLHandoffClockReady(0, 42.48, 0.25));
    assert(!TLHandoffClockReady(1, 42.48, 0.5));
    assert(!TLHandoffClockReady(84.96, 42.48, 0.5));
    assert(TLHandoffClockReady(42.8, 42.48, 0.5));
    assert(TLHandoffClockReady(40, 42.48, 2.0));
    assert(TLSeekTime(2, 60, -10) == 0 && TLSeekTime(58, 60, 10) == 60);
    assert(TLSeekTime(57, 60, 30) - 57 == 3 && TLSeekTime(2, 60, -15) - 2 == -2);
    double jump = 25;
    for (int i = 0; i < 3; i++) jump = TLSeekTime(jump, 60, -10);
    assert(jump == 0);
    jump = 25;
    for (int i = 0; i < 3; i++) jump = TLSeekTime(jump, 60, 3);
    assert(jump == 34);
    assert(TLSeekTime(20, 60, -15) == 5 && TLSeekTime(0, 0, 10) < 0);
    unsigned char packet[188] = {0x47,0x41,0,0x10,0,2,0xb0,23,0,1,0xc1,0,0,0xe1,1,0xf0,0,
                                0x1b,0xe1,1,0xf0,0,0x0f,0xe1,2,0xf0,0};
    assert(TLTransportTracks(packet, sizeof(packet)) == (TLTrackH264 | TLTrackAAC));
    packet[22] = 0x06;
    assert(TLTransportTracks(packet, sizeof(packet)) == TLTrackH264);
    assert(!TLTransportTracks(packet, 187));
    packet[7] = 255;
    assert(!TLTransportTracks(packet, sizeof(packet)));
    TLPlaylist *single = parsePlaylist(@"#EXTM3U\n#EXT-X-VERSION:4\n#EXT-X-TARGETDURATION:5\n#EXTINF:4.75,\n1.ts\n#EXT-X-ENDLIST\n", base);
    assert([single renderWithAudio:nil prefix:@"v" legacy:YES]);
    NSData *body = single.body;
    NSString *legacy = [[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] autorelease];
    assert([legacy isEqualToString:@"#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:5,\nv0.ts\n#EXT-X-ENDLIST\n"]);
    NSData *reply = TLPlaylistResponse(body, @"bytes=0-1", NO);
    NSString *response = [[[NSString alloc] initWithData:reply encoding:NSUTF8StringEncoding] autorelease];
    assert([response hasPrefix:@"HTTP/1.1 206"] && [response hasSuffix:@"Content-Length: 2\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n#E"]);
    assert([response rangeOfString:@"Content-Range: bytes 0-1/"].location != NSNotFound);
    assert([TLPlaylistResponse(body, @"bytes=0-1", YES) length] == [reply length]-2);
    reply = TLPlaylistResponse(body, @"bytes=1000-", NO);
    response = [[[NSString alloc] initWithData:reply encoding:NSUTF8StringEncoding] autorelease];
    assert([response hasPrefix:@"HTTP/1.1 416"] && [response hasSuffix:@"\r\n\r\n"]);
    NSMutableString *live = [NSMutableString stringWithString:@"#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:50\n#EXT-X-DISCONTINUITY\n"];
    for (int i = 0; i < 12; i++) [live appendFormat:@"#EXTINF:5,\n../%d.ts\n", i];
    TLPlaylist *window = parsePlaylist(live, base);
    assert(window.count == 8 && window.sequence == 54);
    assert([window renderWithAudio:nil prefix:@"v" legacy:NO]);
    NSString *output = [[[NSString alloc] initWithData:window.body encoding:NSUTF8StringEncoding] autorelease];
    assert([output rangeOfString:@"#EXT-X-DISCONTINUITY-SEQUENCE:1"].location != NSNotFound);
    assert([[[window URLForSequence:54] path] isEqualToString:@"/4.ts"]);
    assert([window durationAt:54] == 5 && [window durationAt:53] == 0);
    double seconds = 17.5;
    assert([window duration] == 0 && [window sequenceForTime:&seconds] == 54 && seconds == 0);
    assert([single durationAt:0] == 4.75);
    [live appendString:@"#EXT-X-ENDLIST\n"];
    TLPlaylist *recording = parsePlaylist(live, base);
    assert(recording.count == 12 && [recording duration] == 60);
    seconds = 17.5;
    assert([recording sequenceForTime:&seconds] == 53 && seconds == 15);
    seconds = 35;
    assert([recording sequenceForTime:&seconds] == 57 && seconds == 35);
    seconds = 60;
    assert([recording sequenceForTime:&seconds] == 61 && seconds == 55);
    assert(!parsePlaylist(@"#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:4,\n1.ts", base));
    assert(!parsePlaylist(@"#EXTM3U\n#EXTINF:4,\n1.m4s?key=1", base));
    assert(!parsePlaylist(@"#EXTM3U\n#EXTINF:4,\nhttps://cdn.example.org/mime/video%2Fmp4/1.ts", base));
    assert(!parsePlaylist(@"#EXTM3U\n#EXTINF:4,\nhttp://cdn.example.org/1.ts", base));
    assert(!parsePlaylist(@"#EXTM3U\n#EXT-X-KEY:METHOD=AES-128\n#EXTINF:4,\nx.ts\n", base));
    TLPlaylist *v = parsePlaylist(@"#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:10\n#EXTINF:4,\nv0.ts\n#EXTINF:4,\nv1.ts\n", base);
    TLPlaylist *a = parsePlaylist(@"#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:11\n#EXTINF:4.02,\na0.aac\n#EXTINF:4,\na1.aac\n", base);
    assert([v renderWithAudio:a prefix:@"" legacy:YES] && v.count == 1 && v.sequence == 11);
    assert([[[v URLForSequence:11] path] hasSuffix:@"v1.ts"] && [[[a URLForSequence:11] path] hasSuffix:@"a0.aac"]);
    TLPlaylist *wrong = parsePlaylist(@"#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:11\n#EXTINF:2,\na.ts\n", base);
    assert(![wrong renderWithAudio:a prefix:@"" legacy:YES]);
    assert([a renderAudioFormat:TLPairPackedAAC legacy:YES]);
    NSString *audioBody = [[[NSString alloc] initWithData:a.body encoding:NSUTF8StringEncoding] autorelease];
    assert([audioBody rangeOfString:@"a11.aac"].location != NSNotFound);
    assert([[[a URLForSequence:11] path] hasSuffix:@"a0.aac"]);
    TLPlaylist *tsAudio = parsePlaylist(live, base);
    assert([tsAudio renderAudioFormat:TLPairTS legacy:NO]);
    audioBody = [[[NSString alloc] initWithData:tsAudio.body encoding:NSUTF8StringEncoding] autorelease];
    assert([audioBody rangeOfString:@"a50.ts"].location != NSNotFound);
    assert([parsePlaylist(live, base) renderWithAudio:parsePlaylist(live, base) prefix:@"" legacy:YES]);
    checkLongPlaylist(base);
    assert(TLValidRange(@"bytes=0-") && TLValidRange(@"bytes=-100") && TLValidRange(@"bytes=10-20"));
    assert(!TLValidRange(@"bytes=0-10,20-30") && !TLValidRange(@"bytes=-"));
    long long start, length;
    assert(TLRange(@"bytes=2-6", 10, &start, &length) && start == 2 && length == 5);
    assert(TLRange(@"bytes=-3", 10, &start, &length) && start == 7 && length == 3);
    assert(TLRange(@"bytes=9-", 10, &start, &length) && start == 9 && length == 1);
    assert(!TLRange(@"bytes=10-", 10, &start, &length));
    NSString *segmentHeader = TLSegmentHeaders(211312, nil, &start, &length);
    assert(start == 0 && length == 211312);
    assert([segmentHeader hasPrefix:@"HTTP/1.1 200 OK\r\n"]);
    assert([segmentHeader rangeOfString:@"Content-Type: video/MP2T\r\n"].location != NSNotFound);
    assert([segmentHeader hasSuffix:@"Content-Length: 211312\r\n\r\n"]);
    segmentHeader = TLSegmentHeaders(211312, @"bytes=188-375", &start, &length);
    assert(start == 188 && length == 188 && [segmentHeader hasPrefix:@"HTTP/1.1 206 Partial Content\r\n"]);
    assert([segmentHeader hasSuffix:@"Content-Range: bytes 188-375/211312\r\nContent-Length: 188\r\n\r\n"]);
    segmentHeader = TLSegmentHeaders(211312, @"bytes=211312-", &start, &length);
    assert(length == 0 && [segmentHeader hasPrefix:@"HTTP/1.1 416 Range Not Satisfiable\r\n"]);
    [pool drain];
    return 0;
}
