#import "Playlist.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

enum { MaxBytes = 16*1024*1024, MaxLine = 8192, LiveWindow = 8 };

typedef struct {
    double seconds;
    unsigned int offset;
    unsigned short length;
    BOOL discontinuity;
} Segment;

typedef struct {
    TLReadBytes read;
    void *input;
    unsigned char buffer[4096];
    int length, cursor, total;
} Lines;

static int nextLine(Lines *lines, char *line) {
    int size = 0;
    for (;;) {
        if (lines->cursor == lines->length) {
            lines->length = lines->read(lines->input, lines->buffer, sizeof(lines->buffer));
            lines->cursor = 0;
            if (lines->length < 0 || lines->length > (int)sizeof(lines->buffer)) return -1;
            if (!lines->length) {
                if (!size) return 0;
                break;
            }
            lines->total += lines->length;
            if (lines->total > MaxBytes) return -1;
        }
        const unsigned char *src = lines->buffer + lines->cursor;
        int available = lines->length - lines->cursor;
        const unsigned char *end = memchr(src, '\n', available);
        int count = end ? (int)(end-src) : available;
        if (count > MaxLine-size || memchr(src, 0, count)) return -1;
        memcpy(line+size, src, count);
        size += count;
        lines->cursor += count;
        if (end) {
            lines->cursor++;
            break;
        }
    }
    if (size && line[size-1] == '\r') size--;
    line[size] = 0;
    return 1;
}

static int segmentFormat(char *line) {
    // Check the path without creating thousands of NSURL objects or copying signed queries.
    char *end = strpbrk(line, "?#");
    char saved = end ? *end : 0;
    if (end) *end = 0;
    const char *scheme = strstr(line, "://");
    int result = 1;
    if ((scheme && strncasecmp(line, "https://", 8) && strncasecmp(line, "http://", 7)) || !line[0] ||
        (!strncasecmp(line, "https://", 8) && (!line[8] || line[8] == '/')) ||
        strpbrk(line, " \t\r\\") || (!scheme && strchr(line, ':'))) result = TLBadPlaylist;
    if (strcasestr(line, ".m4s") || strcasestr(line, ".mp4") || strcasestr(line, ".m4a") ||
        strcasestr(line, "/mime/video%2fmp4") || strcasestr(line, "/mime/audio%2fmp4") ||
        strcasestr(line, "/mime/video/mp4") || strcasestr(line, "/mime/audio/mp4")) result = TLMP4;
    if (end) *end = saved;
    return result;
}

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

@implementation TLPlaylist
@synthesize ended, body, sequence, count;

- (id)init {
    if ((self = [super init])) {
        file = -1;
        indexData = [[NSMutableData alloc] init];
    }
    return self;
}

- (void)dealloc {
    if (file >= 0) close(file);
    [base release];
    [indexData release];
    [body release];
    [super dealloc];
}

