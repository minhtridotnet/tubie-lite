#include "Transport.h"
#include <string.h>

// Unescape just the parameter set, never the compressed picture data.
typedef struct {
    unsigned char bytes[1024];
    int size, bit, invalid;
} Bits;

static unsigned bits(Bits *b, int count) {
    unsigned value = 0;
    if (b->bit + count > b->size * 8) {
        b->invalid = 1;
        return 0;
    }
    while (count--) {
        int pos = b->bit++;
        value = (value << 1) | ((b->bytes[pos/8] >> (7-pos%8)) & 1);
    }
    return value;
}

static unsigned ue(Bits *b) {
    int zeros = 0;
    while (!bits(b, 1)) {
        if (b->invalid || ++zeros > 24) {
            b->invalid = 1;
            return 0;
        }
    }
    return (1u << zeros) - 1 + bits(b, zeros);
}

static int highProfile(Bits *b) {
    // Only 8-bit 4:2:0 is supported. Skip optional scaling matrices with bounded reads.
    if (ue(b) != 1 || ue(b) || ue(b)) return 0;
    bits(b, 1);
    if (bits(b, 1)) {
        for (int i = 0; i < 8; i++) {
            if (!bits(b, 1)) continue;
            int last = 8, next = 8;
            for (int j = 0; j < (i < 6 ? 16 : 64); j++) {
                if (next) {
                    unsigned code = ue(b);
                    int delta = code & 1 ? (int)(code+1)/2 : -(int)code/2;
                    next = (last + delta + 256) & 255;
                }
                if (next) last = next;
            }
        }
    }
    return !b->invalid;
}

static double frameRate(Bits *b) {
    if (!bits(b, 1)) return 0;
    if (bits(b, 1) && bits(b, 8) == 255) {
        bits(b, 16);
        bits(b, 16);
    }
    if (bits(b, 1)) bits(b, 1);
    if (bits(b, 1)) {
        bits(b, 4);
        if (bits(b, 1)) bits(b, 24);
    }
    if (bits(b, 1)) {
        ue(b);
        ue(b);
    }
    if (!bits(b, 1)) return 0;
    unsigned units = bits(b, 32), scale = bits(b, 32);
    int fixed = bits(b, 1);
    return !b->invalid && fixed && units ? scale / (2.0 * units) : 0;
}

static int sequence(Bits *b, TLVideoInfo *info) {
    info->profile = (int)bits(b, 8);
    info->flags = (int)bits(b, 8);
    info->level = (int)bits(b, 8);
    if (b->invalid) return TLNoParameters;
    if (info->profile != 66 && info->profile != 77 &&
        !(info->profile == 100 && info->allowHigh && !info->legacy)) return TLBadProfile;
    info->spsID = (int)ue(b);
    if (info->spsID > 31) return TLNoParameters;
    if (info->profile == 100 && !highProfile(b)) return TLBadProfile;
    if (ue(b) > 12) return TLNoParameters;
    unsigned order = ue(b);
    if (!order) {
        if (ue(b) > 12) return TLNoParameters;
    } else if (order == 1) {
        bits(b, 1);
        ue(b);
        ue(b);
        unsigned count = ue(b);
        if (count > 255) return TLNoParameters;
        while (count--) ue(b);
    } else if (order != 2) return TLNoParameters;
    ue(b);
    bits(b, 1);
    unsigned width = ue(b)+1;
    unsigned height = ue(b)+1;
    info->interlaced = !bits(b, 1);
    if (info->interlaced) bits(b, 1);
    bits(b, 1);
    unsigned left = 0, right = 0, top = 0, bottom = 0;
    if (bits(b, 1)) {
        left = ue(b);
        right = ue(b);
        top = ue(b);
        bottom = ue(b);
    }
    if (b->invalid || width > 256 || height > 256 ||
        left+right >= width*8 || top+bottom >= height*8) return TLNoParameters;
    info->width = (int)(width*16 - (left+right)*2);
    info->height = (int)((height*16 - (top+bottom)*2) * (1+info->interlaced));
    info->fps = frameRate(b);
    if (info->legacy && info->interlaced) return TLBadProfile;
    return 1;
}

