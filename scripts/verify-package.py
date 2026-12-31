"""Verify an assembled app before signing or recheck a ZIP without launching it."""
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def require(condition, message):
    if not condition:
        raise SystemExit(f"Package verification failed: {message}")


def compare(source, target):
    require(source.read_bytes() == target.read_bytes(), f"{target.name} differs from {source}")


def strings(path):
    # Xcode can compile .strings to binary plists. The standalone build copies text.
    return plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", path]))


def check_app(app, expected_channel=None):
    contents = app / "Contents"
    resources = contents / "Resources"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    source = plistlib.loads((ROOT / "Sources/Info.plist").read_bytes())
    manifest = {}
    for line in (resources / "BuildInfo.txt").read_text().splitlines():
        key, _, value = line.partition("=")
        require(key and value and key not in manifest, f"invalid or duplicate {key}")
        manifest[key] = value

    channel = info["NomooBuildChannel"]
    require(channel in ("release", "upstream-xcode", "upstream-candidate", "preview-cmux"), "unknown channel")
    require(expected_channel is None or expected_channel == channel, "unexpected build channel")
    release = channel == "release"
    name = "Nomoo" if release else "Nomoo Dev"
    identifier = "dev.nomoo.app" if release else "dev.nomoo.preview"
    service = info["NSServices"][0]
    menu = f"Open in {name}"
    require(info["CFBundleIdentifier"] == identifier, "bundle identity")
    require(info["CFBundleName"] == info["CFBundleDisplayName"] == service["NSPortName"] == name, "app name")
    require(service["NSMenuItem"]["default"] == menu, "Services menu")
    require(info["CFBundleExecutable"] == info["CFBundleIconFile"] == "Nomoo", "executable or icon")
    for key in ("CFBundleShortVersionString", "CFBundleVersion", "NomooGhosttyVersion", "LSMinimumSystemVersion"):
        require(source[key] == info[key], key)
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    arch = manifest["nomoo.architecture"]
    require(arch in ("arm64", "x86_64"), "architecture")
    if expected_channel:
        require(arch == os.uname().machine, "unexpected build architecture")
    for key, value in (("bundle_id", identifier), ("version", version), ("build", build), ("channel", channel)):
        require(manifest[f"nomoo.{key}"] == value, key)
    for binary in (contents / "MacOS/Nomoo", contents / "Helpers/nomoo"):
        require(os.access(binary, os.X_OK), f"missing executable {binary.name}")
        subprocess.run(["lipo", binary, "-verify_arch", arch], check=True)

    alias = contents / "Helpers/nomoo-dev"
    if release:
        require(not os.path.lexists(alias), "unexpected development CLI")
    else:
        require(alias.is_symlink() and os.readlink(alias) == "nomoo", "development CLI alias")

    icon = resources / "Nomoo.icns"
    with icon.open("rb") as stream:
        require(stream.read(4) == b"icns" and int.from_bytes(stream.read(4), "big") == icon.stat().st_size, "icon")
    for language in ("en.lproj", "zh-Hans.lproj"):
        for file in ("Localizable.strings", "ServicesMenu.strings"):
            values = strings(resources / language / file)
            require(values and values == strings(ROOT / "Sources" / language / file), f"{language}/{file}")
            if file == "ServicesMenu.strings":
                require(values.get(menu), f"missing {language} menu title")

    for file in ("m0.ghostty", "NomooCode.html", "MonacoNotices.txt", "NomooMarkdown.html", "MarkdownNotices.txt"):
        compare(ROOT / "Sources" / file, resources / file)
    compare(ROOT / "benchmarks/history.sh", resources / "history.sh")
    compare(ROOT / "LICENSE", resources / "Nomoo-LICENSE.txt")
    compare(ROOT / "third-party/NOTICES.md", resources / "ThirdPartyNotices.md")
    for file in ("Codicons-LICENSE.txt", "Codicons-LICENSE-CODE.txt", "Ghostty-LICENSE"):
        compare(ROOT / "third-party" / file, resources / file)
    lock = resources / "CLI-Package.resolved"
    compare(ROOT / "CLI/Package.resolved", lock)
    require(manifest["cli.package_lock_sha256"] == hashlib.sha256(lock.read_bytes()).hexdigest(), "CLI lock")
    license = resources / "Swift-Argument-Parser-LICENSE.txt"
    require(license.stat().st_size > 0, "empty CLI license")
    if expected_channel:
        compare(ROOT / ".build/cli/checkouts/swift-argument-parser/LICENSE.txt", license)

    pin = subprocess.check_output(["sh", "-c", '. ./scripts/ghostty-version.sh; printf %s "$ghostty_commit"'],
                                  cwd=ROOT, text=True)
    require(re.fullmatch("[a-f0-9]{64}", manifest["ghostty.archive_sha256"]), "engine digest")
    if release or channel == "upstream-xcode":
        require(manifest["ghostty.declared_source_commit"] == pin, "engine revision")
        require(manifest["ghostty.notice_scope"] == "pinned-source-notices", "engine notices")
    if release:
        require(manifest.get("nomoo.signing") in ("adhoc", "developer-id"), "release signing mode")
        require(manifest["ghostty.build_variant"] == "standard-xcode-metal", "release engine")
        require("nomoo.source.local_changes" not in manifest and
                re.fullmatch("[a-f0-9]{40}", manifest["nomoo.source.head"]), "release commit")
        require(info.get("NomooProjectURL"), "release project URL")
    if manifest["ghostty.declared_source_commit"] == pin:
        inventory = resources / "Ghostty-Third-Party"
        compare(ROOT / "third-party" / f"ghostty-{info['NomooGhosttyVersion']}" / "SHA256SUMS", inventory / "SHA256SUMS")
        subprocess.run(["shasum", "-a", "256", "-c", "--quiet", "SHA256SUMS"], cwd=inventory, check=True)
        if manifest["ghostty.notice_scope"] == "matched-arm64-candidate-archive":
            compare(ROOT / "third-party/Ghostty-1.4.0-arm64-candidate-audit.md", inventory / "Audited-Arm64-Candidate.md")
    return f"Nomoo-{version}-{build if release else channel}-{arch}.zip", manifest.get("nomoo.signing") if release else None


