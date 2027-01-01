"""Prepare a signed version tag without staging unrelated work."""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess

INFO = Path("Sources/Info.plist")
VERSION = r"(?:0|[1-9][0-9]*)"
TAG = rf"v{VERSION}\.{VERSION}\.{VERSION}(?:-(?:alpha|beta|rc)\.[1-9][0-9]*)?"
DRAFT = "<!-- NOMOO-DRAFT -->"


def git(*args):
    return subprocess.check_output(["git", *args], text=True).rstrip("\n")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def draft_notes(tag):
    require(re.fullmatch(TAG, tag), "Invalid release tag")
    require(git("rev-parse", "--is-shallow-repository") == "false", "Fetch the full history and tags first.")
    folder = Path("docs/releases") / tag
    require(not folder.exists() and not folder.is_symlink(), f"Already exists: {folder}")
    tags = [t for t in git("tag", "--merged", "HEAD").splitlines()
            if re.fullmatch(TAG, t) and ("-" in tag or "-" not in t)]
    previous = max(tags, key=precedence, default=None)
    require(not previous or precedence(previous) < precedence(tag), "Version is not newer than the previous tag")
    revision = f"{previous}..HEAD" if previous else "HEAD"
    commits = git("log", "--no-merges", "--format=%h %s", revision)
    require(commits, "No changes since the previous release")
    # Keep raw subjects out of the public notes. A subject may contain Markdown or private context.
    print(f"Review {revision}:\n{commits}")
    changes = {}
    for line in commits.splitlines():
        sha, _, subject = line.partition(" ")
        kind = subject.partition(":")[0].partition("(")[0].rstrip("!").lower()
        if kind not in ("fix", "feat", "perf", "docs"):
            kind = "other"
        changes.setdefault(kind, []).append(f"[{sha}](https://github.com/Yunie9/Nomoo/commit/{sha})")
    files = {}
    for zh in (False, True):
        index = folder.parent / ("README.zh-CN.md" if zh else "README.md")
        log = Path("docs/zh-CN/CHANGELOG.md" if zh else "CHANGELOG.md")
        en_link = f"[{tag}]({tag}/en.md)"
        zh_link = f"[{tag}]({tag}/zh-CN.md)"
        row = f"| {tag} | {zh_link} | {en_link} |" if zh else f"| {tag} | {en_link} | {zh_link} |"
        header = f"[简体中文](https://github.com/Yunie9/Nomoo/blob/{tag}/{folder}/zh-CN.md)"
        title = "主要变化" if zh else "Highlights"
        install = "安装与升级" if zh else "Installation and upgrades"
        link = "[English](en.md)" if zh else header
        note = folder / ("zh-CN.md" if zh else "en.md")
        labels = {"fix": ("Fixes", "问题修复"), "feat": ("Features", "新功能"),
                  "perf": ("Performance", "性能优化"), "docs": ("Documentation", "文档"),
                  "other": ("Other changes", "其他变更")}
        bullets = "\n".join(f"- {labels[key][zh]} · {', '.join(refs)}" for key, refs in changes.items())
        files[note] = f"{link}\n\n{DRAFT}\n\n## {title}\n\n{bullets}\n\n## {install}\n"
        entry = f"[版本说明](../releases/{tag}/zh-CN.md)" if zh else f"[Release notes]({note})"
        for path, anchor, content in ((index, "| v", row), (log, "## ", f"## {tag[1:]}\n\n{entry}\n")):
            require(path.is_file() and not path.is_symlink(), f"Invalid file: {path}")
            text = path.read_text()
            start = text.find("\n" + anchor)
            # The index includes a sample GitHub URL for the next version.
            # Only table entries and changelog sections reserve a version.
            duplicate = (any(line.startswith(f"| {tag} |") for line in text.splitlines()) if path == index
                         else f"## {tag[1:]}" in text.splitlines() or f"/{tag}/" in text)
            require(start >= 0 and not duplicate,
                    f"Check the release entries in {path}")
            files[path] = text[:start+1] + content + "\n" + text[start+1:]
    folder.mkdir()
    for path, content in files.items():
        path.write_text(content)
    print(f"Edit both notes in {folder} and both changelogs. Remove {DRAFT} after review.")


