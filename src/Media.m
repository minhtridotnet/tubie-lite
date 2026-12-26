#import "Media.h"
#import "Transport.h"
#include <math.h>
#include <string.h>

@implementation TLStream
@synthesize url, audio, client, agent, format, variant, duration, expires;
@synthesize legacy, needsTrackProbe, backgroundAudio, audioFormat, height, codecs, frameRate;
@synthesize alternatives, videoList, audioList;
- (void)dealloc {
    [url release];
    [audio release];
    [client release];
    [codecs release];
    [agent release];
    [format release];
    [variant release];
    [duration release];
    [alternatives release];
    [videoList release];
    [audioList release];
    [super dealloc];
}
@end

double TLSeekTime(double position, double duration, int seconds) {
    if (!isfinite(position) || position < 0 || !isfinite(duration) || duration <= 0) return -1;
    return MAX(0.0, MIN(duration, position + seconds));
}

NSString *TLProxyKey(NSString *path, NSString *route) {
    if (![route hasSuffix:@"/"] || ![path hasPrefix:route] || [path length] <= [route length]) return nil;
    return [path substringFromIndex:[route length]];
}

NSString *TLSystemName(NSString *version) {
    return [NSString stringWithFormat:@"%@ %@", [version intValue] == 3 ? @"iPhone OS" : @"iOS", version];
}