static int picture(Bits *b, TLVideoInfo *info) {
    if (!info->width || ue(b) > 255 || (int)ue(b) != info->spsID) return TLNoParameters;
    info->cabac = (int)bits(b, 1);
    bits(b, 1);
    info->groups = (int)ue(b);
    if (b->invalid) return TLNoParameters;
    if (info->groups) return info->legacy ? TLBadProfile : TLNoParameters;
    if (ue(b) > 31 || ue(b) > 31) return TLNoParameters;
    info->weightedPred = (int)bits(b, 1);
    info->weightedBipred = (int)bits(b, 2);
    if (b->invalid || info->weightedBipred == 3) return TLNoParameters;
    info->hasPPS = 1;
    if (info->legacy && (info->cabac || info->weightedPred || info->weightedBipred))
        return TLBadProfile;
    return 1;
}

int TLVideoParameter(TLVideoInfo *info, const unsigned char *nal, size_t size) {
    if (size < 2 || size > 1024 || (nal[0] & 128)) return TLNoParameters;
    Bits b = {0};
    int zeros = 0;
    for (size_t i = 1; i < size; i++) {
        if (zeros == 2 && nal[i] == 3) {
            zeros = 0;
            continue;
        }
        b.bytes[b.size++] = nal[i];
        zeros = nal[i] ? 0 : zeros+1;
    }
    if ((nal[0] & 31) == 7) return sequence(&b, info);
    if ((nal[0] & 31) == 8) return picture(&b, info);
    return TLNoParameters;
}

