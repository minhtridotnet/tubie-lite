"""Generate the bundle metadata and flat, opaque launch artwork."""
import pathlib
import plistlib
import struct
import subprocess
import sys
import zlib

folder = pathlib.Path("Resources")
folder.mkdir(exist_ok=True)


def chunk(name, data):
    return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))


def image(name, width, height):
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            u, v = (x - width / 2) / width, (y - height / 2) / width
            red = abs(u) < 0.09 and abs(v) < 0.063
            triangle = -0.025 < u < 0.035 and abs(v) < (0.035 - u) * 0.64
            rows.extend((255, 255, 255) if triangle or not red else (207, 30, 34))
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b"")
    (folder / (name + ".png")).write_bytes(data)


icons = {"Icon": 57, "Icon@2x": 114, "Icon-60@2x": 120, "Icon-60@3x": 180,
         "Icon-72": 72, "Icon-72@2x": 144, "Icon-76": 76, "Icon-76@2x": 152}

def render_icons():
    artwork = pathlib.Path(__file__).parent
    subprocess.run(["rsvg-convert", "-o", folder / "Placeholder.png", artwork / "placeholder.svg"], check=True)
    jobs = [(artwork / "icon.svg", name, size) for name, size in icons.items()]
    for tab in sorted((artwork / "tabs").glob("*.svg")):
        jobs.extend([(tab, "Tab" + tab.stem, 30), (tab, "Tab" + tab.stem + "@2x", 60)])
    for svg, name, size in jobs:
        subprocess.run(["rsvg-convert", "-w", str(size), "-h", str(size),
                        "-o", folder / (name + ".png"), svg], check=True)


render_icons()
if "--icons-only" in sys.argv:
    sys.exit(0)

launch = {"Default": (320, 480), "Default@2x": (640, 960),
          "Default-568h@2x": (640, 1136), "Default-Portrait~ipad": (768, 1004),
          "Default-Landscape~ipad": (1024, 748), "Default-Portrait@2x~ipad": (1536, 2008),
          "Default-Landscape@2x~ipad": (2048, 1496)}
for name, size in launch.items():
    image(name, *size)

phone, tablet = [], []
for name, scale, width, height, minimum, entries in [
    ("Default", 2, 320, 480, "7.0", phone),
    ("Default-568h", 2, 320, 568, "7.0", phone),
    ("Default-667h", 2, 375, 667, "8.0", phone),
    ("Default-736h", 3, 414, 736, "8.0", phone),
    ("Default-1024h", 2, 768, 1024, "7.0", tablet),
    ("Default-1112h", 2, 834, 1112, "10.3", tablet),
    ("Default-1366h", 2, 1024, 1366, "9.0", tablet),
]:
    for orientation in ["Portrait", "Landscape"]:
        landscape = orientation == "Landscape"
        if landscape and width < 414:
            continue
        base = name + ("-Landscape" if landscape else "")
        size = (height, width) if landscape else (width, height)
        for factor in ([1, 2] if width == 768 else [scale]):
            suffix = "" if factor == 1 else f"@{factor}x"
            if base + suffix not in launch:
                image(base + suffix, size[0]*factor, size[1]*factor)
        entries.append(dict(UILaunchImageName=base, UILaunchImageOrientation=orientation,
                            UILaunchImageMinimumOSVersion=minimum, UILaunchImageSize=f"{{{width}, {height}}}"))

orientations = ["UIInterfaceOrientation" + o for o in ("Portrait", "LandscapeLeft", "LandscapeRight")]
info = dict(CFBundleIdentifier="com.minhtridotnet.tubielite", CFBundleDisplayName="Tubie Lite",
            CFBundleName="TubieLite", CFBundleExecutable="TubieLite", CFBundlePackageType="APPL",
            CFBundleInfoDictionaryVersion="6.0", CFBundleVersion="0.1.0", CFBundleShortVersionString="0.1.0",
            CFBundleDevelopmentRegion="en", CFBundleSupportedPlatforms=["iPhoneOS"],
            CFBundleURLTypes=[dict(CFBundleURLName="com.minhtridotnet.tubielite", CFBundleURLSchemes=["tubie"])],
            CFBundleIconFiles=[name+".png" for name in icons], UIPrerenderedIcon=True,
            MinimumOSVersion="3.1.3", UIDeviceFamily=[1, 2], LSRequiresIPhoneOS=True,
            UILaunchImages=phone, UISupportedInterfaceOrientations=orientations)
info["UILaunchImages~ipad"] = tablet
info["UISupportedInterfaceOrientations~ipad"] = orientations + ["UIInterfaceOrientationPortraitUpsideDown"]
(folder / "Info.plist").write_bytes(plistlib.dumps(info))
