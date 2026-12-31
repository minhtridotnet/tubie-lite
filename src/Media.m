#import "Media.h"
#import "Transport.h"
#import "Diagnostics.h"
#import "YouTube.h"
#include <math.h>
#include <string.h>
#include <sys/sysctl.h>

@implementation TLStream
@synthesize tier, baselineOnly, videoSettings, profile;
@synthesize url, audio, client, agent, format, variant, duration, expires, seconds, directAudio;
@synthesize legacy, needsTrackProbe, backgroundAudio, audioFormat, height, codecs, frameRate;
@synthesize alternatives, videoList, audioList;
@synthesize inspect, strictProfile, suspect, bandwidth, resolution, rendition, requestedHeight;
- (void)dealloc {
    [videoSettings release];
    [url release];
    [audio release];
    [client release];
    [codecs release];
    [resolution release];
    [rendition release];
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

NSArray *TLClientOrder(NSArray *saved, BOOL live) {
    NSArray *standard = live ?
        [NSArray arrayWithObjects:@"ANDROID", @"VISIONOS", @"IOS_PRODUCER", @"WEB_EMBEDDED_PLAYER", @"IOS", nil] :
        [NSArray arrayWithObjects:@"VISIONOS", @"IOS_PRODUCER", @"WEB_EMBEDDED_PLAYER", @"IOS", @"ANDROID", @"TubeRepair", nil];
    NSMutableArray *order = [NSMutableArray array];
    for (id name in saved)
        if ([standard containsObject:name] && ![order containsObject:name]) [order addObject:name];
    for (NSString *name in standard)
        if (![order containsObject:name]) [order addObject:name];
    return order;
}

NSArray *TLPlaybackOrder(NSArray *saved, BOOL live, BOOL configured, BOOL preferRepair) {
    NSMutableArray *order = [NSMutableArray arrayWithArray:TLClientOrder(saved, live)];
    if (!configured || preferRepair) [order removeObject:@"TubeRepair"];
    if (configured && preferRepair && !live) [order insertObject:@"TubeRepair" atIndex:0];
    return order;
}

BOOL TLDefaultPreferRepair(BOOL armv6, NSString *version) {
    if (!armv6) return NO;
    NSArray *parts = [version componentsSeparatedByString:@"."];
    int major = [version intValue];
    if (major == 3) return YES;
    if (major != 4) return NO;
    int minor = [parts count] > 1 ? [[parts objectAtIndex:1] intValue] : 0;
    int patch = [parts count] > 2 ? [[parts objectAtIndex:2] intValue] : 0;
    return minor < 2 || (minor == 2 && patch <= 1);
}

BOOL TLBaselineOnly(void) {
    return TLArmv6() && [[NSUserDefaults standardUserDefaults] boolForKey:@"BaselineOnly"];
}

NSDictionary *TLVideoSettings(void) {
    NSUserDefaults *settings = [NSUserDefaults standardUserDefaults];
    NSString *server = [settings stringForKey:@"TubeRepairURL"] ?: @"";
    NSArray *uploads = TLPlaybackOrder([settings arrayForKey:@"UploadClients"], NO, [server length] > 0,
                                      [settings boolForKey:@"PreferTubeRepair"]);
    NSArray *live = TLClientOrder([settings arrayForKey:@"LiveClients"], YES);
    return [NSDictionary dictionaryWithObjectsAndKeys:uploads, @"uploads", live, @"live", server, @"server",
            [NSNumber numberWithBool:TLBaselineOnly()], @"baseline", nil];
}

TLVideoKind TLVideoType(NSDictionary *video) {
    NSString *duration = [video objectForKey:@"duration"];
    if ([duration isEqualToString:@"Live"] || [[video objectForKey:@"recording"] boolValue]) return TLVideoLive;
    return [duration length] && [duration rangeOfString:@":"].location != NSNotFound ? TLVideoUpload : TLVideoUnknown;
}

TLVideoKind TLUpdateVideoType(TLVideoKind kind, TLJSON *json) {
    if (kind == TLVideoLive || TLIsLiveRecording(json, NO)) return TLVideoLive;
    int details = [json field:@"videoDetails" in:1];
    if ([[json string:[json field:@"lengthSeconds" in:details]] intValue] > 0) return TLVideoUpload;
    return kind;
}

BOOL TLCanUseRepair(TLVideoRoute route) {
    return route.kind == TLVideoUpload && !route.repairTried;
}

TLPlayerAccess TLUpdatePlayerAccess(TLPlayerAccess previous, NSString *status, BOOL hasStreams) {
    // Any playable response takes precedence over a different client's login prompt.
    if (hasStreams || [status isEqualToString:@"OK"]) return TLAccessAllowed;
    if (previous == TLAccessUnknown && [status isEqualToString:@"LOGIN_REQUIRED"])
        return TLAccessNeedsVerification;
    return previous;
}

BOOL TLIsLiveRecording(TLJSON *json, BOOL hint) {
    int details = [json field:@"videoDetails" in:1];
    int micro = [json field:@"playerMicroformatRenderer" in:[json field:@"microformat" in:1]];
    if ([json field:@"liveBroadcastDetails" in:micro] ||
        [[json string:[json field:@"isLive" in:details]] boolValue]) return YES;
    NSString *live = [json string:[json field:@"isLiveContent" in:details]];
    return live ? [live boolValue] : hint;
}

NSString *TLHardwareModel(void) {
    char machine[64] = {0};
    size_t length = sizeof(machine)-1;
    if (sysctlbyname("hw.machine", machine, &length, NULL, 0)) return @"";
    return [NSString stringWithUTF8String:machine];
}

TLVideoTier TLDeviceTier(NSString *model) {
    NSArray *parts = [model componentsSeparatedByString:@","];
    if ([parts count] != 2) return TLStandard;
    NSString *family = [parts objectAtIndex:0];
    int first = 0;
    if ([family hasPrefix:@"iPhone"]) first = 3;
    else if ([family hasPrefix:@"iPad"]) first = 1;
    else if ([family hasPrefix:@"iPod"]) first = 4;
    else return TLStandard;
    NSString *generation = [family substringFromIndex:[family hasPrefix:@"iPhone"] ? 6 : 4];
    NSCharacterSet *invalid = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    if ([generation rangeOfCharacterFromSet:invalid].location != NSNotFound ||
        [[parts lastObject] rangeOfCharacterFromSet:invalid].location != NSNotFound ||
        [[parts lastObject] intValue] <= 0) return TLStandard;
    int value = [generation intValue];
    if (value < first) return TLStandard;
    return value == first ? TLMainHD : TLHighHD;
}

TLVideoTier TLHardwareTier(void) {
    static int device = -1;
    if (device < 0) device = TLArmv6() ? TLStandard : TLDeviceTier(TLHardwareModel());
    return (TLVideoTier)device;
}

TLVideoTier TLQualityTier(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"HDPlayback"] ? TLHardwareTier() : TLStandard;
}