def notes(tag):
    require(re.fullmatch(TAG, tag), "Expected vX.Y.Z or vX.Y.Z-(alpha|beta|rc).N")
    folder = Path("docs/releases") / tag
    files = [folder / name for name in ("en.md", "zh-CN.md")]
    for path in files:
        require(path.is_file() and not path.is_symlink() and path.read_text().strip(),
                f"Missing or empty release notes: {path}")
        require(DRAFT not in path.read_text(), f"Review unfinished draft: {path}")
    link = f"https://github.com/Yunie9/Nomoo/blob/{tag}/{files[1]}"
    require(f"]({link})" in files[0].read_text().strip().splitlines()[0],
            f"Start en.md with a link to {link}")
    return [str(path) for path in files]


def precedence(tag):
    # Only the project's validated alpha.N, beta.N, rc.N and stable forms.
    version, _, suffix = tag[1:].partition("-")
    stage, _, number = suffix.partition(".")
    return (*map(int, version.split(".")), ("alpha", "beta", "rc", "").index(stage), int(number or 0))


def prepare(tag, dry_run):
    paths = notes(tag) + ["CHANGELOG.md", "docs/zh-CN/CHANGELOG.md",
                          "docs/releases/README.md", "docs/releases/README.zh-CN.md"]
    require(git("branch", "--show-current") == "main", "Run from main.")
    require(not git("diff", "--cached", "--name-only"), "Start with an empty index.")
    changed = set(git("ls-files", "-m", "-o", "--exclude-standard").splitlines())
    require(changed <= set(paths), f"Unrelated changes: {sorted(changed - set(paths))}")
    require(not git("tag", "--list", tag), f"Local tag already exists: {tag}")
    remote = git("ls-remote", "--refs", "origin", "refs/heads/main", "refs/tags/v*")
    refs = {ref: sha for sha, ref in (line.split("\t") for line in remote.splitlines())}
    require(refs.get("refs/heads/main") == git("rev-parse", "HEAD"), "Sync main with origin.")
    tags = (ref.removeprefix("refs/tags/") for ref in refs)
    latest = max((t for t in tags if re.fullmatch(TAG, t)), key=precedence, default=None)
    require(not latest or precedence(tag) > precedence(latest),
            f"Release {tag} must be newer than remote tag {latest}.")
    raw = INFO.read_bytes()
    info = plistlib.loads(raw)
    version = tag[1:].partition("-")[0]
    build = str(int(info["CFBundleVersion"]) + 1)
    print(f"{tag} · build {build} · {'prerelease' if '-' in tag else 'draft'}", flush=True)
    for key, value in [("CFBundleShortVersionString", version), ("CFBundleVersion", build)]:
        pattern = rb"(<key>" + key.encode() + rb"</key>\s*<string>)[^<]+"
        raw, count = re.subn(pattern, lambda m: m[1] + value.encode(), raw)
        require(count == 1, f"Unexpected plist format for {key}")
    subprocess.run(["sh", "scripts/ci.sh", "--static"], check=True)
    git("diff", "--check")
    if dry_run:
        print("Dry run complete. No commit, signature or push attempted.")
        return
    INFO.write_bytes(raw)
    git("add", "--", str(INFO), *paths)
    git("diff", "--cached", "--check")
    git("commit", "-m", f"Release Nomoo {tag}")
    git("tag", "-s", "-m", f"Nomoo {tag}", tag)
    subprocess.run(["git", "push", "--atomic", "origin", "HEAD:refs/heads/main",
                    f"refs/tags/{tag}"], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("version")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--check-notes", action="store_true")
    mode.add_argument("--draft-notes", action="store_true")
    args = parser.parse_args()
    tag = "v" + args.version.removeprefix("v")
    try:
        if args.draft_notes:
            draft_notes(tag)
        elif args.check_notes:
            notes(tag)
        else:
            prepare(tag, args.dry_run)
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"Failed: {error.cmd[:2]}. Inspect git status and local tags before retrying.")
