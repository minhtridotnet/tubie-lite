#import "Paired.h"
#import "HTTP.h"
#import "Diagnostics.h"
#import "YouTube.h"
#include <string.h>

int TLPlaylistFailure(NSString *text) {
    if (![text length]) return TLBadPlaylist;
    NSString *lower = [text lowercaseString];
    if ([lower rangeOfString:@"#ext-x-key:"].location != NSNotFound) return TLEncrypted;
    if ([lower rangeOfString:@"#ext-x-map:"].location != NSNotFound ||
        [lower rangeOfString:@".m4s"].location != NSNotFound ||
        [lower rangeOfString:@".mp4"].location != NSNotFound ||
        [lower rangeOfString:@".m4a"].location != NSNotFound ||
        [lower rangeOfString:@"/mime/video%2fmp4"].location != NSNotFound ||
        [lower rangeOfString:@"/mime/audio%2fmp4"].location != NSNotFound ||
        [lower rangeOfString:@"/mime/video/mp4"].location != NSNotFound ||
        [lower rangeOfString:@"/mime/audio/mp4"].location != NSNotFound) return TLMP4;
    return TLBadPlaylist;
}

static NSArray *loadPlaylist(NSURL *url, NSString *agent, BOOL audio, int *failure) {
    NSDictionary *fields = [NSDictionary dictionaryWithObject:agent forKey:@"User-Agent"];
    TLHTTP *http = [TLHTTP open:url method:@"GET" headers:fields body:nil];
    NSData *body = [http dataWithLimit:1024*1024];
    if (!body) {
        *failure = http.status == 200 ? TLTruncated : audio ? TLAudioHTTP : TLVideoHTTP;
        TLImportantLog(@"HLS %@ playlist HTTP=%d result=%s", audio ? @"audio" : @"video", http.status, TLPairResult(*failure));
        return nil;
    }
    NSString *text = [[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] autorelease];
    if (!text) {
        *failure = TLBadPlaylist;
        return nil;
    }
    return [NSArray arrayWithObjects:text, http.url, nil];
}

static NSString *pairPlaylists(NSArray *video, NSArray *audio, NSMutableDictionary *segments) {
    return TLPairPlaylist([video objectAtIndex:0], [video objectAtIndex:1],
                          [audio objectAtIndex:0], [audio objectAtIndex:1], @"", segments);
}

NSString *TLFetchPair(TLStream *stream, NSMutableDictionary *segments) {
    int failure = 0;
    NSArray *video = loadPlaylist(stream.url, stream.agent, NO, &failure);
    if (!video) return nil;
    NSArray *audio = loadPlaylist(stream.audio, stream.agent, YES, &failure);
    return audio ? pairPlaylists(video, audio, segments) : nil;
}

typedef struct {
    TLHTTP *http;
    TLJob *job;
    int count;
    const char *container;
    int *lastTrack;
    int track;
} SegmentReader;

static int readBytes(void *input, void *bytes, int length) {
    SegmentReader *reader = input;
    if (reader->lastTrack) *reader->lastTrack = reader->track;
    if ([reader->job cancelled]) return -1;
    if (reader->job) {
        if (reader->count >= 32768) return 0;
        length = MIN(length, 32768-reader->count);
    }
    int count = [reader->http read:bytes length:length];
    if (count <= 0) return count;
    if (!reader->count) {
        const unsigned char *p = bytes;
        if (p[0] == 0x47) reader->container = "MPEG-TS";
        else if (p[0] == 0xff) reader->container = "ADTS";
        else if (count >= 3 && !memcmp(p, "ID3", 3)) reader->container = "ID3";
    }
    reader->count += count;
    return count;
}

static int probe(NSURL *url, NSString *agent, TLJob *job, int64_t *time, BOOL audio, BOOL combined) {
    if ([job cancelled]) return TLTruncated;
    NSDictionary *fields = [NSDictionary dictionaryWithObjectsAndKeys:agent, @"User-Agent",
                            @"bytes=0-32767", @"Range", nil];
    TLHTTP *http = [TLHTTP open:url method:@"GET" headers:fields body:nil];
    SegmentReader reader = {http, job, 0, "unknown", NULL, 0};
    int clockPID = -1;
    const char *clockSource = "unknown";
    int result;
    if (http.status != 200 && http.status != 206) result = audio ? TLAudioHTTP : TLVideoHTTP;
    else if (audio) result = TLProbeAudio(readBytes, &reader, *time);
    else result = TLProbeVideoClock(readBytes, &reader, time, combined, &clockPID, &clockSource);
    if (result == TLMP4) reader.container = "MP4";
    if (![job cancelled]) {
        if (!audio && result > 0)
            TLImportantLog(@"HLS video clock PID=%d initial=%s", clockPID, clockSource);
        TLImportantLog(@"HLS %@ probe HTTP=%d container=%s bytes=%d result=%s",
            audio ? @"audio" : @"video", http.status, reader.container, reader.count,
            result > 0 && !audio ? "H264 TS" : TLPairResult(result));
    }
    return result;
}

