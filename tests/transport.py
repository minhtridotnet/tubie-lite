"""Exercise the streaming C muxer using a solid-color picture and silent AAC."""
import ctypes as c
import io
import json
import subprocess
import sys
import tempfile
from pathlib import Path


def generate(directory, codec="libx264"):
    def encode(source, *options):
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", source,
                        "-t", "2", *options], check=True)

    video = directory / "video.ts"
    audio = directory / "audio.ts"
    packed = directory / "audio.aac"
    profile = ["-profile:v", "baseline"] if codec == "libx264" else []
    encode("color=c=blue:s=320x180:r=25", "-c:v", codec, *profile,
           "-g", "25", "-bf", "0", "-f", "mpegts", str(video))
    encode("anullsrc=r=44100:cl=stereo", "-c:a", "aac", "-f", "mpegts", str(audio))
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(audio), "-c:a", "copy",
                    "-f", "adts", str(packed)], check=True)
    return video.read_bytes(), audio.read_bytes(), packed.read_bytes()


def inspect(path):
    metadata = subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(path)])
    tracks = json.loads(metadata)["streams"]
    assert [track["codec_name"] for track in tracks] == ["h264", "aac"]
    assert abs(float(tracks[0]["start_time"]) - float(tracks[1]["start_time"])) < 0.1
    assert all(float(track["duration"]) > 1.8 for track in tracks)
    subprocess.run(["ffmpeg", "-v", "error", "-xerror", "-i", str(path), "-f", "null", "-"], check=True)


def check_packets(data):
    assert len(data) % 188 == 0
    counters = {}
    for start in range(0, len(data), 188):
        packet = data[start:start+188]
        assert packet[0] == 0x47
        pid = int.from_bytes(packet[1:3], "big") & 8191
        if packet[3] & 32 and packet[4] and packet[5] & 128:
            counters.pop(pid, None)
        if packet[3] & 16:
            counter = packet[3] & 15
            if pid in counters:
                assert counter == (counters[pid] + 1) % 16
            counters[pid] = counter
    assert set(counters) == {0, 4096, 256, 257}


def packed_audio(frames, timestamp):
    data = b"com.apple.streaming.transportStreamTimestamp\0" + timestamp.to_bytes(8, "big")
    priv = b"PRIV" + len(data).to_bytes(4, "big") + b"\0\0" + data
    return b"ID3\x04\0\0" + len(priv).to_bytes(4, "big") + priv + frames


def section_crc(data):
    crc = 0xffffffff
    for byte in data:
        crc ^= byte << 24
        for _ in range(8):
            crc = ((crc << 1) ^ (0x04c11db7 if crc & 0x80000000 else 0)) & 0xffffffff
    return crc.to_bytes(4, "big")


def split_tables(data, separate_clock=False):
    """Split PAT and PMT, and optionally move each PCR to an adaptation-only packet."""
    output = bytearray()
    clocks = 0
    for start in range(0, len(data), 188):
        packet = bytearray(data[start:start+188])
        pid = int.from_bytes(packet[1:3], "big") & 8191
        if pid in (0, 4096):
            assert packet[1] & 64 and packet[4] == 0
            if pid == 4096 and separate_clock:
                packet[13:15] = b"\xe1\x02"
                end = 8 + ((packet[6] & 15) << 8) + packet[7]
                packet[end-4:end] = section_crc(packet[5:end-4])
            split = 8
            output.extend(packet[:3] + bytes([packet[3] | 32, 183-split, 0]))
            output.extend(b"\xff" * (182-split) + packet[4:4+split])
            output.extend(bytes([0x47, packet[1] & 31, packet[2], 0x10 | ((packet[3]+1) & 15)]))
            output.extend(packet[4+split:] + b"\xff" * split)
            continue
        if pid == 256 and separate_clock and packet[3] & 32 and packet[4] >= 7 and packet[5] & 16:
            output.extend(b"\x47\x01\x02\x20\xb7\x10" + packet[6:12] + b"\xff" * 176)
            packet[5] &= ~16
            packet[6:12] = b"\xff" * 6
            clocks += 1
        output.extend(packet)
    assert not separate_clock or clocks > 1
    return bytes(output)


def adaptation_before_video(data):
    pos = next(i for i in range(0, len(data), 188) if data[i+1:i+3] == b"\x41\x00")
    packet = b"\x47\x01\x00\x2f\xb7\x00" + b"\xff" * 182
    return data[:pos] + packet + data[pos:]


