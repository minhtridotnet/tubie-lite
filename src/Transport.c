#include "Transport.h"
#include <stdint.h>
#include <string.h>

enum { Packet = 188, VideoPID = 256, AudioPID = 257, MapPID = 4096 };
#define ClockMask UINT64_C(0x1ffffffff)

typedef struct {
    TLReadBytes read;
    void *input;
    unsigned char packet[Packet];
    int pid, outputPID, counter, packed, available;
    int clockPID, hasClock;
    unsigned char clockPacket[Packet];
    int64_t time, decodeTime, lastClock;
    int hasDTS, generatedClock, allowHigh, rejectedProfile;
    unsigned rate, remainder, frames;
    TLContinuity *diagnostic;
} Track;

typedef struct {
    TLWriteBytes write;
    void *destination;
    unsigned char bytes[Packet * 20];
    int used;
} Output;

const char *TLPairResult(int result) {
    switch (result) {
        case TLPairTS: return "H264 TS + AAC TS";
        case TLPairPackedAAC: return "H264 TS + packed AAC";
        case TLBadVideo: return "invalid H264 transport";
        case TLBadAudio: return "invalid AAC transport or missing timestamp";
        case TLBadTiming: return "audio/video timestamps out of sync";
        case TLMP4: return "fragmented MP4 is unsupported";
        case TLUnknownContainer: return "unrecognized media container";
        case TLTruncated: return "truncated media response";
        case TLBadPacket: return "invalid MPEG-TS packet";
        case TLNoMap: return "missing MPEG-TS program map";
        case TLNoVideo: return "missing H.264 video track";
        case TLNoAudio: return "missing AAC audio track";
        case TLBadProfile: return "unsupported H.264 profile";
        case TLFilteredProfile: return "Main or High profile skipped";
        case TLUnverifiedProfile: return "Baseline profile could not be verified";
        case TLNoTimestamp: return "missing or invalid presentation timestamp";
        case TLNoClock: return "missing MPEG-TS program clock";
        case TLVideoHTTP: return "video request failed";
        case TLAudioHTTP: return "audio request failed";
        case TLBadPlaylist: return "incompatible HLS playlists";
        case TLEncrypted: return "encrypted HLS is unsupported";
        case TLNoCombinedAudio: return "no compatible audio in MPEG-TS";
        case TLStorageFailed: return "temporary segment storage failed";
        case TLNoParameters: return "missing or invalid H.264 parameter sets";
        case TLQualityUnavailable: return "selected resolution unavailable";
        case TLBadMP4: return "invalid or incomplete progressive MP4";
        default: return "output interrupted";
    }
}

static int readExact(Track *track, unsigned char *bytes, int size) {
    int count = 0;
    while (count < size) {
        int n = track->read(track->input, bytes + count, size - count);
        if (n <= 0) return n == 0 && !count ? 0 : -1;
        count += n;
    }
    return 1;
}

static int flush(Output *out) {
    if (out->used && !out->write(out->destination, out->bytes, out->used)) return 0;
    out->used = 0;
    return 1;
}

static int emit(Output *out, const unsigned char *packet) {
    memcpy(out->bytes + out->used, packet, Packet);
    out->used += Packet;
    return out->used < (int)sizeof(out->bytes) || flush(out);
}

static uint32_t crc(const unsigned char *bytes, int size) {
    uint32_t value = 0xffffffff;
    while (size--) {
        value ^= (uint32_t)*bytes++ << 24;
        for (int i = 0; i < 8; i++)
            value = (value << 1) ^ (value & 0x80000000 ? 0x04c11db7 : 0);
    }
    return value;
}

static int table(Output *out, int pid, const unsigned char *section, int size, int counter) {
    unsigned char packet[Packet] = {0x47, 0x40 | (pid >> 8), pid, 0x10 | (counter & 15), 0};
    memset(packet+5, 0xff, Packet-5);
    memcpy(packet+5, section, size);
    uint32_t check = crc(section, size);
    for (int i = 0; i < 4; i++) packet[5+size+i] = check >> (24-i*8);
    return emit(out, packet);
}

