#import "Media.h"
#import "Transport.h"
@class TLJob, TLConnectionPool;

NSString *TLFetchPair(TLStream *stream, NSMutableDictionary *segments);
int TLTransferPair(NSArray *pair, NSString *agent, TLConnectionPool *pool, TLWriteBytes writeBytes, void *destination);
int TLProbePair(TLStream *stream, TLJob *job, NSMutableDictionary *audioCache);
int TLPlaylistFailure(NSString *text);
int TLProbeCombined(NSURL *url, NSString *agent, TLJob *job);
