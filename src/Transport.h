#ifndef TL_TRANSPORT_H
#define TL_TRANSPORT_H
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>

typedef int (*TLReadBytes)(void *source, void *bytes, int length);
typedef int (*TLWriteBytes)(void *destination, const void *bytes, int length);

enum {
    TLPairTS = 1, TLPairPackedAAC = 2,
    TLBadVideo = -1, TLBadAudio = -2, TLBadTiming = -3, TLWriteFailed = -4,
    TLMP4 = -5, TLUnknownContainer = -6, TLTruncated = -7, TLBadPacket = -8,
    TLNoMap = -9, TLNoVideo = -10, TLNoAudio = -11, TLBadProfile = -12,
    TLNoTimestamp = -13, TLNoClock = -14, TLVideoHTTP = -15, TLAudioHTTP = -16,
    TLBadPlaylist = -17, TLEncrypted = -18, TLNoCombinedAudio = -19, TLStorageFailed = -20,
    TLNoParameters = -21, TLQualityUnavailable = -22, TLBadMP4 = -23,
    TLFilteredProfile = -24, TLUnverifiedProfile = -25
};

int TLProbeVideo(TLReadBytes readBytes, void *video, int64_t *time, int requireAudio);
int TLProbeVideoClock(TLReadBytes readBytes, void *video, int64_t *time, int requireAudio,
                      int *clockPID, const char **clockSource);
typedef struct {
    int legacy, profile, flags, level, width, height;
    int cabac, weightedPred, weightedBipred, groups, interlaced;
    int spsID, hasPPS;
    int allowHigh;
    double fps;
} TLVideoInfo;

int TLVideoParameter(TLVideoInfo *info, const unsigned char *nal, size_t size);
int TLProbeVideoProfile(TLReadBytes readBytes, void *video, int64_t *time, int requireAudio,
                        int *clockPID, const char **clockSource, TLVideoInfo *info);
typedef int (*TLReadAt)(void *source, int64_t offset, void *bytes, int length);
/* A NULL video info requests a streamable, audio-only AAC file. */
int TLInspectMP4(TLReadAt readAt, void *source, TLVideoInfo *info);
// Delivers complete ADTS frames, including their headers, from one HLS segment.
int TLExtractAAC(TLReadBytes readBytes, void *source, TLWriteBytes output, void *destination);
int TLProbeAudio(TLReadBytes readBytes, void *audio, int64_t videoTime);
int TLInspectTracks(const unsigned char *bytes, size_t length);
typedef struct {
    int valid, videoCounter, audioCounter, tableCounter;
    int64_t sequence, nextAudio, firstAudio, adjustment;
    unsigned rate, remainder, frames;
    const char *packetError;
    int pid, adaptation, payloadOffset;
    int videoPID, audioPID, packetFlags;
    int64_t firstVideoPTS, firstVideoDTS, firstGeneratedPCR;
} TLContinuity;

typedef int (*TLProduceSegment)(void *context, TLWriteBytes writeBytes, void *destination, TLContinuity *state);
// Only commit the new continuity once the complete file can be read back.
int TLStageSegment(FILE *file, TLProduceSegment produce, void *context, TLContinuity *state, long long *length);

int TLCombineSegment(TLReadBytes readBytes, void *video, void *audio, TLWriteBytes writeBytes,
                     void *destination, TLContinuity *state, int64_t sequence, int discontinuity);
int TLCombineForProfile(TLReadBytes readBytes, void *video, void *audio, TLWriteBytes writeBytes,
                        void *destination, TLContinuity *state, int64_t sequence, int discontinuity, int allowHigh);
// A null writer probes the first PES on each input. All timestamps use the 90 kHz clock.
int TLCombine(TLReadBytes readBytes, void *video, void *audio, TLWriteBytes writeBytes, void *destination);
const char *TLPairResult(int result);
#endif