static int headers(Output *out, int counter, int continuous) {
    static const unsigned char pat[] = {0,0xb0,13,0,1,0xc1,0,0,0,1,0xf0,0};
    static const unsigned char pmt[] = {2,0xb0,23,0,1,0xc1,0,0,0xe1,0,0xf0,0,
                                        0x1b,0xe1,0,0xf0,0,0x0f,0xe1,1,0xf0,0};
    if (!table(out, 0, pat, sizeof(pat), counter) || !table(out, MapPID, pmt, sizeof(pmt), counter)) return 0;
    if (continuous) return 1;
    // Explicitly signal a reset on seeks and discontinuities.
    unsigned char packet[Packet] = {0x47, 1, 0, 0x2f, 183, 0x80};
    memset(packet+6, 0xff, Packet-6);
    if (!emit(out, packet)) return 0;
    packet[2] = 1;
    return emit(out, packet);
}

static int payload(const unsigned char *packet) {
    if (packet[0] != 0x47 || (packet[1] & 0x80) || (packet[3] & 0xc0) || !(packet[3] & 0x30)) return -1;
    int offset = (packet[3] & 0x20) ? 5 + packet[4] : 4;
    if (offset > Packet || ((packet[3] & 0x10) && offset == Packet)) return -1;
    return packet[3] & 0x10 ? offset : Packet;
}

typedef struct {
    int video, audio, clock;
} Program;

static int packetPID(const unsigned char *p) {
    return ((p[1] & 31) << 8) | p[2];
}

static int container(const unsigned char *p) {
    if (p[0] == 0x47) return 1;
    if (!memcmp(p+4, "ftyp", 4) || !memcmp(p+4, "styp", 4) ||
        !memcmp(p+4, "moof", 4) || !memcmp(p+4, "sidx", 4)) return TLMP4;
    return TLUnknownContainer;
}

static int firstPacket(Track *track) {
    unsigned char *p = track->packet;
    if (readExact(track, p, 8) != 1) return TLTruncated;
    int result = container(p);
    if (result < 0) return result;
    return readExact(track, p+8, Packet-8) == 1 ? 1 : TLTruncated;
}

// Reassemble a PAT or PMT across payload packets. A PMT may arrive before the PAT.
static int readProgram(Track *track, Program *program) {
    unsigned char section[1024];
    int used = 0, pid = -1, mapPID = -1, counter = 0;
    unsigned char *p = track->packet;
    for (int i = 0; i < 128; i++) {
        if (i) {
            int status = readExact(track, p, Packet);
            if (status != 1) return status < 0 || used ? TLTruncated : TLNoMap;
        }
        int pos = payload(p), current = packetPID(p);
        if (pos < 0) return TLBadPacket;
        if (pos == Packet) continue;
        if (p[1] & 0x40) {
            if (current != 0 && mapPID >= 0 && current != mapPID) continue;
            pos += 1 + p[pos];
            if (pos >= Packet || p[pos] != (current == 0 ? 0 : 2)) continue;
            used = 0;
            pid = current;
        } else if (pid != current || !used) continue;
        else if ((p[3] & 15) != ((counter + 1) & 15)) return TLBadPacket;
        counter = p[3] & 15;
        int count = Packet - pos;
        if (count > (int)sizeof(section)-used) count = (int)sizeof(section)-used;
        memcpy(section+used, p+pos, count);
        used += count;
        if (used < 3) continue;
        int size = 3 + ((section[1] & 15) << 8) + section[2];
        if (!(section[1] & 0x80) || size < 12 || size > (int)sizeof(section)) return TLBadPacket;
        if (used < size) continue;
        used = 0;
        int end = size-4;
        if (!pid) {
            for (int j = 8; j+4 <= end; j += 4) {
                if (section[j] || section[j+1]) {
                    mapPID = ((section[j+2] & 31) << 8) | section[j+3];
                    break;
                }
            }
            continue;
        }
        if (end < 12) return TLBadPacket;
        program->clock = ((section[8] & 31) << 8) | section[9];
        int posES = 12 + ((section[10] & 15) << 8) + section[11];
        while (posES+5 <= end) {
            int stream = ((section[posES+1] & 31) << 8) | section[posES+2];
            if (stream <= 0 || stream >= 8191) return TLBadPacket;
            if (section[posES] == 0x1b) program->video = stream;
            if (section[posES] == 0x0f) program->audio = stream;
            posES += 5 + ((section[posES+3] & 15) << 8) + section[posES+4];
        }
        return posES == end ? 1 : TLBadPacket;
    }
    return TLNoMap;
}

