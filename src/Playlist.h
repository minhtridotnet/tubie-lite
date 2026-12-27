#import <Foundation/Foundation.h>
#import "Transport.h"
#include <sys/types.h>

@interface TLPlaylist : NSObject {
    NSURL *base;
    NSMutableData *indexData;
    NSData *body;
    int file;
    off_t indexOffset;
    long long sequence, discontinuity;
    NSUInteger start, count;
    int target;
    BOOL ended;
}
@property(nonatomic,readonly) BOOL ended;
@property(nonatomic,readonly) NSData *body;
@property(nonatomic,readonly) long long sequence;
@property(nonatomic,readonly) NSUInteger count;
+ (TLPlaylist *)read:(TLReadBytes)reader input:(void *)input base:(NSURL *)url failure:(int *)failure;
- (BOOL)storeIndex;
- (BOOL)renderWithAudio:(TLPlaylist *)audio prefix:(NSString *)prefix legacy:(BOOL)legacy;
- (BOOL)renderAudioFormat:(int)format legacy:(BOOL)legacy;
- (NSURL *)URLForSequence:(long long)number;
- (double)duration;
- (long long)sequenceForTime:(double *)seconds;
- (double)durationAt:(long long)number;
- (BOOL)discontinuityAt:(long long)number;
@end

int TLPlaylistFailure(NSString *text);
