#import "Media.h"
#include <math.h>

@implementation TLStream
@synthesize url, audio, client, agent, format, variant, expires;
@synthesize legacy, needsTrackProbe;
@synthesize alternatives, initialPlaylist, initialSegments;
- (void)dealloc {
    [url release];
    [audio release];
    [client release];
    [agent release];
    [format release];
    [variant release];
    [alternatives release];
    [initialPlaylist release];
    [initialSegments release];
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

NSURL *TLProgressive(TLJSON *json) {
    int data = [json field:@"streamingData" in:1];
    int formats = [json field:@"formats" in:data];
    int best = 0;
    NSURL *result = nil;
    for (int f = [json first:formats]; f; f = [json next:f]) {
        if ([[json string:[json field:@"itag" in:f]] intValue] != 18 ||
            [json field:@"drmFamilies" in:f] || [json field:@"licenseInfos" in:f] ||
            [[json string:[json field:@"isEncrypted" in:f]] boolValue]) continue;
        NSString *mime = [json string:[json field:@"mimeType" in:f]];
        if (![mime hasPrefix:@"video/mp4"]) continue;
        NSRange marker = [mime rangeOfString:@"codecs="];
        if (marker.location == NSNotFound) continue;
        NSString *codecs = [[mime substringFromIndex:NSMaxRange(marker)] stringByTrimmingCharactersInSet:
                            [NSCharacterSet characterSetWithCharactersInString:@"\""]];
        if (!compatible(codecs, NO)) continue;
        int track = [json field:@"audioTrack" in:f];
        int rank = audioRank([json text:[json field:@"displayName" in:track]],
                             [[json string:[json field:@"audioIsOriginal" in:track]] boolValue],
                             [[json string:[json field:@"audioIsDefault" in:track]] boolValue]);
        NSString *link = [json string:[json field:@"url" in:f]];
        if (rank > best && [link hasPrefix:@"https://"]) {
            result = [NSURL URLWithString:link];
            if (result) best = rank;
        }
    }
    return result;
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

// Inspect complete program map sections in the initial transport packets.
int TLTransportTracks(const unsigned char *bytes, NSUInteger length) {
    for (NSUInteger offset = 0; offset + 188 <= length; offset += 188) {
        const unsigned char *packet = bytes + offset;
        if (packet[0] != 0x47 || !(packet[1] & 0x40) || !(packet[3] & 0x10)) continue;
        unsigned pos = 4;
        if (packet[3] & 0x20) pos += 1 + packet[4];
        if (pos >= 188) continue;
        pos += 1 + packet[pos];
        if (pos + 12 > 188 || packet[pos] != 2 || !(packet[pos+1] & 0x80)) continue;
        unsigned size = ((packet[pos+1] & 15) << 8) | packet[pos+2];
        if (size < 13 || pos + 3 + size > 188) continue;
        unsigned end = pos + 3 + size - 4;
        pos += 12 + ((packet[pos+10] & 15) << 8) + packet[pos+11];
        int tracks = 0;
        while (pos + 5 <= end) {
            if (packet[pos] == 0x1b) tracks |= TLTrackH264;
            if (packet[pos] == 0x0f || packet[pos] == 0x11) tracks |= TLTrackAAC;
            pos += 5 + ((packet[pos+3] & 15) << 8) + packet[pos+4];
        }
        if (pos == end && tracks) return tracks;
    }
    return 0;
}

NSString *TLRewrite(NSString *text, NSURL *base, NSString *prefix, NSMutableDictionary *segments, BOOL legacy) {
    if (![text hasPrefix:@"#EXTM3U"]) return nil;
    NSArray *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray *entries = [NSMutableArray array];
    NSMutableString *header = [NSMutableString stringWithString:@"#EXTM3U\n"];
    NSMutableString *tags = [NSMutableString string];
    long long sequence = 0, discontinuity = 0;
    int target = 0;
    BOOL ended = NO;
    for (NSString *line in lines) {
        if (![line length] || [line isEqualToString:@"#EXTM3U"]) continue;
        if ([line hasPrefix:@"#EXT-X-MAP"] || [line hasPrefix:@"#EXT-X-KEY"] ||
            [line hasPrefix:@"#EXT-X-BYTERANGE"] || [line hasPrefix:@"#EXT-X-STREAM-INF"] ||
            [line hasPrefix:@"#EXT-X-PART"] || [line hasPrefix:@"#EXT-X-SKIP"]) return nil;
        if ([line hasPrefix:@"#EXT-X-MEDIA-SEQUENCE:"]) sequence = [[line substringFromIndex:22] longLongValue];
        else if ([line hasPrefix:@"#EXT-X-DISCONTINUITY-SEQUENCE:"]) discontinuity = [[line substringFromIndex:30] longLongValue];
        else if ([line isEqualToString:@"#EXT-X-ENDLIST"]) ended = YES;
        else if (legacy && [line hasPrefix:@"#EXT-X-TARGETDURATION:"])
            target = MAX(target, [[line substringFromIndex:22] intValue]);
        else if (legacy && [line hasPrefix:@"#EXTINF:"]) {
            double seconds = [[line substringFromIndex:8] doubleValue];
            if (!isfinite(seconds) || seconds <= 0 || seconds > 86400) return nil;
            int duration = MAX(1, (int)floor(seconds + 0.5));
            target = MAX(target, duration);
            [tags appendFormat:@"#EXTINF:%d,\n", duration];
        } else if (legacy && ![line isEqualToString:@"#EXT-X-DISCONTINUITY"] && [line hasPrefix:@"#"]) continue;
        else if ([line hasPrefix:@"#EXT-X-TARGETDURATION:"] || [line hasPrefix:@"#EXT-X-VERSION:"] ||
                 [line hasPrefix:@"#EXT-X-PLAYLIST-TYPE:"]) [header appendFormat:@"%@\n", line];
        else if ([line hasPrefix:@"#EXTINF:"] || [line hasPrefix:@"#EXT-X-PROGRAM-DATE-TIME:"] ||
                 [line isEqualToString:@"#EXT-X-DISCONTINUITY"]) [tags appendFormat:@"%@\n", line];
        else if (![line hasPrefix:@"#"]) {
            NSURL *url = resolve(line, base);
            NSString *path = [[url path] lowercaseString];
            if (!url || [path rangeOfString:@".m4s"].location != NSNotFound || [path hasSuffix:@".mp4"] ||
                [path hasSuffix:@".m4a"] || [path rangeOfString:@"/mime/audio%2fmp4"].location != NSNotFound ||
                [path rangeOfString:@"/mime/audio/mp4"].location != NSNotFound ||
                [path rangeOfString:@"/mime/video%2fmp4"].location != NSNotFound ||
                [path rangeOfString:@"/mime/video/mp4"].location != NSNotFound ||
                [tags rangeOfString:@"#EXTINF:"].location == NSNotFound) return nil;
            [entries addObject:[NSArray arrayWithObjects:[[tags copy] autorelease], url, nil]];
            [tags setString:@""];
        }
    }
    if (![entries count] || sequence < 0 || sequence > 0x7fffffffffffffffLL - (long long)[entries count] ||
        discontinuity < 0 || discontinuity > 0x7fffffffffffffffLL - (long long)[entries count]) return nil;
    NSUInteger skip = !ended && [entries count] > 8 ? [entries count]-8 : 0;
    for (NSUInteger i = 0; i < skip; i++) {
        NSString *entry = [[entries objectAtIndex:i] objectAtIndex:0];
        if ([entry rangeOfString:@"#EXT-X-DISCONTINUITY\n"].location != NSNotFound) discontinuity++;
    }
    if (legacy) [header appendFormat:@"#EXT-X-TARGETDURATION:%d\n", target];
    [header appendFormat:@"#EXT-X-MEDIA-SEQUENCE:%lld\n", sequence + (long long)skip];
    if (!legacy && discontinuity) [header appendFormat:@"#EXT-X-DISCONTINUITY-SEQUENCE:%lld\n", discontinuity];
    for (NSUInteger i = skip; i < [entries count]; i++) {
        NSArray *entry = [entries objectAtIndex:i];
        NSString *key = [NSString stringWithFormat:@"%@%lld.ts", prefix, sequence + (long long)i];
        [segments setObject:[entry objectAtIndex:1] forKey:key];
        [header appendFormat:@"%@%@\n", [entry objectAtIndex:0], key];
    }
    if (ended) [header appendString:@"#EXT-X-ENDLIST\n"];
    return header;
}

// Keep fractional durations for alignment. Only round when writing the legacy playlist.
static NSArray *timeline(NSString *playlist, NSURL *base, NSMutableDictionary *urls, BOOL *ended) {
    NSString *text = TLRewrite(playlist, base, @"", urls, NO);
    if (!text) return nil;
    *ended = [text hasSuffix:@"#EXT-X-ENDLIST\n"];
    NSMutableArray *entries = [NSMutableArray array];
    double duration = 0;
    BOOL discontinuity = NO;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"#EXTINF:"]) duration = [[line substringFromIndex:8] doubleValue];
        if ([line isEqualToString:@"#EXT-X-DISCONTINUITY"]) discontinuity = YES;
        if (![line hasSuffix:@".ts"]) continue;
        if (!isfinite(duration) || duration <= 0 || duration > 86400) return nil;
        [entries addObject:[NSArray arrayWithObjects:line, [NSNumber numberWithDouble:duration],
                            [NSNumber numberWithBool:discontinuity], nil]];
        duration = 0;
        discontinuity = NO;
    }
    return entries;
}