NSURL *TLThumbnailURL(NSString *videoID) {
    return [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/default.jpg", videoID]];
}

static int audioRank(NSString *name, BOOL original, BOOL standard) {
    NSString *label = [name lowercaseString] ?: @"";
    if ([label rangeOfString:@"dubbed"].location != NSNotFound ||
        [label rangeOfString:@"descriptive"].location != NSNotFound) return 0;
    if (original || [label rangeOfString:@"original"].location != NSNotFound ||
        [label rangeOfString:@"g\u1ed1c"].location != NSNotFound) return 3;
    return standard ? 2 : 1;
}

static BOOL compatible(NSString *codecs, BOOL external) {
    BOOL video = NO, audio = external;
    for (NSString *part in [[codecs lowercaseString] componentsSeparatedByString:@","]) {
        NSString *codec = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([codec hasPrefix:@"avc1.42"] || [codec hasPrefix:@"avc1.4d"]) video = YES;
        else if ([codec isEqualToString:@"mp4a.40.2"] || [codec isEqualToString:@"mp4a.40.5"]) audio = YES;
        else return NO;
    }
    return video && audio;
}

TLPlaybackOutcome TLFinishOutcome(int reason, BOOL error, BOOL ready, BOOL sentMedia, BOOL proxyFailed) {
    // MediaPlayer uses 0 for completion, 1 for failure and 2 for user exit.
    if (reason == 2) return TLDismissed;
    if (error || reason == 1) return TLPlaybackError;
    if (reason == 0) return TLCompleted;
    // The pre-3.2 notification has no finish reason.
    if (ready && sentMedia) return TLCompleted;
    if (proxyFailed || ready) return TLPlaybackError;
    return TLPreloadExit;
}

static BOOL baselineAAC(NSString *codecs) {
    NSString *lower = [codecs lowercaseString];
    return [lower length] && [lower rangeOfString:@"avc1.42"].location != NSNotFound &&
           [lower rangeOfString:@"mp4a.40.2"].location != NSNotFound;
}

NSArray *TLProgressiveCandidates(TLJSON *json, NSString **diagnostic) {
    return TLProgressiveForDevice(json, diagnostic, NO);
}

NSArray *TLProgressiveForDevice(TLJSON *json, NSString **diagnostic, BOOL preferBaseline) {
    int data = [json field:@"streamingData" in:1];
    int formats = [json field:@"formats" in:data];
    NSMutableArray *urls = [NSMutableArray array], *ranks = [NSMutableArray array];
    NSString *reason = @"absent";
    for (int f = [json first:formats]; f; f = [json next:f]) {
        if ([[json string:[json field:@"itag" in:f]] intValue] != 18) continue;
        reason = @"protected";
        if ([json field:@"drmFamilies" in:f] || [json field:@"licenseInfos" in:f] ||
            [json field:@"drmTrackType" in:f] || [[json string:[json field:@"isEncrypted" in:f]] boolValue]) continue;
        NSString *mime = [json string:[json field:@"mimeType" in:f]];
        NSRange marker = [mime rangeOfString:@"codecs="];
        reason = @"incompatible codecs";
        if (![mime hasPrefix:@"video/mp4;"] || marker.location == NSNotFound) continue;
        NSString *codecs = [[mime substringFromIndex:NSMaxRange(marker)] stringByTrimmingCharactersInSet:
                            [NSCharacterSet characterSetWithCharactersInString:@"\" "]];
        if (!compatible(codecs, NO)) continue;
        int width = [[json string:[json field:@"width" in:f]] intValue];
        int height = [[json string:[json field:@"height" in:f]] intValue];
        reason = @"unsupported dimensions or frame rate";
        if ((width > 0 && height > 0 ? MIN(width, height) : height) > 360 ||
            [[json string:[json field:@"fps" in:f]] doubleValue] > 30.1) continue;
        int track = [json field:@"audioTrack" in:f];
        int rank = audioRank([json text:[json field:@"displayName" in:track]],
                             [[json string:[json field:@"audioIsOriginal" in:track]] boolValue],
                             [[json string:[json field:@"audioIsDefault" in:track]] boolValue]);
        reason = @"excluded audio";
        if (!rank) continue;
        // Keep original audio ahead of default tracks, then prefer Baseline within each rank.
        rank = rank * 2 + (preferBaseline && baselineAAC(codecs));
        NSString *link = [json string:[json field:@"url" in:f]];
        reason = [json field:@"signatureCipher" in:f] || [json field:@"cipher" in:f] ? @"cipher only" : @"missing direct URL";
        if (![link hasPrefix:@"https://"]) continue;
        NSURL *url = [NSURL URLWithString:link];
        if (![url host] || [url user]) continue;
        NSUInteger index = 0;
        while (index < [ranks count] && [[ranks objectAtIndex:index] intValue] >= rank) index++;
        [urls insertObject:url atIndex:index];
        [ranks insertObject:[NSNumber numberWithInt:rank] atIndex:index];
    }
    if (diagnostic) *diagnostic = [urls count] ? @"direct" : reason;
    return urls;
}

NSURL *TLProgressive(TLJSON *json) {
    NSArray *urls = TLProgressiveCandidates(json, NULL);
    return [urls count] ? [urls objectAtIndex:0] : nil;
}

NSString *TLMP4ProbeFailure(int status, NSString *range, NSData *prefix) {
    if (status != 200 && status != 206) return @"HTTP failure";
    if (status == 206) {
        if (![range hasPrefix:@"bytes 0-"]) return @"unexpected range";
        NSArray *parts = [[range substringFromIndex:8] componentsSeparatedByString:@"/"];
        if ([parts count] != 2 || [[parts objectAtIndex:0] longLongValue] != (long long)[prefix length]-1)
            return @"unexpected range";
    }
    if ([prefix length] < 12) return @"short response";
    const unsigned char *p = [prefix bytes];
    if (memcmp(p+4, "ftyp", 4)) return @"missing MP4 header";
    return nil;
}

static NSDictionary *attributes(NSString *line) {
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    NSUInteger start = [line rangeOfString:@":"].location + 1;
    BOOL quoted = NO;
    for (NSUInteger i = start; i <= [line length]; i++) {
        unichar c = i == [line length] ? ',' : [line characterAtIndex:i];
        if (c == '"') quoted = !quoted;
        if (quoted || c != ',') continue;
        NSString *pair = [line substringWithRange:NSMakeRange(start, i-start)];
        NSRange equals = [pair rangeOfString:@"="];
        if (equals.location != NSNotFound) {
            NSString *value = [pair substringFromIndex:equals.location+1];
            value = [value stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]];
            [fields setObject:value forKey:[pair substringToIndex:equals.location]];
        }
        start = i+1;
    }
    return fields;
}

static NSURL *resolve(NSString *path, NSURL *base) {
    if (![path length]) return nil;
    NSURL *url = [[NSURL URLWithString:path relativeToURL:base] absoluteURL];
    return [[url scheme] isEqualToString:@"https"] ? url : nil;
}

