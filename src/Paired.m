#import "Paired.h"
#import "HTTP.h"
#import "Diagnostics.h"
#import "YouTube.h"
#include <string.h>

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

static int probeOnce(NSURL *url, NSString *agent, TLJob *job, int64_t *time, BOOL audio, BOOL combined, TLStream *stream) {
    if ([job cancelled]) return TLTruncated;
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    NSDictionary *fields = [NSDictionary dictionaryWithObjectsAndKeys:agent, @"User-Agent",
                            @"bytes=0-32767", @"Range", nil];
    if (!url) return TLBadPlaylist;
    TLHTTP *http = [TLHTTP open:url method:@"GET" headers:fields body:nil];
    SegmentReader reader = {http, job, 0, "unknown", NULL, 0};
    int clockPID = -1;
    const char *clockSource = "unknown";
    int result;
    if (http.status != 200 && http.status != 206) result = audio ? TLAudioHTTP : TLVideoHTTP;
    else if (audio) result = TLProbeAudio(readBytes, &reader, *time);
    else {
        TLVideoInfo info = {.legacy=stream.strictProfile, .allowHigh=stream.tier == TLHighHD};
        result = TLProbeVideoProfile(readBytes, &reader, time, combined, &clockPID, &clockSource,
                                     stream.inspect ? &info : NULL);
        if (stream.inspect) result = TLApplyVideoInfo(stream, &info, result);
    }
    if (result == TLMP4) reader.container = "MP4";
    if (![job cancelled]) {
        if (!audio && result > 0)
            TLImportantLog(@"HLS video clock PID=%d initial=%s", clockPID, clockSource);
        TLImportantLog(@"HLS %@ probe HTTP=%d container=%s bytes=%d elapsed=%ldms result=%s",
            audio ? @"audio" : @"video", http.status, reader.container, reader.count, TLMillisSince(start),
            result > 0 && !audio ? "H264 TS" : TLPairResult(result));
    }
    return result;
}

static int probe(NSURL *url, NSString *agent, TLJob *job, int64_t *time, BOOL audio, BOOL combined, TLStream *stream) {
    int result = probeOnce(url, agent, job, time, audio, combined, stream);
    if (![job cancelled] && (result == TLVideoHTTP || result == TLAudioHTTP || result == TLTruncated)) {
        TLImportantLog(@"HLS retrying first %@ segment with existing playlist", audio ? @"audio" : @"video");
        result = probeOnce(url, agent, job, time, audio, combined, stream);
    }
    return result;
}