typedef struct {
    const unsigned char *bytes;
    size_t length;
} Memory;

static int readMemory(void *input, void *bytes, int length) {
    Memory *memory = input;
    if (memory->length < (size_t)length) return 0;
    memcpy(bytes, memory->bytes, length);
    memory->bytes += length;
    memory->length -= length;
    return length;
}

int TLInspectTracks(const unsigned char *bytes, size_t length) {
    Memory input = {bytes, length};
    Track track = {.read=readMemory, .input=&input};
    Program program = {0};
    if (firstPacket(&track) < 0 || readProgram(&track, &program) < 0) return 0;
    return (program.video ? 1 : 0) | (program.audio ? 2 : 0);
}

static int64_t timestamp(const unsigned char *p) {
    return ((int64_t)(p[0] & 14) << 29) | ((int64_t)p[1] << 22) |
           ((p[2] & 254) << 14) | (p[3] << 7) | (p[4] >> 1);
}

static int64_t difference(int64_t a, int64_t b) {
    return (int64_t)((a-b+INT64_C(0x100000000)) & ClockMask) - INT64_C(0x100000000);
}

static int validTimestamp(const unsigned char *p, int prefix) {
    return (p[0] >> 4) == prefix && (p[0] & p[2] & p[4] & 1);
}

static int hasPCR(const unsigned char *p) {
    return (p[3] & 0x20) && p[4] >= 7 && (p[5] & 0x10);
}

static void removePCR(unsigned char *p) {
    // Preserve any optional adaptation fields following the clock and keep the payload in place.
    p[5] &= ~0x10;
    memmove(p+6, p+12, p[4]-7);
    memset(p+p[4]-1, 0xff, 6);
}

static int packetError(Track *track, const char *reason, int offset) {
    TLContinuity *state = track->diagnostic;
    if (state) {
        const unsigned char *p = track->packet;
        state->packetError = reason;
        state->packetFlags = (p[1] << 8) | p[3];
        state->pid = p[0] == 0x47 ? packetPID(p) : -1;
        state->adaptation = (p[3] & 0x20) ? p[4] : -1;
        state->payloadOffset = offset;
    }
    return TLBadPacket;
}

// Only uniform stuffing after a complete packet can be treated as a clean end.
static int paddingTail(Track *track, int size) {
    const unsigned char *p = track->packet;
    int value = p[0];
    if (value != 0 && value != 0xff) return 0;
    for (int i = 1; i < size; i++) if (p[i] != value) return 0;
    // Keep the original packet for diagnostics if the stuffing is followed by media.
    unsigned char tail[Packet];
    int remaining = 4096;
    while (remaining > 0) {
        int n = track->read(track->input, tail, Packet);
        if (!n) return 1;
        if (n < 0 || n > remaining) return 0;
        for (int i = 0; i < n; i++) if (tail[i] != value) return 0;
        remaining -= n;
    }
    return 0;
}

// Some encoders set the payload flag on a full adaptation-only video packet.
static int emptyVideoPayload(Track *track) {
    unsigned char *p = track->packet;
    if (!track->available || track->outputPID != VideoPID || p[0] != 0x47 ||
        (p[1] & 0xc0) || packetPID(p) != track->pid || (p[3] & 0xf0) != 0x30 ||
        p[4] != 183 || (p[5] & 0x0f)) return 0;
    int offset = 6;
    if (p[5] & 0x10) {
        if ((p[10] & 0x7e) != 0x7e || ((p[10] & 1) << 8 | p[11]) >= 300) return 0;
        offset += 6;
    }
    for (int i = offset; i < Packet; i++) if (p[i] != 0xff) return 0;
    p[3] &= ~0x10;
    return 1;
}