int TLProbeCombined(NSURL *url, NSString *agent, TLJob *job) {
    int64_t time = 0;
    return probe(url, agent, job, &time, NO, YES);
}

int TLTransferPair(NSArray *pair, NSString *agent, TLConnectionPool *pool, TLWriteBytes writeBytes, void *destination) {
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    NSDictionary *fields = [NSDictionary dictionaryWithObject:agent forKey:@"User-Agent"];
    TLHTTP *video = [TLHTTP segment:[pair objectAtIndex:0] headers:fields pool:pool];
    if (video.status != 200) return TLVideoHTTP;
    TLHTTP *audio = [TLHTTP segment:[pair objectAtIndex:1] headers:fields pool:pool];
    if (audio.status != 200) return TLAudioHTTP;
    int last = 0;
    SegmentReader v = {video, nil, 0, "unknown", &last, 0}, a = {audio, nil, 0, "unknown", &last, 1};
    int result = TLCombine(readBytes, &v, &a, writeBytes, destination);
    // A bad packet can arrive after the other track has been consumed in full.
    // The pool independently checks each response's framing and unread TLS bytes.
    [video recycle:pool];
    [audio recycle:pool];
    TLLog(@"HLS transfer elapsed=%ldms videoBytes=%d audioBytes=%d lastRead=%s offset=%d result=%s",
          TLMillisSince(start), v.count, a.count, last ? "audio" : "video", last ? a.count : v.count, TLPairResult(result));
    if (result < 0 && result != TLWriteFailed)
        TLImportantLog(@"HLS segment failed: %s lastRead=%s offset=%d", TLPairResult(result),
                       last ? "audio" : "video", last ? a.count : v.count);
    return result;
}

static id firstSegment(NSString *playlist, NSDictionary *segments) {
    for (NSString *line in [playlist componentsSeparatedByString:@"\n"])
        if ([line hasSuffix:@".ts"]) return [segments objectForKey:line];
    return nil;
}

int TLProbePair(TLStream *stream, TLJob *job, NSMutableDictionary *audioCache) {
    int result = 0;
    NSArray *video = loadPlaylist(stream.url, stream.agent, NO, &result);
    if (!video || [job cancelled]) return result;
    NSMutableDictionary *segments = [NSMutableDictionary dictionary];
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *text = TLRewrite([video objectAtIndex:0], [video objectAtIndex:1], @"", segments, NO);
    NSURL *first = [firstSegment(text, segments) retain];
    [pool drain];
    [first autorelease];
    if (!first) return TLPlaylistFailure([video objectAtIndex:0]);
    int64_t time = 0;
    result = probe(first, stream.agent, job, &time, NO, NO);
    if (result < 0 || [job cancelled]) return result;

    NSArray *audio = [audioCache objectForKey:stream.audio];
    if (!audio) {
        audio = loadPlaylist(stream.audio, stream.agent, YES, &result);
        if (!audio || [job cancelled]) return result;
        if ([(NSString *)[audio objectAtIndex:0] rangeOfString:@"#EXT-X-ENDLIST"].location != NSNotFound)
            [audioCache setObject:audio forKey:stream.audio];
    }
    [segments removeAllObjects];
    text = pairPlaylists(video, audio, segments);
    NSArray *pair = firstSegment(text, segments);
    if (!pair) return TLPlaylistFailure([audio objectAtIndex:0]);
    // A live audio window can start later than the video window.
    if (![first isEqual:[pair objectAtIndex:0]]) {
        result = probe([pair objectAtIndex:0], stream.agent, job, &time, NO, NO);
        if (result < 0 || [job cancelled]) return result;
    }
    result = probe([pair objectAtIndex:1], stream.agent, job, &time, YES, NO);
    if (result <= 0 || [job cancelled]) return result;
    stream.initialPlaylist = text;
    stream.initialSegments = segments;
    stream.format = [stream.format stringByAppendingString:@" (combined)"];
    return result;
}
