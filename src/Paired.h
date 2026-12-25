#import "Media.h"
#import "Transport.h"

NSString *TLFetchPair(TLStream *stream, NSMutableDictionary *segments);
int TLTransferPair(NSArray *pair, NSString *agent, TLWriteBytes writeBytes, void *destination);
BOOL TLProbePair(TLStream *stream);