static int nextPacket(Track *track) {
    unsigned char *p = track->packet;
    for (;;) {
        int status = readExact(track, p, Packet);
        if (status != 1) return status < 0 ? TLTruncated : 0;
        int pos = payload(p);
        if (pos < 0 && emptyVideoPayload(track)) pos = Packet;
        if (pos < 0) {
            if (track->available && track->outputPID == VideoPID && paddingTail(track, Packet)) return 0;
            const char *reason = p[0] != 0x47 ? "sync" : (p[1] & 0x80) ? "transport error" :
                                 (p[3] & 0xc0) ? "scrambled" : "adaptation";
            return packetError(track, reason, -1);
        }
        int pid = packetPID(p);
        if (hasPCR(p) && track->outputPID == VideoPID && pid == track->clockPID && pid != 8191) {
            track->hasClock = 1;
            if (pid != track->pid || pos == Packet) {
                // Carry the source PCR on the output video PID without its original payload.
                p[1] &= 31;
                p[3] = 0x20;
                p[4] = 183;
                p[5] &= 0x90;
                memset(p+12, 0xff, Packet-12);
                if (track->available) return 1;
                memcpy(track->clockPacket, p, Packet);
                continue;
            }
        } else if (hasPCR(p) && pid == track->pid) removePCR(p);
        if (pid != track->pid || pos == Packet) continue;
        if (!(p[1] & 0x40)) {
            if (track->available) return 1;
            continue;
        }
        if (pos + 14 > Packet || p[pos] || p[pos+1] || p[pos+2] != 1 ||
            (track->outputPID == VideoPID ? (p[pos+3] & 0xf0) != 0xe0 : (p[pos+3] & 0xe0) != 0xc0))
            return packetError(track, "PES header", pos);
        if (!(p[pos+7] & 0x80) || p[pos+8] < 5 || pos+9+p[pos+8] > Packet) return TLNoTimestamp;
        const unsigned char *pts = p+pos+9;
        track->hasDTS = (p[pos+7] & 0x40) != 0;
        if (!validTimestamp(pts, track->hasDTS ? 3 : 2)) return TLNoTimestamp;
        track->time = timestamp(pts);
        track->decodeTime = track->time;
        if (track->hasDTS) {
            if (p[pos+8] < 10 || !validTimestamp(pts+5, 1)) return TLNoTimestamp;
            track->decodeTime = timestamp(pts+5);
        }
        int start = pos+9+p[pos+8];
        if (!track->available && track->outputPID == AudioPID) {
            if (start+2 > Packet || p[start] != 0xff || (p[start+1] & 0xf6) != 0xf0) return TLBadAudio;
        } else if (track->outputPID == VideoPID) {
            for (int i = start; i+4 < Packet; i++) {
                if (!p[i] && !p[i+1] && p[i+2] == 1 && (p[i+3] & 31) == 7 &&
                    p[i+4] != 66 && p[i+4] != 77 && !(track->allowHigh && p[i+4] == 100)) {
                    track->rejectedProfile = p[i+4];
                    return TLBadProfile;
                }
            }
        }
        return 1;
    }
}

static int syncSize(const unsigned char *p) {
    if ((p[0] | p[1] | p[2] | p[3]) & 128) return -1;
    return (p[0] << 21) | (p[1] << 14) | (p[2] << 7) | p[3];
}

static int packedTimestamp(Track *track) {
    static const char owner[] = "com.apple.streaming.transportStreamTimestamp";
    unsigned char *p = track->packet;
    if ((p[3] != 3 && p[3] != 4) || p[5]) return 0;
    int version = p[3], remaining = syncSize(p+6);
    if (remaining < 0 || remaining > 16384) return 0;
    int found = 0;
    while (remaining >= 10) {
        if (readExact(track, p, 10) != 1) return 0;
        remaining -= 10;
        if (!p[0]) break;
        if (version == 3 && (p[4] || p[5])) return 0;
        int size = version == 4 ? syncSize(p+4) : (p[6] << 8) | p[7];
        if (size < 0 || size > remaining) return 0;
        remaining -= size;
        if (!memcmp(p, "PRIV", 4) && size == (int)sizeof(owner)+8) {
            if (readExact(track, p, size) != 1) return 0;
            if (!memcmp(p, owner, sizeof(owner))) {
                uint64_t value = 0;
                for (int i = 0; i < 8; i++) value = (value << 8) | p[sizeof(owner)+i];
                track->time = value & ClockMask;
                found = 1;
            }
        } else {
            while (size) {
                int n = size > Packet ? Packet : size;
                if (readExact(track, p, n) != 1) return 0;
                size -= n;
            }
        }
    }
    while (remaining) {
        int n = remaining > Packet ? Packet : remaining;
        if (readExact(track, p, n) != 1) return 0;
        remaining -= n;
    }
    return found;
}

