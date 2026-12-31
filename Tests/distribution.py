"""Offline checks for public-release selection and safe Tap retries."""
import json
import os
import runpy
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

module = runpy.run_path("scripts/distribute.py")
validate = module["validate"]
update = module["needs_update"]


def reject(fn, *args):
    try:
        fn(*args)
    except SystemExit:
        return
    raise AssertionError(f"unexpected acceptance: {args}")


tag = "v0.1.0"
archive = "Nomoo-0.1.0-8-arm64.zip"
url = f"https://github.com/Yunie9/Nomoo/releases/download/{tag}/"
asset = dict(name=archive, browser_download_url=url + archive, digest="sha256:" + "0"*64)
release = dict(tag_name=tag, prerelease=False, draft=False, assets=[asset])
assert validate(release, tag) == archive
for override in (dict(prerelease=True), dict(draft=True), dict(tag_name="v0.2.0"), dict(assets=[]),
                 dict(assets=[asset, asset]), dict(assets=[dict(asset, name="../" + archive)])):
    reject(validate, dict(release, **override), tag)
for other in ("v0.1.0-rc.1", "v0.1.0/..", "v0.1.00"):
    reject(validate, dict(release, tag_name=other), other)
with TemporaryDirectory() as directory:
    path = Path(directory)
    (path / archive).write_bytes(b"corrupt")
    with patch("subprocess.run") as download:
        reject(module["verify_assets"], release, tag, path)
        download.assert_called_once()
old = '  version "0.1.9,17"'
new = '  version "0.1.10,18"'
assert update(None, old) and update(old, new) and not update(new, new)
reject(update, new, old)
reject(update, old, old + "\n# different digest")
reject(update, old, '  version "0.1.9,18"')
reject(update, "unexpected", new)
# A file-only remote exercises real commits, normal pushes and repeat runs.
with TemporaryDirectory() as directory:
    root = Path(directory).resolve()
    repo = root / "tap"
    remote = root / "remote.git"
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_ALLOW_PROTOCOL="file")

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=repo, env=env, text=True).strip()

    repo.mkdir()
    git("init", "-q", "-b", "main")
    git("init", "--bare", "-q", str(remote))
    git("remote", "add", "origin", str(remote))
    (repo / "unrelated").write_text("preserve")
    git("add", "unrelated")
    (root / "nomoo.rb").write_text('  version "0.1.0,8"\n  sha256 "' + "0"*64 + '"\n')
    original = subprocess.check_output

    def output(args, **kwargs):
        if args[0] == "gh":
            return json.dumps(release)
        if args[:3] == ["git", "remote", "get-url"]:
            return "https://github.com/Yunie9/homebrew-tap"
        return original(args, **kwargs)

    cwd = Path.cwd()
    try:
        os.chdir(repo)
        with patch.dict(os.environ, env, clear=True), patch.object(sys, "argv", ["dist", "publish", tag, str(root)]), \
                patch("subprocess.check_output", side_effect=output):
            module["main"]()
            module["main"]()
        assert git("ls-tree", "-r", "--name-only", "HEAD") == "Casks/nomoo.rb"
        assert git("rev-list", "--count", "HEAD") == "1"
        assert git("--git-dir", str(remote), "rev-parse", "main") == git("rev-parse", "HEAD")
    finally:
        os.chdir(cwd)
print("PASS public assets, digest rejection and idempotent Tap updates")
