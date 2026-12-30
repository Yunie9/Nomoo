"""Exercise the Nomoo zsh bootstrap in disposable login shells."""
import os
from pathlib import Path
import pty
import select
import tempfile
import textwrap
import time


def session(tab, keys, expected):
    pid, fd = pty.fork()
    if not pid:
        os.execve("/bin/zsh", ["-zsh", "-i"], dict(HOME=str(root), TERM="xterm-256color",
                  ZDOTDIR=str(tab), NOMOO_ORIGINAL_ZDOTDIR=str(user), PATH="/bin:/usr/bin"))

    def prompt():
        data = b""
        end = time.monotonic() + 5
        while b"READY> " not in data:
            assert select.select([fd], [], [], max(0, end - time.monotonic()))[0], data
            data += os.read(fd, 8192)
        return data

    try:
        prompt()
        os.write(fd, keys + b"\r")
        data = prompt()
        assert expected + b"\r\n" in data, data
    finally:
        os.close(fd)
        os.waitpid(pid, 0)


with tempfile.TemporaryDirectory(prefix="nomoo zsh ") as temp:
    root = Path(temp)
    user = root / "original"
    user.mkdir()
    (user / ".zshenv").write_text("export FROM_USER=yes\n")
    (user / ".zshrc").write_text("""
[[ $FROM_USER = yes ]] && PS1='READY> '
HISTFILE=$HOME/seed
HISTSIZE=500
SAVEHIST=500
setopt SHARE_HISTORY HIST_IGNORE_SPACE
bindkey -e
""")
    seed = root / "seed"
    seed.write_text("print inherited\n")
    source = (Path(__file__).resolve().parents[1] / "Sources/WorkspaceStore.swift").read_text()
    script = textwrap.dedent(source.split('let bootstrap = #"""')[1].split('"""#')[0])
    a, b = root / "A", root / "B"
    for tab in (a, b):
        tab.mkdir()
        (tab / ".zshenv").write_text(script)
    up = b"\x1b[A"
    session(a, up, b"inherited")
    session(a, b"print nomoo_alpha", b"nomoo_alpha")
    session(b, b"print nomoo_beta", b"nomoo_beta")
    session(a, up, b"nomoo_alpha")
    session(b, up, b"nomoo_beta")
    session(a, b"\x12nomoo_alpha", b"nomoo_alpha")
    session(a, b" print ignored_for_privacy", b"ignored_for_privacy")
    assert "ignored_for_privacy" not in (a / ".zsh_history.A").read_text()
    assert "nomoo_beta" not in (a / ".zsh_history.A").read_text()
    assert "nomoo_alpha" not in (b / ".zsh_history.B").read_text()
    assert seed.read_text() == "print inherited\n"
    print("PASS zsh inherited history, independent tabs, Up and Ctrl-R")
