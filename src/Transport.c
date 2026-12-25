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
    int64_t time;
    unsigned rate, remainder;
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

static int table(Output *out, int pid, const unsigned char *section, int size) {
    unsigned char packet[Packet] = {0x47, 0x40 | (pid >> 8), pid, 0x10, 0};
    memset(packet+5, 0xff, Packet-5);
    memcpy(packet+5, section, size);
    uint32_t check = crc(section, size);
    for (int i = 0; i < 4; i++) packet[5+size+i] = check >> (24-i*8);
    return emit(out, packet);
}

static int headers(Output *out) {
    static const unsigned char pat[] = {0,0xb0,13,0,1,0xc1,0,0,0,1,0xf0,0};
    static const unsigned char pmt[] = {2,0xb0,23,0,1,0xc1,0,0,0xe1,0,0xf0,0,
                                        0x1b,0xe1,0,0xf0,0,0x0f,0xe1,1,0xf0,0};
    if (!table(out, 0, pat, sizeof(pat)) || !table(out, MapPID, pmt, sizeof(pmt))) return 0;
    // Segment requests may arrive in any order. Signal counter resets without changing PTS or PCR.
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

static int findTrack(Track *track, int type) {
    unsigned char *p = track->packet;
    for (int i = 0; i < 128; i++) {
        if (i && readExact(track, p, Packet) != 1) return 0;
        int pos = payload(p);
        if (pos < 0) return 0;
        if (!(p[1] & 0x40) || pos == Packet) continue;
        pos += 1 + p[pos];
        if (pos + 12 > Packet || p[pos] != 2 || !(p[pos+1] & 0x80)) continue;
        int end = pos + 3 + ((p[pos+1] & 15) << 8) + p[pos+2];
        if (end > Packet || end < pos + 16) return 0;
        int pcr = ((p[pos+8] & 31) << 8) | p[pos+9];
        pos += 12 + ((p[pos+10] & 15) << 8) + p[pos+11];
        while (pos + 5 <= end-4) {
            if (p[pos] == type) {
                track->pid = ((p[pos+1] & 31) << 8) | p[pos+2];
                return track->pid > 0 && track->pid < 8191 && (type != 0x1b || pcr == track->pid);
            }
            pos += 5 + ((p[pos+3] & 15) << 8) + p[pos+4];
        }
        return 0;
    }
    return 0;
}

static int64_t timestamp(const unsigned char *p) {
    return ((int64_t)(p[0] & 14) << 29) | ((int64_t)p[1] << 22) |
           ((p[2] & 254) << 14) | (p[3] << 7) | (p[4] >> 1);
}

static int nextPacket(Track *track) {
    unsigned char *p = track->packet;
    for (;;) {
        int status = readExact(track, p, Packet);
        if (status != 1) return status;
        int pos = payload(p);
        if (pos < 0) return -1;
        if (((p[1] & 31) << 8 | p[2]) != track->pid) continue;
        if (!(p[1] & 0x40)) return track->available ? 1 : -1;
        if (pos + 14 > Packet || p[pos] || p[pos+1] || p[pos+2] != 1 ||
            (track->outputPID == VideoPID ? (p[pos+3] & 0xf0) != 0xe0 : (p[pos+3] & 0xe0) != 0xc0) ||
            !(p[pos+7] & 0x80) || p[pos+8] < 5 || pos+9+p[pos+8] > Packet) return -1;
        const unsigned char *pts = p+pos+9;
        if (!(pts[0] & pts[2] & pts[4] & 1)) return -1;
        track->time = timestamp(pts);
        int start = pos+9+p[pos+8];
        if (!track->available && track->outputPID == AudioPID) {
            if (start+2 > Packet || p[start] != 0xff || (p[start+1] & 0xf6) != 0xf0) return -1;
        } else if (track->outputPID == VideoPID) {
            // Reject a conflicting SPS even when the master advertises a compatible profile.
            for (int i = start; i+4 < Packet; i++) {
                if (!p[i] && !p[i+1] && p[i+2] == 1 && (p[i+3] & 31) == 7 &&
                    p[i+4] != 66 && p[i+4] != 77) return -1;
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
    int index = (p[2] >> 2) & 15;
    if (p[0] != 0xff || (p[1] & 0xf6) != 0xf0 || index >= 13 || (p[6] & 3)) return -1;
    if (audio->rate && audio->rate != rates[index]) return -1;
    audio->rate = rates[index];
    int size = ((p[3] & 3) << 11) | (p[4] << 3) | (p[5] >> 5);
    return size > 9 ? size : -1;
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
        if (pos < Packet && readExact(audio, packet+pos, Packet-pos) != 1) return TLBadAudio;
        if (!emit(out, packet)) return TLWriteFailed;
        remaining -= count;
    }
    unsigned ticks = 1024*90000 + audio->remainder;
    audio->time = (audio->time + ticks/audio->rate) & ClockMask;
    audio->remainder = ticks % audio->rate;
    return nextFrame(audio);
}

static int advance(Track *track, Output *out) {
    if (track->packed) return writeFrame(track, out);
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

static int64_t difference(int64_t a, int64_t b) {
    return (int64_t)((a-b+INT64_C(0x100000000)) & ClockMask) - INT64_C(0x100000000);
}

int TLCombine(TLReadBytes readBytes, void *video, void *audio, TLWriteBytes writeBytes, void *destination) {
    Track v = {.read=readBytes, .input=video, .outputPID=VideoPID};
    Track a = {.read=readBytes, .input=audio, .outputPID=AudioPID};
    Output out = {.write=writeBytes, .destination=destination};
    if (readExact(&v, v.packet, Packet) != 1 || !findTrack(&v, 0x1b) || nextPacket(&v) != 1) return TLBadVideo;
    v.available = 1;
    if (readExact(&a, a.packet, 10) != 1) return TLBadAudio;
    a.packed = !memcmp(a.packet, "ID3", 3);
    if (a.packed) {
        if (!packedTimestamp(&a)) return TLBadAudio;
        a.available = nextFrame(&a);
    } else {
        if (readExact(&a, a.packet+10, Packet-10) != 1 || !findTrack(&a, 0x0f)) return TLBadAudio;
        a.available = nextPacket(&a);
    }
    if (a.available <= 0) return TLBadAudio;
    int64_t skew = difference(v.time, a.time);
    if (skew < -45000 || skew > 45000) return TLBadTiming;
    int result = a.packed ? TLPairPackedAAC : TLPairTS;
    if (!writeBytes) return result;
    if (!headers(&out)) return TLWriteFailed;
    while (v.available || a.available) {
        Track *track = !a.available || (v.available && difference(v.time,a.time) <= 0) ? &v : &a;
        track->available = advance(track, &out);
        if (track->available < 0) return track->available == TLWriteFailed ? TLWriteFailed :
                                          track == &v ? TLBadVideo : TLBadAudio;
        skew = difference(v.time, a.time);
        if (skew < -90000 || skew > 90000) return TLBadTiming;
    }
    return flush(&out) ? result : TLWriteFailed;
}
