from pathlib import Path
import plistlib
import re
import struct
import zlib

resources = Path("Resources")
info = plistlib.loads((resources / "Info.plist").read_bytes())
assert info["CFBundleIdentifier"] == "com.minhtridotnet.tubielite"
assert info["CFBundleVersion"] == "0.1.0"
assert info["UIDeviceFamily"] == [1, 2] and info["MinimumOSVersion"] == "3.1.3"
assert "Copyright (c) 2026 Samcejko" in Path("LICENSE").read_text()
assert "Mbed TLS" in Path("THIRD-PARTY-NOTICES.md").read_text()
for file in [*Path("src").glob("*.[mh]"), *Path("tests").glob("*.m")]:
    source = file.read_text(encoding="utf-8")
    forbidden = r'\^|dispatch_|NSJSONSerialization|UICollectionView|@\s*[\[\{0-9]|@(?:YES|NO)\b|__weak'
    match = re.search(forbidden, source)
    assert not match, (file, match)
for name, size in {"Default": (320,480), "Default@2x": (640,960), "Default-568h@2x": (640,1136),
                   "Default-667h@2x": (750,1334), "Default-736h@3x": (1242,2208),
                   "Default-Portrait~ipad": (768,1004), "Default-Landscape~ipad": (1024,748),
                   "Default-Portrait@2x~ipad": (1536,2008), "Default-Landscape@2x~ipad": (2048,1496)}.items():
    png = (resources / (name+".png")).read_bytes()
    assert png[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack_from(">II", png, 16) == size
    length = struct.unpack_from(">I", png, 33)[0]
    assert len(zlib.decompress(png[41:41+length])) == (size[0]*3+1)*size[1]
icons = {"Icon": 57, "Icon@2x": 114, "Icon-60@2x": 120, "Icon-60@3x": 180,
         "Icon-72": 72, "Icon-72@2x": 144, "Icon-76": 76, "Icon-76@2x": 152}
assert set(info["CFBundleIconFiles"]) == {name + ".png" for name in icons}
for tab in ("Home", "Subscriptions", "Shorts", "Search", "Library"):
    icons["Tab" + tab] = 30
    icons["Tab" + tab + "@2x"] = 60
for name, size in icons.items():
    png = (resources / (name + ".png")).read_bytes()
    assert png[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack_from(">II", png, 16) == (size, size)
    if name.startswith("Tab"):
        assert png[25] == 6, name
placeholder = (resources / "Placeholder.png").read_bytes()
assert placeholder[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack_from(">II", placeholder, 16) == (120, 90)
for key in ("UILaunchImages", "UILaunchImages~ipad"):
    for entry in info[key]:
        name = entry["UILaunchImageName"]
        assert list(resources.glob(name+"@*x.png"))
print("Bundle metadata, icons, launch images, notices and source restrictions passed.")