NSArray *TLVariants(NSString *master, NSURL *base, BOOL legacy) {
    NSMutableArray *variants = [NSMutableArray array];
    NSMutableDictionary *audio = [NSMutableDictionary dictionary];
    NSMutableDictionary *ranks = [NSMutableDictionary dictionary];
    NSArray *lines = [master componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *line in lines) {
        if (![line hasPrefix:@"#EXT-X-MEDIA:"]) continue;
        NSDictionary *a = attributes(line);
        NSString *group = [a objectForKey:@"GROUP-ID"];
        if (!group || ![[a objectForKey:@"TYPE"] isEqualToString:@"AUDIO"]) continue;
        NSString *uri = [a objectForKey:@"URI"];
        NSURL *url = resolve(uri, base);
        if ([uri length] && !url) continue;
        int rank = audioRank([a objectForKey:@"NAME"], NO, [[a objectForKey:@"DEFAULT"] isEqualToString:@"YES"]);
        if (rank > [[ranks objectForKey:group] intValue]) {
            if (url) [audio setObject:url forKey:group];
            else [audio removeObjectForKey:group];
            [ranks setObject:[NSNumber numberWithInt:rank] forKey:group];
        }
    }
    NSString *info = nil;
    for (NSString *line in lines) {
        if ([line hasPrefix:@"#EXT-X-STREAM-INF:"]) {
            info = line;
            continue;
        }
        if (!info || ![line length] || [line hasPrefix:@"#"]) continue;
        NSDictionary *a = attributes(info);
        info = nil;
        NSString *group = [a objectForKey:@"AUDIO"];
        NSURL *sound = group ? [audio objectForKey:group] : nil;
        if (group && ![ranks objectForKey:group]) continue;
        NSString *codecs = [a objectForKey:@"CODECS"];
        NSArray *dimensions = [[a objectForKey:@"RESOLUTION"] componentsSeparatedByString:@"x"];
        BOOL probe = legacy && !sound && !compatible(codecs, NO);
        if ([dimensions count] != 2) continue;
        if (!compatible(codecs, sound != nil || probe) && !(legacy && ![codecs length])) continue;
        int height = MIN([[dimensions objectAtIndex:0] intValue], [[dimensions objectAtIndex:1] intValue]);
        if (height < 144 || height > 360 || [[a objectForKey:@"FRAME-RATE"] doubleValue] > 30.1) continue;
        NSURL *url = resolve(line, base);
        if (!url) continue;
        TLStream *stream = [[[TLStream alloc] init] autorelease];
        stream.url = url;
        stream.audio = sound;
        stream.legacy = legacy;
        stream.needsTrackProbe = probe;
        stream.height = height;
        stream.codecs = codecs;
        stream.frameRate = [[a objectForKey:@"FRAME-RATE"] doubleValue];
        stream.format = [NSString stringWithFormat:@"HLS MPEG-TS %dp", height];
        stream.variant = [NSString stringWithFormat:@"#EXT-X-STREAM-INF:BANDWIDTH=%d,RESOLUTION=%@,CODECS=\"%@\"%@",
                          MAX(1, [[a objectForKey:@"BANDWIDTH"] intValue]), [a objectForKey:@"RESOLUTION"],
                          codecs ?: @"", sound ? @",AUDIO=\"audio\"" : @""];
        int score = (group ? [[ranks objectForKey:group] intValue] : 1) * 1000 + height;
        if (legacy && sound) score -= 5000;
        NSUInteger index = 0;
        while (index < [variants count] && [[[variants objectAtIndex:index] objectForKey:@"score"] intValue] >= score) index++;
        [variants insertObject:[NSDictionary dictionaryWithObjectsAndKeys:stream, @"stream",
                              [NSNumber numberWithInt:score], @"score", nil] atIndex:index];
    }
    return [variants valueForKey:@"stream"];
}

NSArray *TLPreferBaseline(NSArray *variants) {
    NSMutableArray *preferred = [NSMutableArray array];
    NSMutableArray *fallback = [NSMutableArray array];
    for (TLStream *candidate in variants) {
        if (baselineAAC(candidate.codecs)) [preferred addObject:candidate];
        else [fallback addObject:candidate];
    }
    [preferred addObjectsFromArray:fallback];
    return preferred;
}

