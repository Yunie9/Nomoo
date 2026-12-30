#!/usr/bin/env python3
"""Verify the private appearance overlay through a packaged app and its real PTY."""

import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

if len(sys.argv) != 2:
    sys.exit("Usage: python3 Tests/appearance.py /path/to/Nomoo.app")
app = Path(sys.argv[1]).resolve()
binary = app / "Contents/MacOS/Nomoo"
cli = app / "Contents/Helpers/nomoo"


def child_pids(pid):
    command = subprocess.run(["/usr/bin/pgrep", "-P", str(pid)], text=True, capture_output=True)
    for item in command.stdout.split():
        child = int(item)
        yield child
        yield from child_pids(child)


def read_grid(pid):
    for child in child_pids(pid):
        record = subprocess.run(["/bin/ps", "-p", str(child), "-o", "tty=,comm="], text=True, capture_output=True)
        parts = record.stdout.strip().split(maxsplit=1)
        if len(parts) != 2:
            continue
        tty, command = parts
        if tty.startswith("ttys") and Path(command).name == "zsh":
            size = subprocess.run(["/bin/stty", "-f", "/dev/" + tty, "size"], text=True, capture_output=True)
            if size.returncode == 0:
                rows, cols = map(int, size.stdout.split())
                if rows > 0 and cols > 0:
                    return (rows, cols), child
    return None


def sample(label, folder):
    settings = folder / (label + ".json")
    socket = folder / "test.sock"
    env = {k: v for k, v in os.environ.items() if not k.startswith("NOMOO_")}
    env.update(NOMOO_SOCKET_PATH=str(socket), ZDOTDIR=str(folder))
    with (folder / (label + ".log")).open("wb") as log:
        process = subprocess.Popen([binary, "--test-state-and-socket", settings, socket], cwd=folder,
                                   env=env, stdout=log, stderr=log)
        try:
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline:
                if process.poll() is not None:
                    raise RuntimeError(f"{label} app exited")
                if socket.exists():
                    listed = subprocess.run([cli, "workspace", "list", "--json"], env=env,
                                            capture_output=True, timeout=2)
                    if listed.returncode == 0:
                        observed = read_grid(process.pid)
                        if observed:
                            time.sleep(.15)
                            if observed == read_grid(process.pid):
                                grid, pid = observed
                                print(f"{label}: {grid[1]} columns x {grid[0]} rows; zsh PID {pid}", flush=True)
                                process.send_signal(signal.SIGUSR1)
                                assert process.wait(timeout=10) == 0 and not socket.exists()
                                return grid, pid
                time.sleep(.1)
            raise RuntimeError(f"{label} grid was not observed")
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)


with tempfile.TemporaryDirectory(prefix="nomoo-appearance-live-", dir="/tmp") as scratch:
    folder = Path(scratch)
    appearance = folder / "terminal-appearance.ghostty"
    original, base_pid = sample("default", folder)
    config = folder / "ghostty.conf"
    settings = folder / "settings.jsonc"
    default_settings = json.loads(settings.read_text())
    initial = config.read_text()
    config.unlink()
    appearance.write_text("font-size = 21\ncommand = /usr/bin/false\nconfig-file = /dev/null\n")
    customized, styled_pid = sample("saved-appearance", folder)
    assert "command =" not in config.read_text() and "config-file =" not in config.read_text()
    assert "font-size = 21" in config.read_text()
    appearance.unlink()
    config.write_text(initial)
    settings.write_text(json.dumps({"font": {"size": 21}}))
    global_style, global_pid = sample("global-font", folder)
    assert global_style == customized and config.read_text() == initial
    settings.write_text(json.dumps(default_settings))
    reset, reset_pid = sample("reset", folder)
    assert reset == original and customized[1] < original[1] and customized[0] < original[0]
    absent = subprocess.run(["/bin/ps", "-p", f"{base_pid},{styled_pid},{global_pid},{reset_pid}", "-o", "pid="],
                            text=True, capture_output=True)
    assert absent.returncode == 1 and not absent.stdout.strip() and not absent.stderr
    print("PASS packaged app applied the private overlay, launched zsh, reset to default, and closed all probe shells")
