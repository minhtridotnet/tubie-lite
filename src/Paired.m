#import "Paired.h"
#import "HTTP.h"
#import "Diagnostics.h"

NSString *TLFetchPair(TLStream *stream, NSMutableDictionary *segments) {
    NSDictionary *fields = [NSDictionary dictionaryWithObject:stream.agent forKey:@"User-Agent"];
    TLHTTP *v = [TLHTTP open:stream.url method:@"GET" headers:fields body:nil];
    NSData *video = [v dataWithLimit:1024*1024];
    if (!video) return nil;
    TLHTTP *a = [TLHTTP open:stream.audio method:@"GET" headers:fields body:nil];
    NSData *audio = [a dataWithLimit:1024*1024];
    if (!audio) return nil;
    NSString *left = [[[NSString alloc] initWithData:video encoding:NSUTF8StringEncoding] autorelease];
    NSString *right = [[[NSString alloc] initWithData:audio encoding:NSUTF8StringEncoding] autorelease];
    return TLPairPlaylist(left, v.url, right, a.url, @"", segments);
}

static int readBytes(void *input, void *bytes, int length) {
    return [(TLHTTP *)input read:bytes length:length];
}

int TLTransferPair(NSArray *pair, NSString *agent, TLWriteBytes writeBytes, void *destination) {
    NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithObject:agent forKey:@"User-Agent"];
    if (!writeBytes) [fields setObject:@"bytes=0-32767" forKey:@"Range"];
    TLHTTP *video = [TLHTTP open:[pair objectAtIndex:0] method:@"GET" headers:fields body:nil];
    if (video.status != 200 && (writeBytes || video.status != 206)) return TLBadVideo;
    TLHTTP *audio = [TLHTTP open:[pair objectAtIndex:1] method:@"GET" headers:fields body:nil];
    if (audio.status != 200 && (writeBytes || audio.status != 206)) return TLBadAudio;
    return TLCombine(readBytes, video, audio, writeBytes, destination);
}

BOOL TLProbePair(TLStream *stream) {
    NSMutableDictionary *segments = [NSMutableDictionary dictionary];
    NSString *text = TLFetchPair(stream, segments);
    if (!text) {
        TLImportantLog(@"HLS pair rejected: incompatible playlists or segment timing");
        return NO;
    }
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (![line hasSuffix:@".ts"]) continue;
        int result = TLTransferPair([segments objectForKey:line], stream.agent, NULL, NULL);
        TLImportantLog(@"HLS pair probe client=%@ format=%@ result=%s", stream.client, stream.format, TLPairResult(result));
        if (result <= 0) return NO;
        stream.initialPlaylist = text;
        stream.initialSegments = segments;
        stream.format = [stream.format stringByAppendingString:@" (combined)"];
        return YES;
    }
    return NO;
}
