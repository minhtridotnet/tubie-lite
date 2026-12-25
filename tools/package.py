"""Package the same SHA-1 signed Theos staging tree for both installers."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

stage = Path(sys.argv[1]).resolve()
app = stage / "Applications/TubieLite.app"
output = Path("packages")
output.mkdir(exist_ok=True)
name = "TubieLite-0.1.0"
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    shutil.copytree(app, root / "Applications" / app.name)
    (root / "DEBIAN").mkdir()
    shutil.copy("control", root / "DEBIAN/control")
    subprocess.run(["dpkg-deb", "--root-owner-group", "-Zgzip", "--build", root, output / (name+".deb")], check=True)
with zipfile.ZipFile(output / (name+".ipa"), "w", zipfile.ZIP_DEFLATED) as archive:
    for file in sorted(app.rglob("*")):
        if file.is_file():
            archive.write(file, Path("Payload") / file.relative_to(app.parent))