int TLResolution(void) {
    int height = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"Resolution"];
    if (height == 144 || height == 240 || height == 360) return height;
    return TLQualityTier() && (height == 480 || height == 720) ? height : 0;
}

BOOL TLArmv6(void) {
#if defined(__ARM_ARCH) && __ARM_ARCH == 6
    return YES;
#else
    return NO;
#endif
}

NSUInteger TLGridRows(NSUInteger count, NSUInteger columns) {
    return columns ? count / columns + (count % columns != 0) : 0;
}

NSURL *TLPosterURL(NSString *videoID, BOOL pad) {
    return [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/%@.jpg",
                                 videoID, pad ? @"sddefault" : @"mqdefault"]];
}

NSString *TLRepairTemplate(NSString *pattern) {
    NSString *value = [pattern stringByReplacingOccurrencesOfString:@"{id}" withString:@"%id%"];
    return [value stringByReplacingOccurrencesOfString:@"{height}" withString:@"%height%"];
}

BOOL TLRepairRedirect(NSURL *from, NSURL *to) {
    if ([[to scheme] isEqualToString:@"https"]) return YES;
    return [[from scheme] isEqualToString:@"http"] && [[to scheme] isEqualToString:@"http"] &&
           [[[from host] lowercaseString] isEqualToString:[[to host] lowercaseString]];
}

