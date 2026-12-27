"""Generate the bundle metadata, rounded app icons and Tubie Lite launch artwork."""
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

folder = pathlib.Path("Resources")
folder.mkdir(exist_ok=True)
artwork = pathlib.Path(__file__).parent
SVG = "http://www.w3.org/2000/svg"
ET.register_namespace("", SVG)
icon = ET.tostring(ET.parse(artwork / "icon.svg").getroot(), encoding="unicode")


def render(name, svg):
    subprocess.run(["rsvg-convert", "-o", folder / (name + ".png")],
                   input=svg.encode("utf-8"), check=True)


def tile(size, radius):
    # The launch screens embed the artwork directly in their SVG.
    return f"""<g transform="scale({size / 1024})">
        <clipPath id="corners">
            <rect width="1024" height="1024" rx="{1024 * radius}"/>
        </clipPath>
        <g clip-path="url(#corners)">{icon}</g>
    </g>"""


def image(name, width, height):
    # Match the proportions, colors and typography in tubie-ios/tools/gen_assets.py.
    short = min(width, height)
    size = int(short * 0.18)
    x, y = width // 2, int(height * 0.42)
    font_size = int(short * 0.06)
    baseline = y + size // 2 + int(size * 0.25) + round(font_size * 0.74)
    render(name, f"""<svg xmlns="{SVG}" width="{width}" height="{height}">
        <defs>
            <linearGradient id="background" x1="0" y1="0" x2="0" y2="1">
                <stop offset="0" stop-color="#eceef3"/>
                <stop offset="1" stop-color="#d6d9e2"/>
            </linearGradient>
        </defs>
        <rect width="100%" height="100%" fill="url(#background)"/>
        <g transform="translate({x - size // 2} {y - size // 2})">{tile(size, 0.22)}</g>
        <text x="{x}" y="{baseline}" text-anchor="middle" font-family="DejaVu Sans,Arial,sans-serif"
              font-weight="bold" font-size="{font_size}" fill="#464a56">Tubie Lite</text>
    </svg>""")


icons = {"Icon": 57, "Icon@2x": 114, "Icon-60@2x": 120, "Icon-60@3x": 180,
         "Icon-72": 72, "Icon-72@2x": 144, "Icon-76": 76, "Icon-76@2x": 152}

def render_icons():
    from PIL import Image, ImageDraw

    # Match tubie-ios: resize the full-bleed artwork and its alpha mask separately.
    lanczos = getattr(Image, "Resampling", Image).LANCZOS
    with tempfile.TemporaryDirectory() as directory:
        master = pathlib.Path(directory) / "master.png"
        subprocess.run(["rsvg-convert", "-w", "1024", "-h", "1024", "-o", master,
                        artwork / "icon.svg"], check=True)
        with Image.open(master) as source:
            ground = Image.new("RGBA", source.size, "white")
            base = Image.alpha_composite(ground, source.convert("RGBA")).convert("RGB")

    for name, size in icons.items():
        image = base.resize((size, size), lanczos).convert("RGBA")
        big = size * 4
        mask = Image.new("L", (big, big), 0)
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, big - 1, big - 1),
                                               radius=int(big * 0.1757), fill=255)
        image.putalpha(mask.resize((size, size), lanczos))
        image.save(folder / (name + ".png"))


def render_tabs():
    subprocess.run(["rsvg-convert", "-o", folder / "Placeholder.png", artwork / "placeholder.svg"], check=True)
    wide = (artwork / "placeholder.svg").read_text(encoding="utf-8")
    wide = wide.replace('viewBox="0 0 120 90" width="120" height="90"',
                        'viewBox="-20 0 160 90" width="320" height="180"')
    wide = wide.replace('<rect width="120" height="90"', '<rect x="-20" width="160" height="90"')
    render("PlaceholderWide", wide)
    for tab in sorted((artwork / "tabs").glob("*.svg")):
        for suffix, size in (("", "30"), ("@2x", "60")):
            name = "Tab" + tab.stem + suffix + ".png"
            subprocess.run(["rsvg-convert", "-w", size, "-h", size, "-o", folder / name, tab], check=True)


render_icons()
render_tabs()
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
            UIBackgroundModes=["audio"], UILaunchImages=phone, UISupportedInterfaceOrientations=orientations)
info["UILaunchImages~ipad"] = tablet
info["UISupportedInterfaceOrientations~ipad"] = orientations + ["UIInterfaceOrientationPortraitUpsideDown"]
(folder / "Info.plist").write_bytes(plistlib.dumps(info))