def check_zip(archive):
    digest = hashlib.sha256()
    with archive.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    require(Path(f"{archive}.sha256").read_bytes() == f"{digest.hexdigest()}  {archive.name}\n".encode(), "ZIP checksum")
    with zipfile.ZipFile(archive) as package:
        for entry in package.infolist():
            path = Path(entry.filename)
            # Permit only the fixed sibling alias. Never follow arbitrary ZIP links.
            if entry.filename == "Nomoo.app/Contents/Helpers/nomoo-dev":
                require(entry.file_size == 5 and package.read(entry) == b"nomoo", "invalid development CLI alias")
                continue
            require(path.parts and path.parts[0] in ("Nomoo.app", "__MACOSX") and ".." not in path.parts
                    and (entry.external_attr >> 16) & 0o170000 != 0o120000, f"unexpected ZIP entry {path}")
    with tempfile.TemporaryDirectory(prefix="nomoo-verify-") as work:
        subprocess.run(["ditto", "-x", "-k", archive, work], check=True)
        app = Path(work) / "Nomoo.app"
        subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
        compare(archive.parent / "BuildInfo.txt", app / "Contents/Resources/BuildInfo.txt")
        filename, signing = check_app(app)
        require(filename == archive.name, "archive name")
        if signing:
            for binary in (app, app / "Contents/Helpers/nomoo"):
                subprocess.run(["codesign", "--verify", "--strict", binary], check=True)
                details = subprocess.check_output(["codesign", "-dv", binary], stderr=subprocess.STDOUT)
                require((b"Signature=adhoc" in details.splitlines()) == (signing == "adhoc"),
                        f"signature does not match {signing}: {binary.name}")
        if signing == "developer-id":
            subprocess.run(["xcrun", "stapler", "validate", app], check=True)
            subprocess.run(["spctl", "--assess", "--type", "execute", "--verbose=2", app], check=True)
    print(f"PASS {archive.name}")


if __name__ == "__main__":
    try:
        if len(sys.argv) == 2 and sys.argv[1].endswith(".zip"):
            check_zip(Path(sys.argv[1]).absolute())
        elif len(sys.argv) == 4 and sys.argv[1] == "--assembled":
            check_app(Path(sys.argv[2]), sys.argv[3])
        else:
            raise SystemExit("Usage: python3 -I scripts/verify-package.py <path/to/Nomoo-….zip>")
    except (OSError, KeyError, IndexError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        raise SystemExit(f"Package verification failed: {error}") from error
