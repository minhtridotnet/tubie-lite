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


def clocks(data):
    return [data[i+6:i+12] for i in range(0, len(data), 188)
            if data[i+3] & 32 and data[i+4] >= 7 and data[i+5] & 16]


def run(library, directory):
    video, audio, frames = generate(directory)
    callback = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p, c.c_int)
    transport = c.CDLL(library)
    combine = transport.TLCombine
    combine.argtypes = [callback, c.c_void_p, c.c_void_p, callback, c.c_void_p]
    combine.restype = c.c_int
    transport.TLProbeVideo.argtypes = [callback, c.c_void_p, c.POINTER(c.c_int64), c.c_int]
    transport.TLProbeAudio.argtypes = [callback, c.c_void_p, c.c_int64]

    def mux(left, right, expected, probe=False):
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

        result = combine(read, 1, 2, callback() if probe else write, None)
        assert result == expected, (result, expected)
        if probe:
            assert not output.tell() and inputs[0].tell() < len(left)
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
        assert clocks(data) == clocks(picture)
        assert mux(picture, sound, kind) == data
        path = directory / "paired.ts"
        path.write_bytes(data)
        inspect(path)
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
    mux(missing_clock, audio, -14, True)
    mux(audio, video, -10, True)
    mux(video, video, -11, True)
    sps = video.index(b"\x00\x00\x01\x67") + 4
    mux(video[:sps] + b"\x64" + video[sps+1:], audio, -12, True)
    pes = video.index(b"\x00\x00\x01\xe0")
    mux(video[:pes+7] + b"\x00" + video[pes+8:], audio, -13, True)
    print("Transport probe, synchronization, continuity and decoding checks passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        run(sys.argv[1], Path(temp))
