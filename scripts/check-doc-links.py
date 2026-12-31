"""Check local paths in Nomoo Markdown files without fetching remote resources."""
from functools import lru_cache
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import unquote, urlsplit

ROOT = Path.cwd()
# Markdown links and images, reference definitions, and HTML links in the READMEs.
LINKS = re.compile(r"""(?:\]\(|^ {0,3}\[[^\]]+\]:\s*)<?([^\s)>]+)|<(?:img|a)\b[^>]*?\b(?:src|href)=["']([^"']+)""")
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})")


def project_files():
    # Local drafts and experiments may exist next to the public documentation.
    # Include new, non-ignored work even before the first commit.
    if (ROOT / ".git").exists():
        names = subprocess.check_output(
            ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
        )
        for name in names.split(b"\0"):
            if name:
                yield Path(os.fsdecode(name))
        return

    # A source archive has no Git metadata and already contains only exported files.
    for folder, subdirs, names in os.walk("."):
        subdirs[:] = [d for d in subdirs if d == ".github" or
                      (not d.startswith(".") and d not in {"node_modules", "DerivedData"})]
        for name in names:
            yield Path(folder, name)


def prose(path):
    fence = None
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if fence:
            if line.lstrip().startswith(fence) and not line.strip().strip(fence[0]):
                fence = None
            continue
        marker = FENCE.match(line)
        if marker:
            fence = marker[1]
            continue
        yield number, line


@lru_cache(maxsize=None)
def anchors(path):
    # Project docs use ATX headings and occasional explicit HTML anchors.
    names = set()
    for _, line in prose(path):
        names.update(re.findall(r"""<a\s+(?:id|name)=["']([^"']+)""", line))
        heading = re.match(r"^ {0,3}#{1,6}\s+(.+)", line)
        if heading:
            title = re.sub(r"\[([^]]+)\]\([^)]+\)", r"\1", heading[1].strip())
            slug = re.sub(r"[^\w -]", "", title.lower()).replace(" ", "-")
            name = slug
            suffix = 0
            while name in names:
                suffix += 1
                name = f"{slug}-{suffix}"
            names.add(name)
    return names


def links(path):
    for number, line in prose(path):
        for match in LINKS.finditer(re.sub(r"(`+).*?\1", "", line)):
            link = match[1] or match[2]
            url = urlsplit(link)
            if url.scheme or url.netloc or not (url.path or url.fragment):
                continue
            base = ROOT if url.path.startswith("/") else path.parent
            target = base / unquote(url.path.lstrip("/")) if url.path else path
            yield number, link, target.resolve(), unquote(url.fragment)


failed = False
count = 0
files = {path for path in project_files() if path.is_file()}
available = files | {parent for path in files for parent in path.parents}
for document in sorted(files):
    # Verbatim third-party licenses can refer to their upstream trees.
    if document.suffix != ".md" or (document.parts[0] == "third-party" and "LICENSE" in document.name):
        continue
    for line, link, target, fragment in links(document):
        count += 1
        if not target.is_relative_to(ROOT) or target.relative_to(ROOT) not in available:
            print(f"{document}:{line}: missing, ignored or out-of-tree link {link}", file=sys.stderr)
            failed = True
        elif fragment and target.suffix == ".md" and target.is_file() and fragment not in anchors(target):
            print(f"{document}:{line}: missing heading or anchor {link}", file=sys.stderr)
            failed = True
if failed:
    sys.exit(1)
print(f"PASS {count} local documentation links")
