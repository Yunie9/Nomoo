"""Render a reviewable Cask from the verified stable release assets."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
if len(sys.argv) != 2:
    sys.exit("Usage: python3 scripts/homebrew-cask.py ASSET_DIRECTORY")
assets = Path(sys.argv[1]).resolve()
info = plistlib.loads((root / "Sources/Info.plist").read_bytes())
version = info["CFBundleShortVersionString"]
build = info["CFBundleVersion"]
if not re.fullmatch(r"\d+\.\d+\.\d+", version) or not re.fullmatch(r"[1-9]\d*", build):
    sys.exit("Invalid release version")
archive = assets / f"Nomoo-{version}-{build}-arm64.zip"
subprocess.run([sys.executable, "-I", root / "scripts/verify-package.py", archive],
               check=True, stdout=sys.stderr)
head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
manifest = (assets / "BuildInfo.txt").read_text().splitlines()
if f"nomoo.source.head={head}" not in manifest or "nomoo.channel=release" not in manifest:
    sys.exit("Check out the matching release commit")
digest = Path(f"{archive}.sha256").read_text().split()[0]
print(f'''cask "nomoo" do
  version "{version},{build}"
  sha256 "{digest}"

  url "https://github.com/Yunie9/Nomoo/releases/download/v#{{version.csv.first}}/Nomoo-#{{version.csv.first}}-#{{version.csv.second}}-arm64.zip"
  name "Nomoo"
  desc "Native terminal for coding agents"
  homepage "https://github.com/Yunie9/Nomoo"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Nomoo.app"
  binary "#{{appdir}}/Nomoo.app/Contents/Helpers/nomoo"
end''')
