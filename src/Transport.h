#ifndef TL_TRANSPORT_H
#define TL_TRANSPORT_H

typedef int (*TLReadBytes)(void *source, void *bytes, int length);
typedef int (*TLWriteBytes)(void *destination, const void *bytes, int length);

enum {
    TLPairTS = 1, TLPairPackedAAC = 2,
    TLBadVideo = -1, TLBadAudio = -2, TLBadTiming = -3, TLWriteFailed = -4
};

// A null writer probes the first PES on each input. All timestamps use the 90 kHz clock.
int TLCombine(TLReadBytes readBytes, void *video, void *audio, TLWriteBytes writeBytes, void *destination);
const char *TLPairResult(int result);
#endif