int TLTransferPair(NSArray *pair, NSString *agent, TLConnectionPool *pool, TLWriteBytes writeBytes, void *destination,
                   TLContinuity *state, int64_t sequence, BOOL discontinuity, BOOL allowHigh) {
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    NSDictionary *fields = [NSDictionary dictionaryWithObject:agent forKey:@"User-Agent"];
    state->packetError = NULL;
    TLHTTP *video = [TLHTTP segment:[pair objectAtIndex:0] headers:fields pool:pool];
    if (video.status != 200) return TLVideoHTTP;
    TLHTTP *audio = [TLHTTP segment:[pair objectAtIndex:1] headers:fields pool:pool];
    if (audio.status != 200) return TLAudioHTTP;
    int last = 0;
    SegmentReader v = {video, nil, 0, "unknown", &last, 0}, a = {audio, nil, 0, "unknown", &last, 1};
    int result = TLCombineForProfile(readBytes, &v, &a, writeBytes, destination, state, sequence, discontinuity, allowHigh);
    TLLog(@"HLS clocks sequence=%lld videoPTS=%lld videoDTS=%lld generatedPCR=%lld",
          (long long)sequence, (long long)state->firstVideoPTS, (long long)state->firstVideoDTS,
          (long long)state->firstGeneratedPCR);
    TLLog(@"HLS boundary sequence=%lld audioPTS=%lld nextPTS=%lld frames=%u adjustedTicks=%lld",
          (long long)sequence, (long long)state->firstAudio, (long long)state->nextAudio,
          state->frames, (long long)state->adjustment);
    if (state->packetError)
        TLImportantLog(@"HLS packet error=%s sequence=%lld offset=%d pid=%d flags=%04x adaptation=%d payloadOffset=%d frames=%u",
                       state->packetError, (long long)sequence, (last ? a.count : v.count)-188,
                       state->pid, state->packetFlags, state->adaptation, state->payloadOffset, state->frames);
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

typedef struct {
    TLHTTP *http;
    TLJob *job;
    int bytes;
    long readTime;
} PlaylistReader;

static int readPlaylist(void *input, void *bytes, int length) {
    PlaylistReader *reader = input;
    if ([reader->job cancelled]) return -1;
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    int n = [reader->http read:bytes length:length];
    reader->readTime += TLMillisSince(start);
    if (n > 0) reader->bytes += n;
    return n;
}

static TLPlaylist *loadPlaylist(NSURL *url, NSString *agent, TLJob *job, BOOL audio, int *failure) {
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    NSDictionary *fields = [NSDictionary dictionaryWithObject:agent forKey:@"User-Agent"];
    TLHTTP *http = [TLHTTP playlist:url headers:fields];
    if (http.status != 200) {
        *failure = audio ? TLAudioHTTP : TLVideoHTTP;
        TLImportantLog(@"HLS %@ playlist HTTP=%d", audio ? @"audio" : @"video", http.status);
        return nil;
    }
    PlaylistReader reader = {http, job, 0, 0};
    long headers = TLMillisSince(start);
    TLPlaylist *list = [TLPlaylist read:readPlaylist input:&reader base:http.url failure:failure];
    TLImportantLog(@"HLS %@ playlist bytes=%d segments=%lu download=%ldms parse=%ldms result=%s",
                   audio ? @"audio" : @"video", reader.bytes, (unsigned long)list.count,
                   headers+reader.readTime, MAX(0L, TLMillisSince(start)-headers-reader.readTime),
                   list ? "ok" : TLPairResult(*failure));
    return list;
}

@interface TLAudioPlaylist : NSObject {
    NSCondition *condition;
    TLPlaylist *result;
    int failure;
    BOOL finished;
}
- (TLPlaylist *)waitForResult:(int *)status;
@end

@implementation TLAudioPlaylist
- (id)init {
    if ((self = [super init])) condition = [[NSCondition alloc] init];
    return self;
}
- (void)dealloc {
    [condition release];
    [result release];
    [super dealloc];
}
- (void)download:(NSArray *)parameters {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    TLJob *job = [parameters count] == 3 ? [parameters lastObject] : nil;
    [TLHTTP setCurrentJob:job];
    result = [loadPlaylist([parameters objectAtIndex:0], [parameters objectAtIndex:1], job, YES, &failure) retain];
    [TLHTTP setCurrentJob:nil];
    [condition lock];
    finished = YES;
    [condition signal];
    [condition unlock];
    [pool drain];
}
- (TLPlaylist *)waitForResult:(int *)status {
    [condition lock];
    while (!finished) [condition wait];
    *status = failure;
    [condition unlock];
    return result;
}
@end

TLPlaylist *TLRefreshAudio(TLStream *stream) {
    int failure = 0;
    TLPlaylist *list = loadPlaylist(stream.audio ?: stream.url, stream.agent, nil, YES, &failure);
    return [list storeIndex] ? list : nil;
}

static int firstFrame(void *context, const void *data, int length) {
    *(BOOL *)context = YES;
    return 0;
}

int TLLoadAudioList(TLStream *stream, TLJob *job) {
    int status = 0;
    TLPlaylist *list = loadPlaylist(stream.audio ?: stream.url, stream.agent, job, YES, &status);
    if (!list) return status;
    NSDictionary *fields = [NSDictionary dictionaryWithObject:stream.agent forKey:@"User-Agent"];
    TLHTTP *http = [TLHTTP open:[list URLForSequence:list.sequence] method:@"GET" headers:fields body:nil];
    if (http.status != 200) return TLAudioHTTP;
    SegmentReader reader = {http, job, 0, "unknown", NULL, 0};
    BOOL found = NO;
    status = TLExtractAAC(readBytes, &reader, firstFrame, &found);
    if (!found) return status;
    status = 1;
    if (![list storeIndex]) return TLStorageFailed;
    stream.audioList = list;
    return status;
}

int TLLoadPlaylists(TLStream *stream, TLJob *job) {
    int status = 0, audioStatus = 0;
    BOOL paired = stream.legacy && stream.audio;
    TLAudioPlaylist *worker = nil;
    if (stream.audio && !stream.audioList) {
        worker = [[[TLAudioPlaylist alloc] init] autorelease];
        NSArray *parameters = [NSArray arrayWithObjects:stream.audio, stream.agent, job, nil];
        [NSThread detachNewThreadSelector:@selector(download:) toTarget:worker withObject:parameters];
    }
    TLPlaylist *video = loadPlaylist(stream.url, stream.agent, job, NO, &status);
    TLPlaylist *audio = stream.audioList ?: [worker waitForResult:&audioStatus];
    if (audio.ended) stream.audioList = audio;
    if (!video) return status;
    if (worker && !audio) return audioStatus;
    if ([job cancelled]) return TLTruncated;
    if (![video renderWithAudio:paired ? audio : nil prefix:paired ? @"" : @"v" legacy:stream.legacy])
        return TLBadPlaylist;
    if (job && (stream.legacy || stream.needsTrackProbe || stream.backgroundAudio || stream.inspect)) {
        int64_t time = 0;
        status = probe([video URLForSequence:video.sequence], stream.agent, job, &time, NO, !audio, stream);
        if (status <= 0 && (stream.legacy || stream.needsTrackProbe || stream.inspect)) return status;
        if (stream.inspect && !stream.format)
            stream.format = [NSString stringWithFormat:@"HLS MPEG-TS %dp", stream.height];
        if ((paired || stream.backgroundAudio) && status > 0) {
            status = probe([audio URLForSequence:video.ended ? audio.sequence : video.sequence],
                           stream.agent, job, &time, YES, NO, nil);
            if (paired && status <= 0) return status;
            if (status > 0) stream.audioFormat = status;
            if (paired) stream.format = [stream.format stringByAppendingString:@" (combined)"];
        }
    }
    if (paired && !stream.backgroundAudio) {
        if (![audio storeIndex]) return TLBadPlaylist;
    } else if (audio && !audio.body && ![audio renderAudioFormat:stream.audioFormat legacy:stream.legacy]) return TLBadPlaylist;
    stream.videoList = video;
    stream.audioList = audio;
    return 1;
}
