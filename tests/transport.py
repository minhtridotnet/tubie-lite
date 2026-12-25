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


def run(library, directory):
    video, audio, frames = generate(directory)
    callback = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p, c.c_int)
    combine = c.CDLL(library).TLCombine
    combine.argtypes = [callback, c.c_void_p, c.c_void_p, callback, c.c_void_p]
    combine.restype = c.c_int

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
        return output.getvalue()

    for kind, sound in [(1, audio), (2, packed_audio(frames, 126000))]:
        mux(video, sound, kind, True)
        data = mux(video, sound, kind)
        check_packets(data)
        assert mux(video, sound, kind) == data
        path = directory / "paired.ts"
        path.write_bytes(data)
        inspect(path)
    mux(video, packed_audio(frames, 900000), -3, True)
    mux(video, frames, -2, True)
    mux(video, audio[:-1], -2)
    mux(video, b"\0\0\0\x18ftyp" + bytes(512), -2, True)
    mux(audio, video, -1, True)
    print("Transport probe, synchronization, continuity and decoding checks passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        run(sys.argv[1], Path(temp))