static int nextFrame(Track *audio) {
    static const unsigned rates[] = {96000,88200,64000,48000,44100,32000,24000,22050,16000,12000,11025,8000,7350};
    unsigned char *p = audio->packet;
    int status = readExact(audio, p, 7);
    if (status != 1) return status;
    if (audio->frames && (p[0] == 0 || (p[0] == 0xff && p[1] == 0xff))) {
        return paddingTail(audio, 7) ? 0 : -1;
    }
    int index = (p[2] >> 2) & 15;
    if (p[0] != 0xff || (p[1] & 0xf6) != 0xf0 || index >= 13 || (p[6] & 3)) return -1;
    if (audio->rate && audio->rate != rates[index]) return -1;
    audio->rate = rates[index];
    int size = ((p[3] & 3) << 11) | (p[4] << 3) | (p[5] >> 5);
    return size > 9 ? size : -1;
}

// AAC frames can cross both TS packet and PES boundaries.
typedef struct {
    Track track;
    int offset;
} AudioPayload;

static int readPayload(void *source, void *bytes, int length) {
    AudioPayload *input = source;
    Track *track = &input->track;
    unsigned char *packet = track->packet;
    while (input->offset == Packet) {
        int status = nextPacket(track);
        if (status <= 0) return status;
        input->offset = payload(packet);
        if (packet[1] & 0x40) input->offset += 9 + packet[input->offset+8];
    }
    int count = Packet-input->offset;
    if (count > length) count = length;
    memcpy(bytes, packet+input->offset, (size_t)count);
    input->offset += count;
    return count;
}

int TLExtractAAC(TLReadBytes readBytes, void *source, TLWriteBytes output, void *destination) {
    AudioPayload input = {.track={.read=readBytes, .input=source, .outputPID=AudioPID}, .offset=Packet};
    Track *track = &input.track;
    unsigned char *p = track->packet;
    if (readExact(track, p, 10) != 1) return TLTruncated;
    Track frames = {.read=readBytes, .input=source};
    if (!memcmp(p, "ID3", 3)) {
        if (!packedTimestamp(track)) return TLNoTimestamp;
    } else {
        if (container(p) != 1) return TLUnknownContainer;
        if (readExact(track, p+10, Packet-10) != 1) return TLTruncated;
        Program program = {0};
        int result = readProgram(track, &program);
        if (result < 0) return result;
        if (!program.audio) return TLNoAudio;
        track->pid = program.audio;
        track->available = 1;
        frames.read = readPayload;
        frames.input = &input;
    }
    unsigned char frame[8192];
    for (;;) {
        int size = nextFrame(&frames);
        if (!size) return frames.frames ? 1 : TLNoAudio;
        if (size < 0) return TLBadAudio;
        memcpy(frame, frames.packet, 7);
        if (readExact(&frames, frame+7, size-7) != 1) return TLTruncated;
        if (!output(destination, frame, size)) return TLWriteFailed;
        frames.frames++;
    }
}

