"""Check local paths in Nomoo Markdown files without fetching remote resources."""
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


def links(path):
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
        for match in LINKS.finditer(re.sub(r"(`+).*?\1", "", line)):
            url = urlsplit(match[1] or match[2])
            if url.scheme or url.netloc or not url.path:
                continue
            base = ROOT if url.path.startswith("/") else path.parent
            yield number, url.path, (base / unquote(url.path.lstrip("/"))).resolve()


failed = False
count = 0
files = {path for path in project_files() if path.is_file()}
available = files | {parent for path in files for parent in path.parents}
for document in sorted(files):
    # Verbatim third-party licenses can refer to their upstream trees.
    if document.suffix != ".md" or (document.parts[0] == "third-party" and "LICENSE" in document.name):
        continue
    for line, link, target in links(document):
        count += 1
        if not target.is_relative_to(ROOT) or target.relative_to(ROOT) not in available:
            print(f"{document}:{line}: missing, ignored or out-of-tree link {link}", file=sys.stderr)
            failed = True
if failed:
    sys.exit(1)
print(f"PASS {count} local documentation links")