NSString *TLPairPlaylist(NSString *video, NSURL *videoBase, NSString *audio, NSURL *audioBase,
                         NSString *prefix, NSMutableDictionary *segments) {
    BOOL videoEnd = NO, audioEnd = NO;
    NSMutableDictionary *videoURLs = [NSMutableDictionary dictionary], *audioURLs = [NSMutableDictionary dictionary];
    NSArray *v = timeline(video, videoBase, videoURLs, &videoEnd);
    NSArray *a = timeline(audio, audioBase, audioURLs, &audioEnd);
    if (![v count] || ![a count] || videoEnd != audioEnd) return nil;
    long long firstV = [[[v objectAtIndex:0] objectAtIndex:0] longLongValue];
    long long firstA = [[[a objectAtIndex:0] objectAtIndex:0] longLongValue];
    long long start = MAX(firstV, firstA);
    if (videoEnd && [v count] != [a count]) return nil;
    if (!videoEnd && (start-firstV >= (long long)[v count] || start-firstA >= (long long)[a count])) return nil;
    NSUInteger vi = videoEnd ? 0 : (NSUInteger)(start-firstV);
    NSUInteger ai = videoEnd ? 0 : (NSUInteger)(start-firstA);
    NSUInteger count = MIN([v count]-vi, [a count]-ai);
    NSMutableString *body = [NSMutableString string];
    int target = 1;
    double drift = 0;
    for (NSUInteger i = 0; i < count; i++) {
        NSArray *left = [v objectAtIndex:vi+i], *right = [a objectAtIndex:ai+i];
        double duration = [[left objectAtIndex:1] doubleValue];
        if (![[left objectAtIndex:2] isEqual:[right objectAtIndex:2]]) return nil;
        if ([[left objectAtIndex:2] boolValue]) {
            [body appendString:@"#EXT-X-DISCONTINUITY\n"];
            drift = 0;
        }
        drift += duration - [[right objectAtIndex:1] doubleValue];
        if (fabs(drift) > 0.5) return nil;
        int seconds = MAX(1, (int)floor(duration+0.5));
        target = MAX(target, seconds);
        NSString *key = [prefix stringByAppendingString:[left objectAtIndex:0]];
        [segments setObject:[NSArray arrayWithObjects:[videoURLs objectForKey:[left objectAtIndex:0]],
                            [audioURLs objectForKey:[right objectAtIndex:0]], nil] forKey:key];
        [body appendFormat:@"#EXTINF:%d,\n%@\n", seconds, key];
    }
    return [NSString stringWithFormat:@"#EXTM3U\n#EXT-X-TARGETDURATION:%d\n#EXT-X-MEDIA-SEQUENCE:%lld\n%@%@",
            target, videoEnd ? firstV : start, body, videoEnd ? @"#EXT-X-ENDLIST\n" : @""];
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