NSURL *TLTubeRepairURL(NSString *pattern, NSString *videoID, int height) {
    pattern = TLRepairTemplate(pattern);
    BOOL secure = [pattern hasPrefix:@"https://"];
    if ((!secure && ![pattern hasPrefix:@"http://"]) || [pattern length] > 2048 || !TLVideoID(videoID) ||
        [pattern rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound)
        return nil;
    if ([pattern rangeOfString:@"%id%"].location == NSNotFound) {
        if ([pattern length] == (secure ? 8 : 7)) return nil;
        if ([pattern rangeOfString:@"?"].location != NSNotFound || [pattern rangeOfString:@"%"].location != NSNotFound)
            return nil;
        pattern = [pattern stringByAppendingString:[pattern hasSuffix:@"/"] ? @"getvideo/%id%" : @"/getvideo/%id%"];
    }
    NSUInteger start = secure ? 8 : 7;
    NSRange path = [pattern rangeOfString:@"/" options:0 range:NSMakeRange(start, [pattern length]-start)];
    if (path.location == NSNotFound || [[pattern substringToIndex:path.location] rangeOfString:@"%"].location != NSNotFound)
        return nil;
    NSString *value = [pattern stringByReplacingOccurrencesOfString:@"%id%" withString:videoID];
    value = [value stringByReplacingOccurrencesOfString:@"%height%" withString:
             height ? [NSString stringWithFormat:@"%d", height] : @"auto"];
    if ([value rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"{}#\\"]].location != NSNotFound)
        return nil;
    NSURL *url = [NSURL URLWithString:value];
    if (![[url host] length] || [url user] || [url password] || ([url port] && [[url port] intValue] != (secure ? 443 : 80)) ||
        ![[url path] length]) return nil;
    return url;
}

int TLRepairFormat(NSData *prefix) {
    const unsigned char *p = [prefix bytes];
    if ([prefix length] >= 8 && !memcmp(p, "#EXTM3U", 7) && (p[7] == '\r' || p[7] == '\n')) {
        NSString *text = [[[NSString alloc] initWithData:prefix encoding:NSISOLatin1StringEncoding] autorelease];
        if ([text rangeOfString:@"#EXTINF:"].location != NSNotFound ||
            [text rangeOfString:@"#EXT-X-TARGETDURATION:"].location != NSNotFound) return TLMediaHLS;
        return TLMasterHLS;
    }
    if ([prefix length] >= 12 && !memcmp(p+4, "ftyp", 4)) return TLDirectMP4;
    return 0;
}

static NSMutableDictionary *rejections;
static NSString *rejectionKey(NSString *videoID, TLStream *stream) {
    if (!stream || ![[NSUserDefaults standardUserDefaults] boolForKey:@"SkipFailedStreams"]) return nil;
    return [NSString stringWithFormat:@"%@|%@|%@", videoID, stream.client, stream.rendition ?: stream.format];
}

int TLStreamRejection(NSString *videoID, TLStream *stream) {
    NSString *key = rejectionKey(videoID, stream);
    if (!key) return 0;
    @synchronized([TLStream class]) {
        return [[rejections objectForKey:key] intValue];
    }
}

void TLRejectStream(NSString *videoID, TLStream *stream, int reason) {
    NSString *key = rejectionKey(videoID, stream);
    if (!key) return;
    @synchronized([TLStream class]) {
        if (!rejections) rejections = [[NSMutableDictionary alloc] init];
        [rejections setObject:[NSNumber numberWithInt:reason] forKey:key];
    }
}

NSString *TLProfileName(int profile) {
    if (profile == 66) return @"Baseline";
    if (profile == 77) return @"Main";
    if (profile == 100) return @"High";
    return profile ? [NSString stringWithFormat:@"%d", profile] : @"Unknown";
}

static int declaredProfile(NSString *codecs) {
    for (NSString *part in [[codecs lowercaseString] componentsSeparatedByString:@","]) {
        NSString *codec = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([codec hasPrefix:@"avc1.42"]) return 66;
        if ([codec hasPrefix:@"avc1.4d"]) return 77;
        if ([codec hasPrefix:@"avc1.64"]) return 100;
    }
    return 0;
}

