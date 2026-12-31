"""Validate the public release and guard a single Cask update against stale retries."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

REPO = "Yunie9/Nomoo"
CASK = Path("Casks/nomoo.rb")
VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def validate(release, tag):
    require(re.fullmatch("v" + VERSION, tag), "Expected a stable tag")
    require(release["tag_name"] == tag and not release["draft"] and not release["prerelease"],
            "Only the latest published stable release can update the Tap")
    archives = [a for a in release["assets"] if a["name"].endswith("-arm64.zip")]
    require(len(archives) == 1, "Expected one Apple Silicon app archive")
    archive = archives[0]["name"]
    require(re.fullmatch(rf"Nomoo-{re.escape(tag[1:])}-[1-9][0-9]*-arm64\.zip", archive),
            "Archive does not match tag")
    return archive


def verify_assets(release, tag, directory):
    archive = validate(release, tag)
    for name in (archive, archive + ".sha256", "BuildInfo.txt"):
        asset, = [a for a in release["assets"] if a["name"] == name]
        url = f"https://github.com/{REPO}/releases/download/{tag}/{name}"
        require(asset["browser_download_url"] == url, "Unexpected asset URL")
        path = directory / name
        subprocess.run(["curl", "-q", "-fsSL", "--proto", "=https", "--retry", "3",
                        "--max-time", "180", "-o", path, url], check=True)
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        require(asset["digest"] == "sha256:" + digest, f"Public asset digest mismatch: {name}")


def version(cask):
    match = re.search(rf'^  version "({VERSION}),([1-9][0-9]*)"$', cask, re.M)
    require(match, "Unrecognized Nomoo Cask version")
    return tuple(map(int, match[1].split("."))), int(match[2])


def needs_update(old, new):
    current = version(new)
    if old is None:
        return True
    if old == new:
        return False
    require(version(old)[0] < current[0], "Refusing a downgrade or replacement of an existing version")
    return True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("download", "check", "publish"))
    parser.add_argument("tag")
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    directory = args.directory.resolve()
    release = json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/releases/latest"]))
    archive = validate(release, args.tag)
    if args.action == "download":
        verify_assets(release, args.tag, directory)
        return
    candidate = (directory / "nomoo.rb").read_text()
    digest = next(a["digest"] for a in release["assets"] if a["name"] == archive)
    numbers, build = version(candidate)
    require(archive == f"Nomoo-{'.'.join(map(str, numbers))}-{build}-arm64.zip"
            and re.fullmatch("sha256:[0-9a-f]{64}", digest)
            and f'  sha256 "{digest[7:]}"' in candidate.splitlines(), "Cask differs from public release")
    require(not CASK.parent.is_symlink() and not CASK.is_symlink(), "Unexpected Tap symlink")
    changed = needs_update(CASK.read_text() if CASK.exists() else None, candidate)
    if args.action == "check":
        print("update" if changed else "current")
    elif changed:
        origin = subprocess.check_output(["git", "remote", "get-url", "--push", "origin"], text=True).strip()
        require(origin.removesuffix(".git") == "https://github.com/Yunie9/homebrew-tap",
                "Refusing to push outside Yunie9/homebrew-tap")
        CASK.parent.mkdir(exist_ok=True)
        CASK.write_text(candidate)
        subprocess.run(["git", "add", "--", CASK], check=True)
        subprocess.run(["git", "-c", "user.name=github-actions[bot]", "-c",
                        "user.email=41898282+github-actions[bot]@users.noreply.github.com",
                        "commit", "-m", f"Nomoo {args.tag}", "--", CASK], check=True)
        subprocess.run(["git", "push", "origin", "HEAD:refs/heads/main"], check=True)
    else:
        print("Tap already current")


if __name__ == "__main__":
    main()