static int writeFrame(Track *audio, Output *out) {
    int size = audio->available;
    uint64_t pts = audio->time;
    unsigned char pes[] = {0,0,1,0xc0,(size+8)>>8,size+8,0x80,0x80,5,
                           0x21 | ((pts>>29)&14),pts>>22,1 | (pts>>14),pts>>7,1 | (pts<<1)};
    int remaining = size + (int)sizeof(pes);
    int first = 1;
    while (remaining) {
        unsigned char packet[Packet] = {0x47, first ? 0x41 : 1, 1, 0x10 | (audio->counter++ & 15)};
        int count = remaining > 184 ? 184 : remaining;
        int pos = Packet - count;
        if (pos > 4) {
            packet[3] |= 0x20;
            packet[4] = pos-5;
            if (pos > 5) {
                packet[5] = 0;
                memset(packet+6, 0xff, pos-6);
            }
        }
        if (first) {
            memcpy(packet+pos, pes, sizeof(pes));
            memcpy(packet+pos+sizeof(pes), audio->packet, 7);
            pos += sizeof(pes)+7;
            first = 0;
        }
        if (pos < Packet && readExact(audio, packet+pos, Packet-pos) != 1) return TLTruncated;
        if (!emit(out, packet)) return TLWriteFailed;
        remaining -= count;
    }
    audio->frames++;
    unsigned ticks = 1024*90000 + audio->remainder;
    audio->time = (audio->time + ticks/audio->rate) & ClockMask;
    audio->remainder = ticks % audio->rate;
    int next = nextFrame(audio);
    return next < 0 ? TLBadAudio : next;
}

static int generateClock(Track *track, Output *out) {
    int64_t time = track->decodeTime;
    // Presentation order may differ from decode order. Never run a generated clock backwards.
    if (track->generatedClock && difference(time, track->lastClock) <= 0) return 1;
    uint64_t base = (uint64_t)time & ClockMask;
    unsigned char packet[Packet] = {0x47, 1, 0, 0x20 | ((track->counter-1) & 15), 183, 0x10,
                                    base >> 25, base >> 17, base >> 9, base >> 1,
                                    ((base & 1) << 7) | 0x7e, 0};
    memset(packet+12, 0xff, Packet-12);
    if (!track->generatedClock && track->diagnostic) track->diagnostic->firstGeneratedPCR = time;
    track->generatedClock = 1;
    track->lastClock = time;
    return emit(out, packet);
}

static int advance(Track *track, Output *out) {
    if (track->packed) return writeFrame(track, out);
    if (track->outputPID == VideoPID && !track->hasClock && !generateClock(track, out)) return TLWriteFailed;
    unsigned char *p = track->packet;
    do {
        p[1] = (p[1] & 0xe0) | (track->outputPID >> 8);
        p[2] = track->outputPID;
        if (p[3] & 0x10) track->counter++;
        p[3] = (p[3] & 0xf0) | ((track->counter-1) & 15);
        if (!emit(out, p)) return TLWriteFailed;
        int status = nextPacket(track);
        if (status != 1) return status;
    } while (!(p[1] & 0x40));
    return 1;
}

static int prepareVideo(Track *video, int requireAudio) {
    Program program = {0};
    int status = firstPacket(video);
    if (status < 0) return status;
    status = readProgram(video, &program);
    if (status < 0) return status;
    if (!program.video) return TLNoVideo;
    if (requireAudio && !program.audio) return TLNoCombinedAudio;
    video->pid = program.video;
    video->clockPID = program.clock;
    status = nextPacket(video);
    if (status < 0) return status;
    if (!status) return TLNoTimestamp;
    video->available = 1;
    return 1;
}

static int prepareAudio(Track *audio, int64_t videoTime) {
    if (readExact(audio, audio->packet, 10) != 1) return TLTruncated;
    audio->packed = !memcmp(audio->packet, "ID3", 3);
    if (audio->packed) {
        if (!packedTimestamp(audio)) return TLNoTimestamp;
        audio->available = nextFrame(audio);
        if (audio->available <= 0) return TLBadAudio;
    } else {
        if (audio->packet[0] == 0xff && (audio->packet[1] & 0xf6) == 0xf0) return TLNoTimestamp;
        int format = container(audio->packet);
        if (format < 0) return format;
        if (readExact(audio, audio->packet+10, Packet-10) != 1) return TLTruncated;
        Program program = {0};
        int status = readProgram(audio, &program);
        if (status < 0) return status;
        if (!program.audio) return TLNoAudio;
        audio->pid = program.audio;
        audio->available = nextPacket(audio);
        if (audio->available <= 0) return audio->available ? audio->available : TLNoTimestamp;
    }
    int64_t skew = difference(videoTime, audio->time);
    if (skew < -45000 || skew > 45000) return TLBadTiming;
    return audio->packed ? TLPairPackedAAC : TLPairTS;
}