def clocks(data, pid=256):
    return [data[i+6:i+12] for i in range(0, len(data), 188)
            if int.from_bytes(data[i+1:i+3], "big") & 8191 == pid
            and data[i+3] & 32 and data[i+4] >= 7 and data[i+5] & 16]


def clock_base(raw):
    return int.from_bytes(raw[:5], "big") >> 7


def stamp(ticks, prefix):
    return bytes([prefix << 4 | ((ticks >> 29) & 14) | 1, (ticks >> 22) & 255,
                  ((ticks >> 14) & 254) | 1, (ticks >> 7) & 255, ((ticks << 1) & 255) | 1])


def video_without_clock(video, first, use_dts=False, delay=0):
    """Keep the original access units and rewrite only TS timing metadata."""
    result = bytearray(video)
    frames = 0
    for i in range(0, len(result), 188):
        if result[i+1:i+3] != b"\x41\x00":
            continue
        pos = i+4
        if result[i+3] & 32:
            pos += 1 + result[i+4]
            if result[i+4] and (frames < delay or not delay):
                result[i+5] &= ~16
        assert result[pos:pos+4] == b"\x00\x00\x01\xe0"
        pts = first + frames*3600
        add_dts = use_dts and frames == 0
        result[pos+9:pos+14] = stamp(pts, 3 if add_dts else 2)
        if add_dts:
            # Borrow five bytes of removed PCR space for the DTS field.
            assert result[i+4] >= 7 and not result[i+5] & 16
            result[i+4] -= 5
            result[pos-5:pos+9] = result[pos:pos+14]
            result[pos+2:pos+4] = b"\xc0\x0a"
            result[pos+9:pos+14] = stamp(pts-1800, 1)
        frames += 1
    assert frames == 50
    return bytes(result)


class VideoInfo(c.Structure):
    _fields_ = [(key, c.c_int) for key in (
        "legacy", "profile", "flags", "level", "width", "height", "cabac", "weighted_pred",
        "weighted_bipred", "groups", "interlaced", "sps_id", "has_pps", "allow_high"
    )] + [("fps", c.c_double)]