- (int)parse:(Lines *)lines {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"tubie-index-XXXXXX"];
    char *name = strdup([path fileSystemRepresentation]);
    if (!name) return TLBadPlaylist;
    file = mkstemp(name);
    if (file >= 0 && unlink(name)) {
        close(file);
        file = -1;
    }
    free(name);
    if (file < 0) return TLBadPlaylist;
    char line[MaxLine+1];
    int status = nextLine(lines, line);
    if (status < 0) return TLTruncated;
    if (!status || strcmp(line, "#EXTM3U")) return TLBadPlaylist;
    Segment item = {0};
    char batch[16384];
    int used = 0;
    while ((status = nextLine(lines, line)) > 0) {
        if (!line[0]) continue;
        if (!strncmp(line, "#EXT-X-KEY", 10)) return TLEncrypted;
        if (!strncmp(line, "#EXT-X-MAP", 10)) return TLMP4;
        if (!strncmp(line, "#EXT-X-BYTERANGE", 16) || !strncmp(line, "#EXT-X-STREAM-INF", 17) ||
            !strncmp(line, "#EXT-X-PART", 11) || !strncmp(line, "#EXT-X-SKIP", 11)) return TLBadPlaylist;
        if (!strncmp(line, "#EXT-X-MEDIA-SEQUENCE:", 22)) sequence = strtoll(line+22, NULL, 10);
        else if (!strncmp(line, "#EXT-X-DISCONTINUITY-SEQUENCE:", 30)) discontinuity = strtoll(line+30, NULL, 10);
        else if (!strncmp(line, "#EXT-X-TARGETDURATION:", 22)) target = atoi(line+22);
        else if (!strcmp(line, "#EXT-X-ENDLIST")) ended = YES;
        else if (!strcmp(line, "#EXT-X-DISCONTINUITY")) item.discontinuity = YES;
        else if (!strncmp(line, "#EXTINF:", 8)) {
            item.seconds = strtod(line+8, NULL);
            if (!isfinite(item.seconds) || item.seconds <= 0 || item.seconds > 86400) return TLBadPlaylist;
        } else if (line[0] != '#') {
            if (!item.seconds || ended) return TLBadPlaylist;
            if (!strncasecmp(line, "http://", 7) && ![[base scheme] isEqualToString:@"http"]) return TLBadPlaylist;
            int format = segmentFormat(line);
            if (format < 0) return format;
            item.length = (unsigned short)strlen(line);
            if (used + item.length > (int)sizeof(batch)) {
                if (write(file, batch, used) != used) return TLBadPlaylist;
                used = 0;
            }
            memcpy(batch+used, line, item.length);
            used += item.length;
            [indexData appendBytes:&item length:sizeof(item)];
            item.offset += item.length;
            item.seconds = 0;
            item.discontinuity = NO;
            count++;
        }
    }
    if (status < 0 || item.seconds) return TLTruncated;
    if (used && write(file, batch, used) != used) return TLBadPlaylist;
    if (!count || sequence < 0 || discontinuity < 0 || target < 0 || target > 86400 ||
        sequence > 0x7fffffffffffffffLL - (long long)count ||
        discontinuity > 0x7fffffffffffffffLL - (long long)count) return TLBadPlaylist;
    if (!ended && count > LiveWindow) {
        start = count - LiveWindow;
        const Segment *items = [indexData bytes];
        for (NSUInteger i = 0; i < start; i++) discontinuity += items[i].discontinuity;
        sequence += start;
        count = LiveWindow;
    }
    return 1;
}

+ (TLPlaylist *)read:(TLReadBytes)reader input:(void *)input base:(NSURL *)url failure:(int *)failure {
    TLPlaylist *list = [[self alloc] init];
    list->base = [url retain];
    Lines lines = {reader, input, {0}, 0, 0, 0};
    *failure = [list parse:&lines];
    if (*failure < 0) {
        [list release];
        return nil;
    }
    return [list autorelease];
}

- (BOOL)segment:(Segment *)item at:(long long)number {
    if (number < sequence || number-sequence >= (long long)count) return NO;
    NSUInteger i = start + (NSUInteger)(number-sequence);
    if (indexData) *item = ((const Segment *)[indexData bytes])[i];
    else if (pread(file, item, sizeof(*item), indexOffset + (off_t)(i*sizeof(*item))) != sizeof(*item)) return NO;
    return YES;
}

- (double)duration {
    if (!ended) return 0;
    double seconds = 0;
    for (NSUInteger i = 0; i < count; i++) seconds += [self durationAt:sequence+i];
    return seconds;
}

- (long long)sequenceForTime:(double *)seconds {
    double offset = 0;
    long long number = sequence;
    for (NSUInteger i = 1; ended && i < count; i++) {
        double next = offset + [self durationAt:number];
        if (next > *seconds) break;
        offset = next;
        number++;
    }
    *seconds = offset;
    return number;
}

- (double)durationAt:(long long)number {
    Segment item;
    return [self segment:&item at:number] ? item.seconds : 0;
}

- (BOOL)discontinuityAt:(long long)number {
    Segment item;
    return ![self segment:&item at:number] || item.discontinuity;
}

- (NSURL *)URLForSequence:(long long)number {
    Segment item;
    if (![self segment:&item at:number]) return nil;
    char line[MaxLine+1];
    if (pread(file, line, item.length, item.offset) != item.length) return nil;
    line[item.length] = 0;
    NSString *uri = [NSString stringWithUTF8String:line];
    NSURL *url = uri ? [[NSURL URLWithString:uri relativeToURL:base] absoluteURL] : nil;
    if ((![[url scheme] isEqualToString:@"https"] &&
        !([[base scheme] isEqualToString:@"http"] && [[url scheme] isEqualToString:@"http"] &&
          [[[base host] lowercaseString] isEqualToString:[[url host] lowercaseString]])) || ![url host] || [url user] || TLPlaylistFailure([url path]) == TLMP4)
        return nil;
    return url;
}

