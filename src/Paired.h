#import "Media.h"
#import "Transport.h"
@class TLJob, TLConnectionPool;

int TLLoadPlaylists(TLStream *stream, TLJob *job);
int TLTransferPair(NSArray *pair, NSString *agent, TLConnectionPool *pool, TLWriteBytes writeBytes, void *destination,
                   TLContinuity *state, int64_t sequence, BOOL discontinuity);
