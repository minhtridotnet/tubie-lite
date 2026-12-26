#import "YouTube.h"
#import "Diagnostics.h"
#import "ConnectionPool.h"
#include <assert.h>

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
    assert(TLFinishOutcome(0, NO, YES, YES, YES) == TLCompleted);
    assert(TLFinishOutcome(-1, NO, YES, YES, YES) == TLCompleted);
    assert(TLFinishOutcome(2, NO, YES, YES, YES) == TLDismissed);
    assert(TLFinishOutcome(1, NO, YES, YES, NO) == TLPlaybackError);
    assert(TLFinishOutcome(-1, YES, YES, YES, NO) == TLPlaybackError);
    assert(TLFinishOutcome(-1, NO, NO, NO, YES) == TLPlaybackError);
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

static void checkLog(void) {
    NSString *name = [[NSProcessInfo processInfo] globallyUniqueString];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    NSString *backup = [path stringByAppendingString:@".1"];
    TLWriteLogEntry(path, @"request elapsed=32ms");
    TLWriteLogEntry(path, @"https://example.org/media?sig=private");
    TLWriteLogEntry(path, @"visitorData=private");
    TLWriteLogEntry(path, @"proxy token=private");
    NSString *log = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    assert([log rangeOfString:@"request elapsed=32ms"].location != NSNotFound);
    assert([log rangeOfString:@"private"].location == NSNotFound);
    assert([[log componentsSeparatedByString:@"[redacted]"] count] == 4);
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
    [defaults removeObjectForKey:@"LogLevel"];
}

static void checkPages(void) {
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

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    checkLog();
    checkPages();
    checkPlayback();
    checkConnections();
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
    assert([TLVideos(json, contents, TLHomeVideos) count] == 3);
    NSArray *shorts = TLVideos(json, contents, TLShortsOnly);
    assert([shorts count] == 3);
    assert([[[shorts objectAtIndex:0] objectForKey:@"title"] isEqualToString:@"One minute"]);
    assert([[[shorts objectAtIndex:1] objectForKey:@"title"] isEqualToString:@"Reel"]);
    assert([[[shorts objectAtIndex:2] objectForKey:@"title"] isEqualToString:@"Short"]);
    json = parse(@"{\"contents\":["
        "{\"reelShelfRenderer\":{\"items\":[{\"videoId\":\"abcdefghij1\",\"title\":\"Shelf\"}]}},"
        "{\"videoRenderer\":{\"videoId\":\"abcdefghij2\",\"title\":\"Marked\",\"thumbnailOverlays\":[{\"thumbnailOverlayTimeStatusRenderer\":{\"style\":\"SHORTS\"}}]}},"
        "{\"lockupViewModel\":{\"contentType\":\"LOCKUP_CONTENT_TYPE_VIDEO\",\"contentId\":\"abcdefghij3\",\"metadata\":{\"lockupMetadataViewModel\":{\"title\":{\"content\":\"Normal\"}}}}}]}");
    NSArray *home = TLVideos(json, [json field:@"contents" in:1], TLHomeVideos);
    assert([home count] == 1 && [[[home objectAtIndex:0] objectForKey:@"title"] isEqualToString:@"Normal"]);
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
    assert(TLSeekTime(2, 60, -10) == 0 && TLSeekTime(58, 60, 10) == 60);
    assert(TLSeekTime(20, 60, -15) == 5 && TLSeekTime(0, 0, 10) < 0);
    unsigned char packet[188] = {0x47,0x41,0,0x10,0,2,0xb0,23,0,1,0xc1,0,0,0xe1,1,0xf0,0,
                                0x1b,0xe1,1,0xf0,0,0x0f,0xe1,2,0xf0,0};
    assert(TLTransportTracks(packet, sizeof(packet)) == (TLTrackH264 | TLTrackAAC));
    packet[22] = 0x06;
    assert(TLTransportTracks(packet, sizeof(packet)) == TLTrackH264);
    assert(!TLTransportTracks(packet, 187));
    packet[7] = 255;
    assert(!TLTransportTracks(packet, sizeof(packet)));
    NSString *legacy = TLRewrite(@"#EXTM3U\n#EXT-X-VERSION:4\n#EXT-X-TARGETDURATION:5\n#EXTINF:4.75,\n1.ts\n#EXT-X-ENDLIST\n",
                                  base, @"v", [NSMutableDictionary dictionary], YES);
    assert([legacy isEqualToString:@"#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:5,\nv0.ts\n#EXT-X-ENDLIST\n"]);
    NSData *body = [legacy dataUsingEncoding:NSUTF8StringEncoding];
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
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    NSString *output = TLRewrite(live, base, @"http://127.0.0.1:1/x/", map, NO);
    assert([map count] == 8 && [output rangeOfString:@"#EXT-X-MEDIA-SEQUENCE:54"].location != NSNotFound);
    assert([output rangeOfString:@"#EXT-X-DISCONTINUITY-SEQUENCE:1"].location != NSNotFound);
    assert([[[map objectForKey:@"http://127.0.0.1:1/x/54.ts"] path] isEqualToString:@"/4.ts"]);
    [live appendString:@"#EXT-X-ENDLIST\n"];
    assert(TLRewrite(live, base, @"x", map, NO) && [map count] == 20);
    assert(!TLRewrite(@"#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:4,\n1.ts", base, @"x", map, NO));
    assert(!TLRewrite(@"#EXTM3U\n#EXTINF:4,\n1.m4s?key=1", base, @"x", map, YES));
    NSString *v = @"#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:10\n#EXTINF:4,\nv0.ts\n#EXTINF:4,\nv1.ts\n";
    NSString *a = @"#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:11\n#EXTINF:4.02,\na0.aac\n#EXTINF:4,\na1.aac\n";
    [map removeAllObjects];
    output = TLPairPlaylist(v, base, a, base, @"", map);
    assert([output hasSuffix:@"#EXT-X-MEDIA-SEQUENCE:11\n#EXTINF:4,\n11.ts\n"] && [map count] == 1);
    NSArray *urls = [map objectForKey:@"11.ts"];
    assert([[[urls objectAtIndex:0] path] hasSuffix:@"v1.ts"] && [[[urls objectAtIndex:1] path] hasSuffix:@"a0.aac"]);
    assert(!TLPairPlaylist(v, base, @"#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:11\n#EXTINF:2,\na.ts\n", base, @"", map));
    assert(!TLPairPlaylist(v, base, @"#EXTM3U\n#EXT-X-KEY:METHOD=AES-128\n#EXTINF:4,\nx.ts\n", base, @"", map));
    assert(!TLPairPlaylist(v, base, @"#EXTM3U\n#EXT-X-MAP:URI=\"a.mp4\"\n#EXTINF:4,\nx.m4s\n", base, @"", map));
    [map removeAllObjects];
    assert(TLPairPlaylist(live, base, live, base, @"", map) && [map count] == 12);
    assert(TLValidRange(@"bytes=0-") && TLValidRange(@"bytes=-100") && TLValidRange(@"bytes=10-20"));
    assert(!TLValidRange(@"bytes=0-10,20-30") && !TLValidRange(@"bytes=-"));
    long long start, length;
    assert(TLRange(@"bytes=2-6", 10, &start, &length) && start == 2 && length == 5);
    assert(TLRange(@"bytes=-3", 10, &start, &length) && start == 7 && length == 3);
    assert(TLRange(@"bytes=9-", 10, &start, &length) && start == 9 && length == 1);
    assert(!TLRange(@"bytes=10-", 10, &start, &length));
    [pool drain];
    return 0;
}