NSArray *TLLowerVariants(TLStream *selected) {
    NSMutableArray *lower = [NSMutableArray array];
    for (TLStream *candidate in selected.alternatives) {
        if (candidate.height < 144 || candidate.height >= selected.height) continue;
        BOOL sameClient = [candidate.client isEqualToString:selected.client];
        NSUInteger index = 0;
        for (TLStream *other in lower) {
            if (other.height < candidate.height) break;
            if (other.height == candidate.height && sameClient && ![other.client isEqualToString:selected.client]) break;
            index++;
        }
        [lower insertObject:candidate atIndex:index];
    }
    return lower;
}

int TLTransportTracks(const unsigned char *bytes, NSUInteger length) {
    return TLInspectTracks(bytes, length);
}

BOOL TLValidRange(NSString *range) {
    if (![range hasPrefix:@"bytes="] || [range length] > 48) return NO;
    NSArray *parts = [[range substringFromIndex:6] componentsSeparatedByString:@"-"];
    if ([parts count] != 2 || [range length] <= 7) return NO;
    for (NSString *part in parts)
        if ([part length] > 18 || [part rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location != NSNotFound) return NO;
    NSString *start = [parts objectAtIndex:0], *end = [parts objectAtIndex:1];
    return ![end length] || ([start length] ? [start longLongValue] <= [end longLongValue] : [end longLongValue] > 0);
}

BOOL TLRange(NSString *range, long long total, long long *start, long long *length) {
    if (!TLValidRange(range) || total <= 0) return NO;
    NSArray *parts = [[range substringFromIndex:6] componentsSeparatedByString:@"-"];
    NSString *left = [parts objectAtIndex:0], *right = [parts objectAtIndex:1];
    *start = [left length] ? [left longLongValue] : MAX(0LL, total - [right longLongValue]);
    if (*start >= total) return NO;
    long long end = [left length] && [right length] ? MIN(total-1, [right longLongValue]) : total-1;
    *length = end - *start + 1;
    return YES;
}

NSString *TLSegmentHeaders(long long total, NSString *range, long long *start, long long *length) {
    *start = 0;
    *length = total;
    NSString *status = @"200 OK", *contentRange = @"";
    if (range) {
        if (!TLRange(range, total, start, length)) {
            *length = 0;
            return [NSString stringWithFormat:@"HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */%lld\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", total];
        }
        status = @"206 Partial Content";
        contentRange = [NSString stringWithFormat:@"Content-Range: bytes %lld-%lld/%lld\r\n",
                        *start, *start + *length - 1, total];
    }
    return [NSString stringWithFormat:@"HTTP/1.1 %@\r\nConnection: close\r\nContent-Type: video/MP2T\r\nAccept-Ranges: bytes\r\n%@Content-Length: %lld\r\n\r\n",
            status, contentRange, *length];
}

NSData *TLPlaylistResponse(NSData *body, NSString *range, BOOL head) {
    long long total = [body length], start = 0, length = total;
    NSString *status = @"200 OK", *contentRange = @"";
    if (range) {
        if (TLRange(range, total, &start, &length)) {
            status = @"206 Partial Content";
            contentRange = [NSString stringWithFormat:@"Content-Range: bytes %lld-%lld/%lld\r\n", start, start+length-1, total];
        } else {
            status = @"416 Range Not Satisfiable";
            contentRange = [NSString stringWithFormat:@"Content-Range: bytes */%lld\r\n", total];
            length = 0;
        }
    }
    NSString *headers = [NSString stringWithFormat:@"HTTP/1.1 %@\r\nContent-Type: application/vnd.apple.mpegurl\r\nAccept-Ranges: bytes\r\n%@Content-Length: %lld\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n", status, contentRange, length];
    NSMutableData *response = [NSMutableData dataWithData:[headers dataUsingEncoding:NSUTF8StringEncoding]];
    if (!head && length) [response appendBytes:(const unsigned char *)[body bytes]+start length:(NSUInteger)length];
    return response;
}