int TLApplyVideoInfo(TLStream *stream, TLVideoInfo *info, int status) {
    TLLog(@"H264 client=%@ profile_idc=%d constraints=0x%02x level_idc=%d size=%dx%d CABAC=%d weighted_pred_flag=%d weighted_bipred_idc=%d groups=%d interlaced=%d",
          stream.client, info->profile, info->flags, info->level, info->width, info->height,
          info->cabac, info->weightedPred, info->weightedBipred, info->groups, info->interlaced);
    stream.profile = info->profile;
    if (!stream.profile && status == TLNoParameters) stream.profile = declaredProfile(stream.codecs);
    if (stream.baselineOnly && (status > 0 || status == TLBadProfile || status == TLNoParameters)) {
        if (!stream.profile) return TLUnverifiedProfile;
        if (stream.profile == 77 || stream.profile == 100) return TLFilteredProfile;
        if (stream.profile != 66) return TLBadProfile;
    }
    // A missing SPS/PPS in a bounded TS sample is inconclusive, especially for a live window.
    if (stream.strictProfile && ((stream.variant && status == TLNoParameters) ||
        (status == TLBadProfile && (info->profile == 66 || info->profile == 77)))) {
        stream.suspect = YES;
        if (!info->width || !info->height) return stream.height && stream.variant ? 1 : status;
        status = 1;
    }
    if (status < 0) return status;
    int height = MIN(info->width, info->height);
    BOOL hd = stream.tier != TLStandard;
    if (info->profile == 100 && stream.tier != TLHighHD) return TLBadProfile;
    if (hd && (info->level > (stream.tier == TLMainHD ? 31 : 41) || info->interlaced)) return TLBadProfile;
    if (info->fps > 30 || stream.frameRate > 30) return TLQualityUnavailable;
    if (info->fps > 0) stream.frameRate = info->fps;
    if (height > 480 && stream.frameRate <= 0) return TLQualityUnavailable;
    if (height < 144 || height > (hd ? 720 : 360) || MAX(info->width, info->height) > (hd ? 1280 : 640) ||
        (stream.requestedHeight && stream.requestedHeight != height)) return TLQualityUnavailable;
    if (stream.height && stream.height != height) {
        if (!stream.strictProfile) return TLBadVideo;
        stream.suspect = YES;
        if (stream.variant) stream.format = [NSString stringWithFormat:@"HLS MPEG-TS %dp", height];
        else return TLBadVideo;
    }
    stream.height = height;
    stream.resolution = [NSString stringWithFormat:@"%dx%d", info->width, info->height];
    if (!stream.codecs) stream.codecs = [NSString stringWithFormat:@"avc1.%02x%02x%02x",
                                         info->profile, info->flags, info->level];
    return status;
}

double TLPlaybackTime(double sample, double previous, double pending) {
    if (isfinite(pending) && pending >= 0) return pending;
    if (isfinite(sample) && sample > 0) return sample;
    return isfinite(previous) && previous > 0 ? previous : 0;
}

BOOL TLHandoffClockReady(double sample, double target, double elapsed) {
    if (!isfinite(sample) || sample <= 0) return NO;
    // The player may still report a pre-seek sample. Allow time for the seek
    // to settle, then trust the native clock even if it snapped to a keyframe.
    return elapsed >= 2 || (sample >= target-1 && sample <= target+elapsed+1);
}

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

BOOL TLRetryOnDevice(TLVideoRoute route, TLPlaybackOutcome outcome, BOOL alreadyRetried) {
    return route.repairFirst && route.repairTried && !alreadyRetried &&
           (outcome == TLPlaybackError || outcome == TLNetworkError);
}

BOOL TLTryRepair(TLPlaybackOutcome outcome, BOOL armv6, BOOL tried, BOOL configured) {
    return outcome == TLPlaybackError && armv6 && !tried && configured;
}

BOOL TLCacheFits(int used, int length) {
    return used >= 0 && length > 0 && length <= 24*1024*1024-used;
}

BOOL TLPreloadAudio(int system, double seconds, BOOL live) {
    return system >= 4 && !live && seconds > 0 && seconds <= 900;
}

