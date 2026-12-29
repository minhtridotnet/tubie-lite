from pathlib import Path
import plistlib
import re
import struct
import zlib
from package import package_metadata

resources = Path("Resources")
info = plistlib.loads((resources / "Info.plist").read_bytes())
assert info["CFBundleIdentifier"] == "com.minhtridotnet.tubielite"
assert info["CFBundleVersion"] == package_metadata()["Version"]
assert info["UIBackgroundModes"] == ["audio"]
assert info["UIDeviceFamily"] == [1, 2] and info["MinimumOSVersion"] == "3.1.3"
assert "Copyright (c) 2026 Samcejko" in Path("LICENSE").read_text()
assert "Mbed TLS" in Path("THIRD-PARTY-NOTICES.md").read_text()
for file in [*Path("src").glob("*.[mh]"), *Path("tests").glob("*.m")]:
    source = file.read_text(encoding="utf-8")
    forbidden = r'\^|dispatch_|NSJSONSerialization|UICollectionView|@\s*[\[\{0-9]|@(?:YES|NO)\b|__weak'
    match = re.search(forbidden, source)
    assert not match, (file, match)
def check_png(name, size):
    png = (resources / (name+".png")).read_bytes()
    assert png[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack_from(">II", png, 16) == size
    assert png[24] == 8 and png[25] in (2, 6)
    # The SVG renderer can split larger images into multiple IDAT chunks.
    pixels = bytearray()
    pos = 8
    while pos < len(png):
        length = struct.unpack_from(">I", png, pos)[0]
        if png[pos+4:pos+8] == b"IDAT":
            pixels.extend(png[pos+8:pos+8+length])
        pos += length+12
    channels = 4 if png[25] == 6 else 3
    assert len(zlib.decompress(pixels)) == (size[0]*channels+1)*size[1], name
    return channels

for name, size in {"Default": (320,480), "Default@2x": (640,960), "Default-568h@2x": (640,1136),
                   "Default-667h@2x": (750,1334), "Default-736h@3x": (1242,2208),
                   "Default-Portrait~ipad": (768,1004), "Default-Landscape~ipad": (1024,748),
                   "Default-Portrait@2x~ipad": (1536,2008), "Default-Landscape@2x~ipad": (2048,1496)}.items():
    check_png(name, size)
icons = {"Icon": 57, "Icon@2x": 114, "Icon-60@2x": 120, "Icon-60@3x": 180,
         "Icon-72": 72, "Icon-72@2x": 144, "Icon-76": 76, "Icon-76@2x": 152}
assert set(info["CFBundleIconFiles"]) == {name + ".png" for name in icons}
for tab in ("Home", "Subscriptions", "Shorts", "Search", "Library"):
    icons["Tab" + tab] = 30
    icons["Tab" + tab + "@2x"] = 60
for name, size in icons.items():
    assert check_png(name, (size, size)) == 4, name
check_png("PlaceholderWide", (320, 180))
placeholder = (resources / "Placeholder.png").read_bytes()
assert placeholder[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack_from(">II", placeholder, 16) == (120, 90)
for key in ("UILaunchImages", "UILaunchImages~ipad"):
    for entry in info[key]:
        name = entry["UILaunchImageName"]
        width, height = map(int, entry["UILaunchImageSize"].strip("{}").split(","))
        if entry["UILaunchImageOrientation"] == "Landscape":
            width, height = height, width
        files = list(resources.glob(name+"@*x.png"))
        assert files
        for file in files:
            scale = int(file.stem.split("@")[-1][:-1])
            check_png(file.stem, (width*scale, height*scale))
print("Bundle metadata, icons, launch images, notices and source restrictions passed.")