static uint32_t big32(const unsigned char *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

// Read only box headers and a bounded avcC, including when moov follows a large mdat.
typedef struct {
    int64_t start, end;
    char type[4];
} Box;

static int box(TLReadAt read, void *source, int64_t offset, int64_t end, Box *result) {
    unsigned char header[16];
    if (end-offset < 8 || !read(source, offset, header, 8)) return 0;
    uint64_t size = big32(header);
    int length = 8;
    if (size == 1) {
        if (end-offset < 16 || !read(source, offset+8, header+8, 8)) return 0;
        size = ((uint64_t)big32(header+8) << 32) | big32(header+12);
        length = 16;
    }
    if (size < (unsigned)length || size > (uint64_t)(end-offset)) return 0;
    result->start = offset + length;
    result->end = offset + (int64_t)size;
    memcpy(result->type, header+4, 4);
    return 1;
}

static int child(TLReadAt read, void *source, Box parent, const char *type, Box *result) {
    int64_t pos = parent.start;
    for (int i = 0; i < 64 && pos < parent.end; i++) {
        if (!box(read, source, pos, parent.end, result)) return 0;
        if (!memcmp(result->type, type, 4)) return 1;
        pos = result->end;
    }
    return 0;
}

static int configuration(TLReadAt read, void *source, Box avcc, TLVideoInfo *info) {
    unsigned char bytes[2048];
    int64_t size = avcc.end - avcc.start;
    if (size < 7 || size > (int64_t)sizeof(bytes) || !read(source, avcc.start, bytes, (int)size) ||
        bytes[0] != 1 || (bytes[5] & 31) != 1) return TLNoParameters;
    int pos = 6;
    for (int type = 7; type <= 8; type++) {
        if (type == 8 && (pos >= size || bytes[pos++] != 1)) return TLNoParameters;
        if (pos+2 > size) return TLNoParameters;
        int length = (bytes[pos] << 8) | bytes[pos+1];
        pos += 2;
        if (length < 2 || pos+length > size || (bytes[pos] & 31) != type) return TLNoParameters;
        int status = TLVideoParameter(info, bytes+pos, (size_t)length);
        if (status < 0) return status;
        pos += length;
    }
    return 1;
}

// MPEG-4 descriptors have a tag followed by up to four base-128 length bytes.
static int descriptor(const unsigned char *bytes, int end, int *pos, int tag) {
    if (*pos >= end || bytes[(*pos)++] != tag) return -1;
    unsigned length = 0;
    for (int i = 0; i < 4 && *pos < end; i++) {
        unsigned byte = bytes[(*pos)++];
        length = (length << 7) | (byte & 127);
        if (!(byte & 128)) return length <= (unsigned)(end-*pos) ? *pos + (int)length : -1;
    }
    return -1;
}

static int aac(TLReadAt read, void *source, Box entry) {
    Box esds;
    unsigned char bytes[256];
    if (entry.end-entry.start < 28) return 0;
    entry.start += 28;
    if (!child(read, source, entry, "esds", &esds)) return 0;
    int64_t size = esds.end-esds.start;
    if (size < 8 || size > (int64_t)sizeof(bytes) || !read(source, esds.start, bytes, (int)size)) return 0;
    int pos = 4;
    int end = descriptor(bytes, (int)size, &pos, 3);
    if (end-pos < 3 || (bytes[pos+2] & 0xe0)) return 0;
    pos += 3;
    end = descriptor(bytes, end, &pos, 4);
    if (end-pos < 13 || bytes[pos] != 0x40) return 0;
    pos += 13;
    end = descriptor(bytes, end, &pos, 5);
    if (end <= pos) return 0;
    int object = bytes[pos] >> 3;
    return object == 2 || object == 5;
}

int TLInspectMP4(TLReadAt read, void *source, TLVideoInfo *info) {
    Box root = {0, INT64_MAX, {0}}, moov, entry;
    if (!box(read, source, 0, root.end, &entry) || memcmp(entry.type, "ftyp", 4)) return TLBadMP4;
    root.start = entry.end;
    // AudioFileStream needs the sample tables before the first media payload.
    if (!info) {
        int64_t pos = root.start;
        for (int i = 0; i < 16; i++) {
            if (!box(read, source, pos, root.end, &entry) || !memcmp(entry.type, "mdat", 4)) return TLBadMP4;
            if (!memcmp(entry.type, "moov", 4)) break;
            pos = entry.end;
        }
        if (memcmp(entry.type, "moov", 4)) return TLBadMP4;
    }
    if (!child(read, source, root, "moov", &moov) || moov.end-moov.start > 256*1024) return TLBadMP4;
    int video = 0, audio = 0, profile = 1;
    for (int64_t pos = moov.start; pos < moov.end;) {
        Box track, desc, avcc;
        if (!box(read, source, pos, moov.end, &track)) return TLBadMP4;
        pos = track.end;
        if (!memcmp(track.type, "mvex", 4)) return TLMP4;
        if (memcmp(track.type, "trak", 4)) continue;
        if (!child(read, source, track, "mdia", &desc) ||
            !child(read, source, desc, "minf", &desc) ||
            !child(read, source, desc, "stbl", &desc) ||
            !child(read, source, desc, "stsd", &desc) || desc.end-desc.start < 16 ||
            !box(read, source, desc.start+8, desc.end, &entry)) return TLBadMP4;
        if (!memcmp(entry.type, "mp4a", 4) && aac(read, source, entry)) audio = 1;
        if (memcmp(entry.type, "avc1", 4)) continue;
        if (!info || video || entry.end-entry.start < 78) return TLBadMP4;
        entry.start += 78;
        if (!child(read, source, entry, "avcC", &avcc)) return TLNoParameters;
        profile = configuration(read, source, avcc, info);
        if (profile < 0 && profile != TLBadProfile) return profile;
        video = 1;
    }
    return info && !video ? TLNoVideo : !audio ? TLNoAudio : profile;
}
