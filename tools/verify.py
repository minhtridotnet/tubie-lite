"""Verify each packaged slice, including the primary SHA-1 CodeDirectory."""
from pathlib import Path
import plistlib
import struct
import subprocess
import tempfile
import zipfile
from package import package_metadata, deb_name

def check(data):
    def word(pos):
        return struct.unpack_from(">I", data, pos)[0]

    assert word(0) == 0xcafebabe and word(4) == 2
    architectures = set()
    for i in range(2):
        cpu, subtype, offset, size, _ = struct.unpack_from(">5I", data, 8 + i*20)
        assert cpu == 12 and offset + size <= len(data)
        assert b"_UIGraphicsBeginImageContextWithOptions\0" not in data[offset:offset+size], "iOS 4-only UIKit import"
        architectures.add(subtype & 0xffffff)
        assert struct.unpack_from("<I", data, offset)[0] == 0xfeedface
        pos = offset + 28
        minimum = signature = None
        for _ in range(struct.unpack_from("<I", data, offset+16)[0]):
            cmd, length = struct.unpack_from("<II", data, pos)
            if cmd == 0x25:
                minimum = struct.unpack_from("<I", data, pos+8)[0]
            if cmd == 0x1d:
                signature = offset + struct.unpack_from("<I", data, pos+8)[0]
            if cmd in (0xc, 0x80000018):
                start = pos + struct.unpack_from("<I", data, pos+8)[0]
                name = data[start:pos+length].split(b"\0")[0]
                assert b"/usr/lib/swift" not in name and b"AVFoundation" not in name
            pos += length
        assert minimum == 0x030103, hex(minimum or 0)
        assert signature and word(signature) == 0xfade0cc0
        slots = {word(signature+12+8*n): signature+word(signature+16+8*n)
                 for n in range(word(signature+8))}
        directory = slots[0]
        assert word(directory) == 0xfade0c02 and data[directory+36:directory+38] == bytes([20, 1])
    assert architectures == {6, 9}

def bundle(read):
    info = plistlib.loads(read("Info.plist"))
    assert info["CFBundleIdentifier"] == "com.minhtridotnet.tubielite"
    assert info["CFBundleVersion"] == package_metadata()["Version"]
    assert info["UIBackgroundModes"] == ["audio"]
    assert info["UIDeviceFamily"] == [1, 2] and info["MinimumOSVersion"] == "3.1.3"
    for file in ["cacert.pem", "licenses/LICENSE", "licenses/MbedTLS.txt", "licenses/MPL-2.0.txt",
                 "licenses/THIRD-PARTY-NOTICES.md", "Default-568h@2x.png", "Default-736h@3x.png", "Placeholder.png", "PlaceholderWide.png"]:
        assert read(file)
    for tab in ("Home", "Subscriptions", "Shorts", "Search", "Library"):
        for suffix in ("", "@2x"):
            name = f"Tab{tab}{suffix}.png"
            assert read(name) == (Path("Resources") / name).read_bytes(), name
    executable = read("TubieLite")
    check(executable)
    return executable

if __name__ == "__main__":
    output = Path("packages")
    fields = package_metadata()
    assert fields["Package"] == "com.minhtridotnet.tubielite"
    assert fields["Architecture"] == "iphoneos-arm"
    deb = output / deb_name(fields)
    for key, expected in fields.items():
        assert subprocess.check_output(["dpkg-deb", "-f", deb, key]).decode().strip() == expected
    with tempfile.TemporaryDirectory() as temp:
        subprocess.run(["dpkg-deb", "-x", deb, temp], check=True)
        app = Path(temp) / "Applications/TubieLite.app"
        binary = bundle(lambda name: (app / name).read_bytes())
        assert (app / "TubieLite").stat().st_mode & 0o111
    with zipfile.ZipFile(output / ("TubieLite-" + fields["Version"] + ".ipa")) as archive:
        assert binary == bundle(lambda name: archive.read("Payload/TubieLite.app/" + name))
        assert archive.getinfo("Payload/TubieLite.app/TubieLite").external_attr >> 16 & 0o111
    print("Both packages contain armv6 and armv7 with iOS 3.1.3 and SHA-1 signatures.")
