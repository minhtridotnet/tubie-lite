#import "Paired.h"
#import "HTTP.h"
#import "Diagnostics.h"
#import "YouTube.h"

typedef struct {
    TLJob *job;
    TLStream *stream;
    long long start;
    int used, requests;
    unsigned char bytes[4096];
} MP4Reader;

static int fill(MP4Reader *reader, long long start, int length) {
    if ([reader->job cancelled] || ++reader->requests > 16 || start > INT64_MAX-length) return 0;
    NSString *range = [NSString stringWithFormat:@"bytes=%lld-%lld", start, start+length-1];
    NSDictionary *fields = [NSDictionary dictionaryWithObjectsAndKeys:
        reader->stream.agent, @"User-Agent", range, @"Range", nil];
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    TLHTTP *http = [TLHTTP open:reader->stream.url method:@"GET" headers:fields body:nil];
    NSString *returned = [http.headers objectForKey:@"content-range"];
    NSString *prefix = [NSString stringWithFormat:@"bytes %lld-", start];
    BOOL valid = (http.status == 200 && !start) ||
                 (http.status == 206 && [returned hasPrefix:prefix]);
    reader->start = start;
    reader->used = 0;
    while (valid && reader->used < length && ![reader->job cancelled]) {
        int n = [http read:reader->bytes+reader->used length:length-reader->used];
        if (n < 0) valid = NO;
        if (n <= 0) break;
        reader->used += n;
    }
    if (valid && http.status == 206) {
        NSString *expected = [NSString stringWithFormat:@"bytes %lld-%lld/", start, start+reader->used-1];
        valid = [returned hasPrefix:expected];
    }
    if (valid && !start) reader->stream.url = http.url;
    TLLog(@"media probe HTTP=%d offset=%lld bytes=%d valid=%d", http.status, start, reader->used, valid);
    [pool drain];
    return valid && reader->used;
}

static int readAt(void *source, int64_t offset, void *bytes, int length) {
    MP4Reader *reader = source;
    if (offset < 0 || length <= 0 || length > (int)sizeof(reader->bytes)) return 0;
    if (offset < reader->start || offset-reader->start > reader->used-length) {
        if (!fill(reader, offset, sizeof(reader->bytes)) || reader->used < length) return 0;
    }
    memcpy(bytes, reader->bytes+(offset-reader->start), (size_t)length);
    return 1;
}

int TLProbeDirect(TLStream *stream, TLJob *job, BOOL repair, BOOL allowMP4) {
    MP4Reader reader = {.job=job, .stream=stream};
    if (!fill(&reader, 0, stream.inspect ? 4096 : 1024)) return TLVideoHTTP;
    NSData *prefix = [NSData dataWithBytes:reader.bytes length:reader.used];
    int type = TLRepairFormat(prefix);
    if (repair && (type == TLMasterHLS || type == TLMediaHLS)) return type;
    if (type != TLDirectMP4) return TLUnknownContainer;
    if (!allowMP4) return TLDirectMP4;
    if (stream.inspect) {
        TLVideoInfo info = {.legacy=stream.strictProfile};
        int status = TLInspectMP4(readAt, &reader, &info);
        status = TLApplyVideoInfo(stream, &info, status);
        if (status < 0) return status;
    }
    if (repair) stream.format = [NSString stringWithFormat:@"MP4 %dp", stream.height];
    return TLDirectMP4;
}