// Only the first access unit is needed. Track start codes and parameter sets across TS boundaries.
static int parameters(Track *track, TLVideoInfo *info) {
    unsigned char nal[1024];
    int used = 0, zeros = 0, capturing = 0, header = 0;
    for (int packet = 0; packet < 174; packet++) {
        unsigned char *p = track->packet;
        int pos = payload(p);
        if (pos < 0) return TLBadPacket;
        if (pos < Packet && (p[1] & 0x40)) {
            if (pos+9 > Packet) return TLBadPacket;
            pos += 9 + p[pos+8];
        }
        for (int i = pos; i < Packet; i++) {
            if (!p[i]) {
                zeros++;
                continue;
            }
            if (p[i] == 1 && zeros >= 2) {
                if (capturing) {
                    int status = TLVideoParameter(info, nal, (size_t)used);
                    if (status < 0 || info->hasPPS) return status;
                }
                zeros = used = capturing = 0;
                header = 1;
                continue;
            }
            if (header) {
                int type = p[i] & 31;
                if (type >= 1 && type <= 5) return TLNoParameters;
                capturing = type == 7 || type == 8;
                header = 0;
            }
            if (capturing) {
                if (used + zeros >= (int)sizeof(nal)) return TLNoParameters;
                memset(nal+used, 0, (size_t)zeros);
                used += zeros;
                nal[used++] = p[i];
            }
            zeros = 0;
        }
        int status = nextPacket(track);
        if (status < 0) return status;
        if (!status) break;
    }
    return TLNoParameters;
}

int TLProbeVideoProfile(TLReadBytes readBytes, void *video, int64_t *time, int requireAudio,
                        int *clockPID, const char **clockSource, TLVideoInfo *info) {
    Track track = {.read=readBytes, .input=video, .outputPID=VideoPID, .allowHigh=info && info->allowHigh};
    int result = prepareVideo(&track, requireAudio);
    if (info && result == TLBadProfile) info->profile = track.rejectedProfile;
    if (result > 0) {
        *time = track.time;
        if (clockPID) *clockPID = track.clockPID;
        if (clockSource) *clockSource = track.hasClock ? "source PCR" : track.hasDTS ? "DTS" : "PTS";
        if (info) {
            result = parameters(&track, info);
            if (result == TLTruncated && info->legacy) result = TLNoParameters;
        }
    }
    return result;
}

int TLProbeVideoClock(TLReadBytes readBytes, void *video, int64_t *time, int requireAudio,
                      int *clockPID, const char **clockSource) {
    return TLProbeVideoProfile(readBytes, video, time, requireAudio, clockPID, clockSource, NULL);
}

int TLProbeVideo(TLReadBytes readBytes, void *video, int64_t *time, int requireAudio) {
    return TLProbeVideoClock(readBytes, video, time, requireAudio, NULL, NULL);
}

int TLProbeAudio(TLReadBytes readBytes, void *audio, int64_t videoTime) {
    Track track = {.read=readBytes, .input=audio, .outputPID=AudioPID};
    return prepareAudio(&track, videoTime);
}

typedef struct {
    FILE *file;
    long long length;
    int failed;
} SegmentFile;

static int stageBytes(void *destination, const void *bytes, int length) {
    SegmentFile *output = destination;
    if (output->length + length > 8*1024*1024 ||
        fwrite(bytes, 1, (size_t)length, output->file) != (size_t)length) {
        output->failed = 1;
        return 0;
    }
    output->length += length;
    return 1;
}