- (BOOL)storeIndex {
    if (!indexData) return YES;
    indexOffset = lseek(file, 0, SEEK_END);
    if (indexOffset < 0 || write(file, [indexData bytes], [indexData length]) != (ssize_t)[indexData length]) return NO;
    [indexData release];
    indexData = nil;
    return YES;
}

- (BOOL)renderWithAudio:(TLPlaylist *)audio prefix:(NSString *)prefix legacy:(BOOL)legacy {
    return [self renderWithAudio:audio prefix:prefix legacy:legacy extension:"ts"];
}

- (BOOL)renderAudioFormat:(int)format legacy:(BOOL)legacy {
    return [self renderWithAudio:nil prefix:@"a" legacy:legacy extension:format == TLPairPackedAAC ? "aac" : "ts"];
}

- (BOOL)renderWithAudio:(TLPlaylist *)audio prefix:(NSString *)prefix legacy:(BOOL)legacy extension:(const char *)extension {
    if (!indexData || (audio && !audio->indexData && !audio->ended)) return NO;
    long long first = sequence;
    NSUInteger vi = 0, ai = 0, size = count;
    if (audio) {
        if (ended != audio->ended || (ended && count != audio->count)) return NO;
        if (!ended) {
            first = MAX(sequence, audio->sequence);
            if (first-sequence >= (long long)count || first-audio->sequence >= (long long)audio->count) return NO;
            vi = (NSUInteger)(first-sequence);
            ai = (NSUInteger)(first-audio->sequence);
            size = MIN(count-vi, audio->count-ai);
        }
    }
    const Segment *video = (const Segment *)[indexData bytes] + start + vi;
    const Segment *sound = audio && audio->indexData ? (const Segment *)[audio->indexData bytes] + audio->start + ai : NULL;
    double drift = 0;
    int duration = MAX(1, target);
    for (NSUInteger i = 0; i < size; i++) {
        if (audio) {
            Segment stored;
            if (!sound && ![audio segment:&stored at:first+i]) return NO;
            const Segment *track = sound ? &sound[i] : &stored;
            if (video[i].discontinuity != track->discontinuity) return NO;
            if (video[i].discontinuity) drift = 0;
            drift += video[i].seconds - track->seconds;
            if (fabs(drift) > 0.5) return NO;
        }
        duration = MAX(duration, (int)ceil(video[i].seconds));
    }
    NSMutableString *header = [NSMutableString stringWithString:@"#EXTM3U\n"];
    if (!legacy) [header appendString:@"#EXT-X-VERSION:3\n"];
    [header appendFormat:@"#EXT-X-TARGETDURATION:%d\n#EXT-X-MEDIA-SEQUENCE:%lld\n", duration, first];
    if (!legacy && discontinuity) [header appendFormat:@"#EXT-X-DISCONTINUITY-SEQUENCE:%lld\n", discontinuity];
    NSMutableData *data = [NSMutableData dataWithData:[header dataUsingEncoding:NSUTF8StringEncoding]];
    const char *tag = [prefix UTF8String];
    double carry = 0;
    for (NSUInteger i = 0; i < size; i++) {
        char line[256];
        double seconds = video[i].seconds;
        if (legacy) {
            // Preserve the total duration when the legacy player needs integral EXTINF values.
            double rounded = MAX(1.0, floor(seconds + carry + 0.5));
            carry += seconds - rounded;
            seconds = rounded;
        }
        int n = snprintf(line, sizeof(line), "%s#EXTINF:%.*f,\n%s%lld.%s\n",
                         video[i].discontinuity ? "#EXT-X-DISCONTINUITY\n" : "",
                         legacy ? 0 : 3, seconds,
                         tag, first+(long long)i, extension);
        if (n < 0 || n >= (int)sizeof(line)) return NO;
        [data appendBytes:line length:n];
    }
    if (ended) [data appendBytes:"#EXT-X-ENDLIST\n" length:sizeof("#EXT-X-ENDLIST\n")-1];
    if (![self storeIndex]) return NO;
    [body release];
    body = [data retain];
    start += vi;
    sequence = first;
    count = size;
    return YES;
}
@end
