#import "Media.h"
#import "Transport.h"
@class TLJob, TLConnectionPool;

// Returns a direct media type or a negative probe error.
int TLProbeDirect(TLStream *stream, TLJob *job, BOOL repair);
TLPlaylist *TLRefreshAudio(TLStream *stream);
int TLLoadAudioList(TLStream *stream, TLJob *job);
int TLLoadPlaylists(TLStream *stream, TLJob *job);
int TLTransferPair(NSArray *pair, NSString *agent, TLConnectionPool *pool, TLWriteBytes writeBytes, void *destination,
                   TLContinuity *state, int64_t sequence, BOOL discontinuity, BOOL allowHigh);
