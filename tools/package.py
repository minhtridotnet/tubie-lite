"""Package the same SHA-1 signed Theos staging tree for both installers."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile


def package_metadata():
    fields = {}
    for line in Path("control").read_text(encoding="utf8").splitlines():
        key, separator, value = line.partition(":")
        if separator and key in ("Package", "Version", "Architecture"):
            fields[key] = value.strip()
    return fields


def deb_name(fields):
    return "{Package}_{Version}_{Architecture}.deb".format(**fields)


def build(stage):
    app = stage.resolve() / "Applications/TubieLite.app"
    output = Path("packages")
    output.mkdir(exist_ok=True)
    fields = package_metadata()
    name = "TubieLite-" + fields["Version"]
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        shutil.copytree(app, root / "Applications" / app.name)
        (root / "DEBIAN").mkdir()
        shutil.copy("control", root / "DEBIAN/control")
        subprocess.run(["dpkg-deb", "--root-owner-group", "-Zgzip", "--build", root, output / deb_name(fields)], check=True)
    with zipfile.ZipFile(output / (name+".ipa"), "w", zipfile.ZIP_DEFLATED) as archive:
        for file in sorted(app.rglob("*")):
            if file.is_file():
                archive.write(file, Path("Payload") / file.relative_to(app.parent))


if __name__ == "__main__":
    build(Path(sys.argv[1]))
