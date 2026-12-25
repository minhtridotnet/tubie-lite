#import "YouTube.h"
#include <assert.h>

static TLJSON *parse(NSString *text) {
    return [TLJSON parse:[text dataUsingEncoding:NSUTF8StringEncoding]];
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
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
    assert([TLVideos(json, contents, NO) count] == 5);
    NSArray *shorts = TLVideos(json, contents, YES);
    assert([shorts count] == 3);
    assert([[[shorts objectAtIndex:0] objectForKey:@"title"] isEqualToString:@"One minute"]);
    assert([[[shorts objectAtIndex:1] objectForKey:@"title"] isEqualToString:@"Reel"]);
    assert([[[shorts objectAtIndex:2] objectForKey:@"title"] isEqualToString:@"Short"]);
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
    NSArray *variants = TLVariants(master, base);
    assert([variants count] == 1);
    TLStream *stream = [variants objectAtIndex:0];
    assert([[stream.audio path] isEqualToString:@"/a/fr.m3u8"]);
    NSMutableString *live = [NSMutableString stringWithString:@"#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:50\n#EXT-X-DISCONTINUITY\n"];
    for (int i = 0; i < 12; i++) [live appendFormat:@"#EXTINF:5,\n../%d.ts\n", i];
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    NSString *output = TLRewrite(live, base, @"http://127.0.0.1:1/x/", map);
    assert([map count] == 8 && [output rangeOfString:@"#EXT-X-MEDIA-SEQUENCE:54"].location != NSNotFound);
    assert([output rangeOfString:@"#EXT-X-DISCONTINUITY-SEQUENCE:1"].location != NSNotFound);
    assert([[[map objectForKey:@"http://127.0.0.1:1/x/54.ts"] path] isEqualToString:@"/4.ts"]);
    [live appendString:@"#EXT-X-ENDLIST\n"];
    assert(TLRewrite(live, base, @"x", map) && [map count] == 20);
    assert(!TLRewrite(@"#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:4,\n1.ts", base, @"x", map));
    assert(!TLRewrite(@"#EXTM3U\n#EXTINF:4,\n1.m4s?key=1", base, @"x", map));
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
