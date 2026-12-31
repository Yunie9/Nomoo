#!/bin/sh
# macOS checks that need neither GhosttyKit nor a logged-in desktop.
set -eu
cd "$(dirname "$0")/.."

if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != --static ]; }; then
    echo 'Usage: sh scripts/ci.sh [--static]' >&2
    exit 2
fi

echo 'Checking project metadata, scripts and bundled notices'
for script in scripts/*.sh Tests/*.sh brand/export.sh benchmarks/history.sh; do sh -n "$script"; done
plutil -lint Sources/Info.plist Sources/*.lproj/*.strings Nomoo.xcodeproj/project.pbxproj
. ./scripts/ghostty-version.sh
python3 -I - "$ghostty_version" <<'PY'
import json
from pathlib import Path
import plistlib
import struct
import sys
import xml.etree.ElementTree as ET

for name in ("CLI/Package.resolved", "Build/Markdown/package.json", "Build/Markdown/package-lock.json",
             "Build/Monaco/package.json", "Build/Monaco/package-lock.json",
             "docs/schemas/settings.schema.json", "docs/schemas/keybindings.schema.json",
             "brand/AppIcon.appiconset/Contents.json"):
    with open(name, encoding="utf-8") as file:
        try:
            json.load(file)
        except ValueError as error:
            raise SystemExit(f"{name}: {error}")
ET.parse("Nomoo.xcodeproj/xcshareddata/xcschemes/Nomoo.xcscheme")
for script in Path("scripts").glob("*.py"):
    compile(script.read_bytes(), str(script), "exec")

info = plistlib.loads(Path("Sources/Info.plist").read_bytes())
config = Path("Build/Nomoo.xcconfig").read_text()
if (info["NomooGhosttyVersion"] != sys.argv[1] or f"ghostty-{sys.argv[1]}/macos/" not in config or
        info["CFBundleIdentifier"] != "dev.nomoo.preview" or
        f"PRODUCT_BUNDLE_IDENTIFIER = {info['CFBundleIdentifier']}" not in config):
    raise SystemExit("Ghostty pin or development identity differs between the app and Xcode")

icons = Path("brand/AppIcon.appiconset")
inputs = Path("Build/IconInputs.xcfilelist").read_text().splitlines()
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        icon = icons / f"icon_{size}x{size}@{scale}x.png"
        with icon.open("rb") as file:
            header = file.read(24)
        if (f"$(PROJECT_DIR)/{icon}" not in inputs or not header.startswith(b"\x89PNG\r\n\x1a\n") or
                header[16:24] != struct.pack(">II", size * scale, size * scale)):
            raise SystemExit(f"Invalid or undeclared Xcode icon input: {icon}")
PY
(cd "third-party/ghostty-$ghostty_version" && shasum -a 256 -c --quiet SHA256SUMS)
python3 -I scripts/check-doc-links.py
if [ "$#" -eq 1 ]; then exit 0; fi

sh Tests/release.sh
python3 -I Tests/distribution.py
sh Tests/engine.sh

mkdir -p .build/ci
work=$(mktemp -d "$PWD/.build/ci/checks.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ci/module-cache"

echo 'Building CLI from CLI/Package.resolved'
swift build --package-path CLI --scratch-path .build/ci/cli --cache-path .build/swiftpm/cache \
    --config-path .build/ci/config --security-path .build/ci/security \
    --force-resolved-versions --product nomoo -j 3

# These commands must work offline, even when run inside an active Nomoo tab.
cli=.build/ci/cli/debug/nomoo
export NOMOO_SOCKET_PATH="$work/no-server"
"$cli" --help >/dev/null
"$cli" schema --json > "$work/schema.json"
"$cli" help terminal --json > "$work/terminal.json"
python3 -I - "$work" <<'PY'
import json
from pathlib import Path
import sys

def reply(name):
    value = json.loads((Path(sys.argv[1]) / name).read_text(encoding="utf-8"))
    if value["ok"] is not True or value["api"] != 2:
        raise SystemExit(f"Unexpected CLI response in {name}")
    return value["data"]

schema = reply("schema.json")
terminal = reply("terminal.json")
if not {"workspace", "desk", "tab", "pane", "session"} <= set(schema["types"]):
    raise SystemExit("Missing objects in CLI schema")
if terminal["command"] != "terminal" or terminal["exitCodes"] != schema["exitCodes"]:
    raise SystemExit("CLI terminal help and schema disagree")
print("PASS offline CLI help and schema")
PY

run_smoke() {
    name=$1
    shift
    echo "Running $name"
    swiftc -j 3 -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
        "$@" "Tests/$name.swift" -o "$work/$name"
    "$work/$name"
}

run_smoke TerminalTitleSmoke Sources/TerminalTitle.swift
run_smoke ProfileSmoke CLI/Shared/*.swift
run_smoke EditorSettingsSmoke Sources/FileEditorPreferences.swift Sources/FileLocation.swift Sources/FileReference.swift
run_smoke WorkspaceStoreSmoke Sources/FileLocalization.swift Sources/FileLocation.swift Sources/FileIO.swift \
    Sources/WorkspaceState.swift Sources/WorkspaceStore.swift Sources/WorkspacePersistence.swift
python3 -I Tests/zsh_history.py
run_smoke ConfigurationFileSmoke Sources/WindowGlass.swift Sources/File*.swift Sources/QuickNavigation.swift \
    CLI/Shared/WorkspaceRootResolver.swift CLI/Shared/NomooProfile.swift Sources/AppSettings.swift Sources/ConfigurationDocuments.swift \
    Sources/WorkspaceState.swift Sources/AppearanceSettings.swift Sources/TerminalConfig.swift \
    Sources/TerminalAppearance.swift Sources/DocumentPane.swift Sources/MonacoHost.swift