int TLStageSegment(FILE *file, TLProduceSegment produce, void *context, TLContinuity *state, long long *length) {
    *length = 0;
    if (!file) return TLStorageFailed;
    SegmentFile output = {file, 0, 0};
    TLContinuity next = *state;
    int result = produce(context, stageBytes, &output, &next);
    if (output.failed) return TLStorageFailed;
    if (result < 0) return result;
    if (fflush(file) || fseek(file, 0, SEEK_SET)) return TLStorageFailed;
    *state = next;
    *length = output.length;
    return result;
}

int TLCombineSegment(TLReadBytes readBytes, void *video, void *audio, TLWriteBytes writeBytes,
                     void *destination, TLContinuity *state, int64_t sequence, int discontinuity) {
    return TLCombineForProfile(readBytes, video, audio, writeBytes, destination, state, sequence, discontinuity, 0);
}

int TLCombineForProfile(TLReadBytes readBytes, void *video, void *audio, TLWriteBytes writeBytes,
                        void *destination, TLContinuity *state, int64_t sequence, int discontinuity, int allowHigh) {
    Track v = {.read=readBytes, .input=video, .outputPID=VideoPID, .diagnostic=state, .allowHigh=allowHigh};
    Track a = {.read=readBytes, .input=audio, .outputPID=AudioPID, .diagnostic=state};
    Output out = {.write=writeBytes, .destination=destination};
    int continuous = state && state->valid && !discontinuity && sequence > 0 && state->sequence == sequence-1;
    if (state) {
        state->valid = 0;
        state->packetError = NULL;
        state->frames = 0;
        state->adjustment = 0;
        state->firstAudio = 0;
        state->firstVideoPTS = state->firstVideoDTS = state->firstGeneratedPCR = -1;
        if (!continuous) state->nextAudio = 0;
    }
    int result = prepareVideo(&v, 0);
    if (result < 0) return result;
    if (state) {
        state->firstVideoPTS = v.time;
        state->firstVideoDTS = v.decodeTime;
    }
    result = prepareAudio(&a, v.time);
    if (result < 0 || !writeBytes) return result;
    if (state) state->firstAudio = a.time;
    if (continuous && (state->rate != a.rate || state->videoPID != v.pid || state->audioPID != a.pid))
        continuous = 0;
    if (continuous) {
        v.counter = state->videoCounter;
        a.counter = state->audioCounter;
        int64_t delta = difference(state->nextAudio, a.time);
        // Align rounding jitter only. Preserve genuine gaps and overlaps.
        if (a.packed && delta >= -90 && delta <= 90) {
            state->adjustment = delta;
            a.time = state->nextAudio;
            a.remainder = state->remainder;
        }
    }
    int tableCounter = continuous ? state->tableCounter : 0;
    if (!headers(&out, tableCounter, continuous)) return TLWriteFailed;
    if (v.clockPacket[0]) {
        v.clockPacket[1] = 1;
        v.clockPacket[2] = 0;
        v.clockPacket[3] = 0x20 | ((v.counter-1) & 15);
        if (!emit(&out, v.clockPacket)) return TLWriteFailed;
    }
    while (v.available || a.available) {
        Track *track = !a.available || (v.available && difference(v.time,a.time) <= 0) ? &v : &a;
        track->available = advance(track, &out);
        if (state) {
            state->frames = a.frames;
            state->nextAudio = a.time;
        }
        if (track->available < 0) {
            // Keep complete packets already queued when a later packet fails validation.
            if (track->available == TLBadPacket && !flush(&out)) return TLWriteFailed;
            return track->available;
        }
        int64_t skew = difference(v.time, a.time);
        if (skew < -90000 || skew > 90000) return TLBadTiming;
    }
    if (!flush(&out)) return TLWriteFailed;
    if (state) {
        state->valid = 1;
        state->sequence = sequence;
        state->videoCounter = v.counter & 15;
        state->audioCounter = a.counter & 15;
        state->tableCounter = (tableCounter+1) & 15;
        state->rate = a.rate;
        state->videoPID = v.pid;
        state->audioPID = a.pid;
        state->remainder = a.remainder;
    }
    return result;
}

int TLCombine(TLReadBytes readBytes, void *video, void *audio, TLWriteBytes writeBytes, void *destination) {
    return TLCombineSegment(readBytes, video, audio, writeBytes, destination, NULL, 0, 1);
}