NSArray *TLDirectAudio(TLJSON *json) {
    NSMutableArray *tracks = [NSMutableArray array], *scores = [NSMutableArray array];
    int formats = [json field:@"adaptiveFormats" in:[json field:@"streamingData" in:1]];
    for (int f = [json first:formats]; f; f = [json next:f]) {
        NSString *mime = [json string:[json field:@"mimeType" in:f]];
        BOOL lc = [mime isEqualToString:@"audio/mp4; codecs=\"mp4a.40.2\""];
        if (!lc && ![mime isEqualToString:@"audio/mp4; codecs=\"mp4a.40.5\""]) continue;
        if ([json field:@"drmFamilies" in:f] || [json field:@"licenseInfos" in:f] ||
            [json field:@"drmTrackType" in:f] || [[json string:[json field:@"isEncrypted" in:f]] boolValue]) continue;
        int track = [json field:@"audioTrack" in:f];
        int rank = audioRank([json text:[json field:@"displayName" in:track]],
                             [[json string:[json field:@"audioIsOriginal" in:track]] boolValue],
                             [[json string:[json field:@"audioIsDefault" in:track]] boolValue]);
        if (!rank) continue;
        NSString *link = [json string:[json field:@"url" in:f]];
        NSURL *url = [link hasPrefix:@"https://"] ? [NSURL URLWithString:link] : nil;
        if (![[url host] length] || [url user] || [url port]) continue;
        int bitrate = [[json string:[json field:@"bitrate" in:f]] intValue];
        if (!bitrate) bitrate = [[json string:[json field:@"averageBitrate" in:f]] intValue];
        int tier = lc && bitrate >= 120000 && bitrate <= 165000 ? 3 : bitrate >= 96000 ? 2 : 1;
        int score = rank*1000000 + tier*200000 + MIN(160000, MAX(0, bitrate));
        NSUInteger index = 0;
        while (index < [scores count] && [[scores objectAtIndex:index] intValue] >= score) index++;
        TLStream *candidate = [[[TLStream alloc] init] autorelease];
        candidate.url = url;
        candidate.directAudio = candidate.inspect = YES;
        candidate.bandwidth = bitrate;
        candidate.format = [NSString stringWithFormat:@"AAC-%@ %d kbps", lc ? @"LC" : @"HE", bitrate/1000];
        [tracks insertObject:candidate atIndex:index];
        [scores insertObject:[NSNumber numberWithInt:score] atIndex:index];
    }
    return tracks;
}