def check_profiles(transport, video, directory):
    read = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p, c.c_int)
    read_at = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_int64, c.c_void_p, c.c_int)
    transport.TLProbeVideoProfile.argtypes = [
        read, c.c_void_p, c.POINTER(c.c_int64), c.c_int, c.c_void_p, c.c_void_p, c.POINTER(VideoInfo)
    ]
    transport.TLInspectMP4.argtypes = [read_at, c.c_void_p, c.POINTER(VideoInfo)]

    def probe(data, expected, legacy=1, allow_high=0):
        source = io.BytesIO(data)

        @read
        def receive(_, target, length):
            part = source.read(min(length, 19))
            c.memmove(target, part, len(part))
            return len(part)

        info = VideoInfo(legacy=legacy, allow_high=allow_high)
        time = c.c_int64()
        status = transport.TLProbeVideoProfile(receive, None, c.byref(time), 0, None, None, c.byref(info))
        assert status == expected, (status, expected, bytes(info))
        return info

    assert probe(video, 1).height == 180
    assert probe(split_tables(video, True), 1).width == 320
    # Construct a small first access unit with Main Level 3.1 and a 320x180 cropped picture.
    tables = video[:next(i for i in range(0, len(video), 188) if video[i+1:i+3] == b"\x41\x00")]
    sps = bytes.fromhex("674d401f8c68141979f0101e1108d4")
    pps = bytes.fromhex("68ce3c80")
    start = b"\0\0\1"
    pes = start + b"\xe0\0\0\x80\x80\x05" + stamp(126000, 2)
    first = pes + start + sps + start + pps + start + b"\x65\x80"

    def packet(data, initial):
        size = 183-len(data)
        return bytes([0x47, 0x41 if initial else 1, 0, 0x30 if initial else 0x31,
                      size, 0]) + b"\xff"*(size-1) + data

    def stream(data, split):
        return tables + packet(data[:split], True) + packet(data[split:], False)

    for split in range(len(pes)+1, len(first)):
        info = probe(stream(first, split), 1)
        assert (info.profile, info.level, info.width, info.height) == (77, 31, 320, 180)
        assert info.has_pps and not info.cabac and not info.weighted_bipred
    for altered, key, value in [(b"\x68\xce\x7c\x80", "weighted_bipred", 1),
                                (b"\x68\xce\xbc\x80", "weighted_bipred", 2),
                                (b"\x68\xcf\x3c\x80", "weighted_pred", 1),
                                (b"\x68\xee\x3c\x80", "cabac", 1)]:
        data = stream(first.replace(pps, altered), first.index(pps)+2)
        assert getattr(probe(data, -12), key) == value
        assert getattr(probe(data, 1, legacy=0), key) == value
    assert probe(stream(first.replace(b"\x4d\x40", b"\x42\x00"), len(pes)+3), 1).profile == 66
    # High Profile, 8-bit 4:2:0, 1280x720 with fixed 30 fps VUI timing.
    high = bytes.fromhex("6764001face805005ba10000030001000003003c84")
    picture = stream(first.replace(sps, high), len(pes)+8)
    assert probe(picture, -12, legacy=0).profile == 100
    assert probe(picture, -12, legacy=1, allow_high=1).profile == 100
    info = probe(picture, 1, legacy=0, allow_high=1)
    assert (info.profile, info.width, info.height, info.fps) == (100, 1280, 720, 30)
    fast = high.replace(b"\x3c\x84", b"\x78\x84")
    assert probe(stream(first.replace(sps, fast), len(pes)+8), 1, legacy=0, allow_high=1).fps == 60
    probe(stream(first.replace(pps, b"\x68\xce"), len(pes)+1), -21)
    probe(stream(first.replace(pps, b""), len(pes)+1), -21)

    def mp4(data, expected, audio_only=False):
        offsets = []

        @read_at
        def receive(_, offset, target, length):
            if offset < 0 or offset+length > len(data):
                return 0
            offsets.append(offset)
            c.memmove(target, bytes(data[offset:offset+length]), length)
            return 1

        info = VideoInfo(legacy=1)
        status = transport.TLInspectMP4(receive, None, None if audio_only else c.byref(info))
        assert status == expected, (status, expected, offsets)
        return info, offsets

    for flags, expected in (("faststart", 1), ("use_metadata_tags", -23), ("frag_keyframe+empty_moov", -5)):
        path = directory / "audio.m4a"
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(directory / "audio.ts"),
                        "-vn", "-c:a", "copy", "-bsf:a", "aac_adtstoasc", "-movflags", flags,
                        str(path)], check=True)
        audio = path.read_bytes()
        mp4(audio, expected, audio_only=True)
        if expected == 1:
            mp4(audio.replace(b"mp4a", b"enca"), -11, audio_only=True)
            mp4(audio, -10)

    for flags in ("faststart", "use_metadata_tags", "frag_keyframe+empty_moov"):
        path = directory / "profile.mp4"
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(directory / "video.ts"),
                        "-i", str(directory / "audio.ts"), "-c", "copy", "-bsf:a", "aac_adtstoasc", "-movflags", flags,
                        str(path)], check=True)
        data = path.read_bytes()
        if flags.startswith("frag"):
            mp4(data, -5)
            continue
        info, offsets = mp4(data, 1)
        mp4(data, -23, audio_only=True)
        assert (info.width, info.height) == (320, 180)
        assert data.index(b"moov")-4 in offsets
        if flags == "faststart":
            assert data.index(b"moov") < data.index(b"mdat")
        else:
            assert data.index(b"moov") > data.index(b"mdat")
        mp4(data.replace(b"mp4a", b"enca"), -11)
        mp4(data.replace(b"esds", b"free"), -11)
        mp4(data[:data.index(b"avcC")+8], -21)
        mp4(data.replace(b"avcC", b"free"), -21)
        mp4(data[:8], -23)
        mp4(b"\xff"*16, -23)
        avcc = data.index(b"avcC")+4
        pos = avcc + 8 + int.from_bytes(data[avcc+6:avcc+8], "big")
        assert data[pos] == 1 and data[pos+3] & 31 == 8
        altered = bytearray(data)
        altered[pos+4:pos+6] = b"\xce\x7c"
        assert mp4(altered, -12)[0].weighted_bipred == 1


class Continuity(c.Structure):
    _fields_ = [
        ("valid", c.c_int), ("video_counter", c.c_int), ("audio_counter", c.c_int),
        ("table_counter", c.c_int), ("sequence", c.c_int64), ("next_audio", c.c_int64),
        ("first_audio", c.c_int64), ("adjustment", c.c_int64), ("rate", c.c_uint),
        ("remainder", c.c_uint), ("frames", c.c_uint), ("packet_error", c.c_char_p),
        ("pid", c.c_int), ("adaptation", c.c_int), ("payload_offset", c.c_int),
        ("video_pid", c.c_int), ("audio_pid", c.c_int), ("packet_flags", c.c_int),
        ("first_video_pts", c.c_int64), ("first_video_dts", c.c_int64), ("first_generated_pcr", c.c_int64),
    ]


def audio_timestamps(data):
    for i in range(0, len(data), 188):
        packet = data[i:i+188]
        if packet[1:3] != b"\x41\x01":
            continue
        pos = 5 + packet[4] if packet[3] & 32 else 4
        pts = packet[pos+9:pos+14]
        assert packet[pos:pos+4] == b"\0\0\1\xc0"
        yield ((pts[0] & 14) << 29) | (pts[1] << 22) | ((pts[2] & 254) << 14) | (pts[3] << 7) | (pts[4] >> 1)


def run(library, directory):
    video, audio, frames = generate(directory)
    callback = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p, c.c_int)
    transport = c.CDLL(library)
    check_profiles(transport, video, directory)
    extract = transport.TLExtractAAC
    extract.argtypes = [callback, c.c_void_p, callback, c.c_void_p]
    extract.restype = c.c_int

    def extract_audio(data, expected=1, cancel=False):
        source = io.BytesIO(data)
        output = io.BytesIO()

        @callback
        def read(_, target, length):
            chunk = source.read(min(13, length))
            c.memmove(target, chunk, len(chunk))
            return len(chunk)

        @callback
        def write(_, target, length):
            assert 9 < length <= 8191
            output.write(c.string_at(target, length))
            return not cancel

        result = extract(read, None, write, None)
        assert result == expected, (result, expected)
        return output.getvalue()

    assert extract_audio(audio) == frames
    assert extract_audio(split_tables(audio)) == frames
    assert extract_audio(packed_audio(frames, 126000)) == frames
    extract_audio(video, -11)
    extract_audio(packed_audio(frames[:-1], 126000), -7)
    extract_audio(audio, -4, cancel=True)
    combine = transport.TLCombine
    combine.argtypes = [callback, c.c_void_p, c.c_void_p, callback, c.c_void_p]
    combine.restype = c.c_int
    segment = transport.TLCombineSegment
    segment.argtypes = combine.argtypes + [c.POINTER(Continuity), c.c_int64, c.c_int]
    segment.restype = c.c_int
    high_segment = transport.TLCombineForProfile
    high_segment.argtypes = segment.argtypes + [c.c_int]
    high_segment.restype = c.c_int
    transport.TLProbeVideo.argtypes = [callback, c.c_void_p, c.POINTER(c.c_int64), c.c_int]
    transport.TLProbeAudio.argtypes = [callback, c.c_void_p, c.c_int64]

    produce = c.CFUNCTYPE(c.c_int, c.c_void_p, callback, c.c_void_p, c.POINTER(Continuity))
    stage = transport.TLStageSegment
    stage.argtypes = [c.c_void_p, produce, c.c_void_p, c.POINTER(Continuity), c.POINTER(c.c_longlong)]
    stage.restype = c.c_int
    libc = c.CDLL(None)
    libc.tmpfile.restype = c.c_void_p
    libc.fopen.argtypes = [c.c_char_p, c.c_char_p]
    libc.fopen.restype = c.c_void_p
    libc.fclose.argtypes = [c.c_void_p]
    libc.fread.argtypes = [c.c_void_p, c.c_size_t, c.c_size_t, c.c_void_p]
    libc.fread.restype = c.c_size_t

    def mux(left, right, expected, probe=False, state=None, sequence=0, discontinuity=False, storage=None,
            allow_high=False):
        inputs = [io.BytesIO(left), io.BytesIO(right)]
        output = io.BytesIO()

        @callback
        def read(index, buffer, count):
            chunk = inputs[index-1].read(min(97, count))
            c.memmove(buffer, chunk, len(chunk))
            return len(chunk)

        @callback
        def write(_, buffer, count):
            output.write(c.string_at(buffer, count))
            return 1

        if storage is not None:
            @produce
            def produce_segment(_, writer, destination, current):
                return segment(read, 1, 2, writer, destination, current, sequence, discontinuity)

            file = libc.tmpfile() if storage == "file" else libc.fopen(b"/dev/full", b"wb")
            assert file
            length = c.c_longlong()
            original = bytes(state)
            try:
                result = stage(file, produce_segment, None, c.byref(state), c.byref(length))
                if storage == "full":
                    assert result == -20 and not length.value and bytes(state) == original
                    inputs[0].seek(0)
                    inputs[1].seek(0)
                    result = segment(read, 1, 2, write, None, c.byref(state), sequence, discontinuity)
                elif result > 0:
                    buffer = c.create_string_buffer(length.value + 1)
                    assert libc.fread(buffer, 1, len(buffer), file) == length.value
                    output.write(buffer.raw[:length.value])
                else:
                    assert bytes(state) == original and not length.value
            finally:
                libc.fclose(file)
        elif allow_high:
            result = high_segment(read, 1, 2, write, None, None, sequence, discontinuity, 1)
        elif state is None:
            result = combine(read, 1, 2, callback() if probe else write, None)
        else:
            result = segment(read, 1, 2, write, None, c.byref(state), sequence, discontinuity)
        assert result == expected, (result, expected)
        if probe:
            assert not output.tell()
            if expected > 0:
                assert inputs[0].tell() < len(left)
            inputs[0].seek(0)
            inputs[1].seek(0)
            time = c.c_int64()
            result = transport.TLProbeVideo(read, 1, c.byref(time), 0)
            if result > 0:
                result = transport.TLProbeAudio(read, 2, time)
            else:
                assert not inputs[1].tell()
            assert result == expected, (result, expected)
        return output.getvalue()

    for picture, sound, kind in [(video, audio, 1), (video, packed_audio(frames, 126000), 2),
                                  (adaptation_before_video(video), audio, 1),
                                  (split_tables(video, True), split_tables(audio), 1)]:
        mux(picture, sound, kind, True)
        data = mux(picture, sound, kind)
        check_packets(data)
        assert not clocks(data, 257)
        assert clocks(data) == (clocks(picture, 258) or clocks(picture))
        assert mux(picture, sound, kind) == data
        assert extract_audio(data) == frames
        path = directory / "paired.ts"
        path.write_bytes(data)
        inspect(path)
    sound = packed_audio(frames, 126000)
    normal = mux(video, sound, 2)
    empty = b"\x47\x01\x00\x30\xb7\x00" + b"\xff"*182
    assert mux(video + empty, sound, 2) == normal
    assert mux(video[:len(video)//188//2*188] + empty + video[len(video)//188//2*188:], sound, 2) == normal
    clock = b"\x47\x01\x00\x30\xb7\x10" + clocks(video)[-1] + b"\xff"*176
    clocked = mux(video + clock, sound, 2)
    assert clocks(clocked) == clocks(normal) + [clocks(video)[-1]]
    check_packets(clocked)
    for padding in (b"\0", b"\xff"):
        assert mux(video + padding*188, sound, 2) == normal
        assert mux(video + padding*319, sound, 2) == normal
        assert mux(video, sound + padding*31, 2) == normal
    for damaged, reason in [(bytes(188) + video[:188], b"sync"),
                            (b"\xff"*188 + video[:188], b"sync"),
                            (b"\x47\x01\x00\x90" + bytes(184), b"scrambled"),
                            (b"\x47\x81\x00\x10" + bytes(184), b"transport error"),
                            (b"\x47\x01\x00\x30\xff" + bytes(183), b"adaptation"),
                            (empty[:-1] + b"\0", b"adaptation"),
                            (b"\x47\x41" + empty[2:], b"adaptation"),
                            (clock[:10] + b"\0" + clock[11:], b"adaptation"),
                            (b"\x47\x41\x00\x10" + bytes(184), b"PES header")]:
        broken = Continuity()
        mux(video + damaged, sound, -8, state=broken)
        assert not broken.valid and broken.packet_error == reason, (reason, broken.packet_error, broken.pid)
        if reason == b"sync":
            assert broken.pid == -1

    state = Continuity()
    first = mux(video, sound, 2, state=state, sequence=9)
    assert state.valid and state.frames == len(list(audio_timestamps(first)))
    assert state.first_video_pts == state.first_video_dts == 126000
    assert state.first_generated_pcr == -1
    next_pts = state.next_audio
    second_video = video_without_clock(video, next_pts)
    second = mux(second_video, packed_audio(frames, next_pts+1), 2, state=state, sequence=10)
    assert state.adjustment == -1 and next(audio_timestamps(second)) == next_pts
    assert state.first_video_pts == state.first_video_dts == state.first_generated_pcr == next_pts
    check_packets(first + second)
    for storage in ("file", "full"):
        staged = Continuity()
        assert mux(video, sound, 2, state=staged, sequence=9, storage="file") == first
        assert mux(second_video, packed_audio(frames, next_pts+1), 2,
                   state=staged, sequence=10, storage=storage) == second
        assert bytes(staged) == bytes(state)
        assert not mux(video[:188], sound, -9, state=staged, sequence=11, storage="file")
    assert second[3] & 15 == 1
    assert first[2*188+5] & 128 and not second[2*188+5] & 128
    for number, reset, jitter in [(11, False, 500), (13, False, 1), (14, True, 1)]:
        pts = state.next_audio
        data = mux(video_without_clock(video, pts), packed_audio(frames, pts+jitter), 2,
                   state=state, sequence=number, discontinuity=reset)
        assert not state.adjustment and next(audio_timestamps(data)) == pts+jitter
        if number != 11:
            assert data[2*188+5] & 128 and not data[3] & 15
        check_packets(data)
    mux(video, packed_audio(frames, 900000), -3, True)
    mux(video, frames, -13, True)
    mux(video, audio[:-1], -7)
    mux(video, b"\0\0\0\x18ftyp" + bytes(512), -5, True)
    for box in (b"ftyp", b"styp", b"moof", b"sidx"):
        mux(b"\0\0\0\x18" + box + bytes(512), audio, -5, True)
    mux(b"unexpected response", audio, -6, True)
    mux(video[:100], audio, -7, True)
    mux(video[:188] + bytes(188), audio, -8, True)
    mux(video[:188], audio, -9, True)
    mux(video[:188] + b"\x47\x1f\xff\x10" + b"\xff"*184, audio, -9, True)
    clocked = split_tables(video, True)
    missing_clock = b"".join(clocked[i:i+188] for i in range(0, len(clocked), 188)
                             if clocked[i+1:i+3] != b"\x01\x02")
    assert clocks(audio), "The source audio must contain PCRs to test their removal"
    for picture in (missing_clock, video_without_clock(video, 126000)):
        mux(picture, audio, 1, True)
        data = mux(picture, audio, 1)
        check_packets(data)
        assert [clock_base(p) for p in clocks(data)] == [126000 + n*3600 for n in range(50)]
        assert not clocks(data, 257)
        path.write_bytes(data)
        inspect(path)
    delayed = video_without_clock(video, 126000, delay=1)
    # FFmpeg can space PCRs over several frames. Count actual PES starts before
    # the first source PCR instead of assuming a clock on the second frame.
    source = clocks(delayed)
    assert source
    before = 0
    for i in range(0, len(delayed), 188):
        packet = delayed[i:i+188]
        if packet[1:3] != b"\x41\x00":
            continue
        if clocks(packet):
            break
        before += 1
    assert before >= 1
    output = clocks(mux(delayed, audio, 1))
    assert [clock_base(p) for p in output[:before]] == [126000 + n*3600 for n in range(before)]
    assert output[before:] == source
    dts = video_without_clock(video, 126000, use_dts=True)
    assert [clock_base(p) for p in clocks(mux(dts, audio, 1))] == [124200] + [126000 + n*3600 for n in range(1, 50)]
    wrap = (1 << 33) - 3600
    wrapped = mux(video_without_clock(video, wrap), packed_audio(frames, wrap), 2)
    assert [clock_base(p) for p in clocks(wrapped)][:3] == [wrap, 0, 3600]
    dts_pos = dts.index(b"\x00\x00\x01\xe0") + 14
    mux(dts[:dts_pos] + b"\x00" + dts[dts_pos+1:], audio, -13, True)
    mux(audio, video, -10, True)
    mux(video, video, -11, True)
    sps = video.index(b"\x00\x00\x01\x67") + 4
    mux(video[:sps] + b"\x64" + video[sps+1:], audio, -12, True)
    # Use a real High Profile stream to check that the opt-in muxer preserves its final AAC frame.
    hd = directory / "hd.ts"
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "color=c=blue:s=1280x720:r=30",
                    "-t", "2", "-c:v", "libx264", "-profile:v", "high", "-bf", "0", "-f", "mpegts", str(hd)],
                   check=True)
    hd_video = hd.read_bytes()
    mux(hd_video, audio, -12)
    hd_pair = mux(hd_video, audio, 1, allow_high=True)
    assert extract_audio(hd_pair) == frames
    check_packets(hd_pair)
    pes = video.index(b"\x00\x00\x01\xe0")
    mux(video[:pes+7] + b"\x00" + video[pes+8:], audio, -13, True)
    print("Transport probe, synchronization, continuity and decoding checks passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        run(sys.argv[1], Path(temp))