static BOOL compatible(NSString *codecs, BOOL external, TLVideoTier tier) {
    BOOL video = NO, audio = external;
    for (NSString *part in [[codecs lowercaseString] componentsSeparatedByString:@","]) {
        NSString *codec = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([codec hasPrefix:@"avc1.42"] || [codec hasPrefix:@"avc1.4d"] ||
            (tier == TLHighHD && [codec hasPrefix:@"avc1.64"])) video = YES;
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

BOOL TLRecoverPausedFinish(BOOL pausedInBackground, BOOL suspended, TLPlaybackOutcome outcome) {
    return pausedInBackground && outcome != TLDismissed &&
           (suspended || outcome == TLNetworkError || outcome == TLPlaybackError);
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
    return TLProgressiveWithCodecs(json, diagnostic, preferBaseline, nil);
}

NSArray *TLProgressiveWithCodecs(TLJSON *json, NSString **diagnostic, BOOL preferBaseline, NSMutableDictionary *metadata) {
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
        // Inspect High candidates under the filter so the probe can report their profile.
        if (!compatible(codecs, NO, metadata ? TLHighHD : TLStandard)) continue;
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
        [metadata setObject:codecs forKey:url];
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
    if (TLRepairFormat(prefix) != TLDirectMP4) return @"missing MP4 header";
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
    return TLRepairRedirect(base, url) ? url : nil;
}

static NSArray *parseVariants(NSString *master, NSURL *base, BOOL legacy, BOOL audioOnly, TLVideoTier tier, BOOL baselineOnly) {
    TLVideoTier codecTier = baselineOnly ? TLHighHD : tier;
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
        NSString *codecs = [a objectForKey:@"CODECS"];
        NSArray *dimensions = [[a objectForKey:@"RESOLUTION"] componentsSeparatedByString:@"x"];
        NSString *resolution = [a objectForKey:@"RESOLUTION"];
        NSString *bandwidth = [a objectForKey:@"BANDWIDTH"];
        TLLog(@"#EXT-X-STREAM-INF:BANDWIDTH=%@,RESOLUTION=%@,CODECS=\"%@\"", bandwidth ?: @"missing",
              resolution ?: @"missing", codecs ?: @"missing");
        if (group && ![ranks objectForKey:group]) continue;
        BOOL probe = legacy && !sound && !compatible(codecs, NO, codecTier);
        BOOL separate = audioOnly && sound;
        if (!separate && [dimensions count] != 2) continue;
        if (!separate && !compatible(codecs, sound != nil || probe, codecTier) && !(legacy && ![codecs length])) continue;
        if ([resolution rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789x"] invertedSet]].location != NSNotFound) continue;
        int width = separate ? 0 : [[dimensions objectAtIndex:0] intValue];
        int rows = separate ? 0 : [[dimensions objectAtIndex:1] intValue];
        int height = MIN(width, rows);
        double fps = [[a objectForKey:@"FRAME-RATE"] doubleValue];
        if (!separate && (height < 144 || height > (tier ? 720 : 360) || MAX(width, rows) > (tier ? 1280 : 640) ||
                          !isfinite(fps) || fps > 30 || fps < 0)) continue;
        NSURL *url = resolve(line, base);
        if (!url) continue;
        TLStream *stream = [[[TLStream alloc] init] autorelease];
        stream.url = url;
        stream.audio = sound;
        stream.legacy = legacy;
        stream.needsTrackProbe = probe;
        stream.height = height;
        stream.resolution = resolution;
        stream.bandwidth = MAX(0, [bandwidth intValue]);
        // Signed media URLs change between requests. Keep only the stable rendition attributes.
        stream.rendition = [NSString stringWithFormat:@"HLS|%@|%@|%d|%d|%@", resolution, codecs ?: @"",
                            stream.bandwidth, sound != nil, [a objectForKey:@"FRAME-RATE"] ?: @""];
        stream.codecs = codecs;
        stream.frameRate = fps;
        stream.tier = tier;
        stream.format = separate ? @"HLS AAC" : [NSString stringWithFormat:@"HLS MPEG-TS %dp", height];
        stream.variant = [NSString stringWithFormat:@"#EXT-X-STREAM-INF:BANDWIDTH=%d,RESOLUTION=%@,CODECS=\"%@\"%@",
                          MAX(1, stream.bandwidth), resolution,
                          codecs ?: @"", sound ? @",AUDIO=\"audio\"" : @""];
        int score = (group ? [[ranks objectForKey:group] intValue] : 1) * 1000 + height;
        if ([codecs length] && [codecs rangeOfString:@"mp4a.40.2"].location != NSNotFound) score++;
        if (tier && !audioOnly) score += height * 100;
        else if (legacy && sound && !audioOnly) score -= 5000;
        NSUInteger index = 0;
        while (index < [variants count] && [[[variants objectAtIndex:index] objectForKey:@"score"] intValue] >= score) index++;
        [variants insertObject:[NSDictionary dictionaryWithObjectsAndKeys:stream, @"stream",
                              [NSNumber numberWithInt:score], @"score", nil] atIndex:index];
    }
    return [variants valueForKey:@"stream"];
}

NSArray *TLVariants(NSString *master, NSURL *base, BOOL legacy) {
    return TLVariantsForTier(master, base, legacy, TLStandard);
}

NSArray *TLVariantsForTier(NSString *master, NSURL *base, BOOL legacy, TLVideoTier tier) {
    return TLVariantsForProbe(master, base, legacy, tier, NO);
}

NSArray *TLVariantsForProbe(NSString *master, NSURL *base, BOOL legacy, TLVideoTier tier, BOOL baselineOnly) {
    return parseVariants(master, base, legacy, NO, tier, baselineOnly);
}

NSArray *TLAudioVariants(NSString *master, NSURL *base) {
    return parseVariants(master, base, YES, YES, TLStandard, NO);
}

NSArray *TLPreferBaseline(NSArray *variants) {
    NSMutableArray *preferred = [NSMutableArray array];
    NSMutableArray *fallback = [NSMutableArray array];
    for (TLStream *candidate in variants) {
        NSMutableArray *bucket = baselineAAC(candidate.codecs) ? preferred : fallback;
        NSUInteger index = [bucket count];
        if (candidate.bandwidth > 0 && candidate.bandwidth <= 500000) {
            index = 0;
            for (TLStream *other in bucket) {
                if (!other.bandwidth || other.bandwidth > 500000) break;
                index++;
            }
        }
        [bucket insertObject:candidate atIndex:index];
    }
    [preferred addObjectsFromArray:fallback];
    return preferred;
}

TLAudioFallback TLChooseAudio(TLPlaybackOutcome outcome, BOOL armv6, BOOL available, BOOL automatic) {
    if (!armv6 || !available) return TLNoAudioFallback;
    if (outcome == TLPreloadExit) return TLOfferAudio;
    if (outcome == TLPlaybackError) return automatic ? TLStartAudio : TLOfferAudio;
    return TLNoAudioFallback;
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
