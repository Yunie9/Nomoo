#!/usr/bin/env python3
"""Drive real quit and PTY drain with isolated state, never the user's socket."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


def until(check, timeout=8):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(.04)
    raise AssertionError(f"Timed out waiting for {check}")


def check(app, cli, root):
    state = root / "state.json"
    socket = root / "test.sock"
    history = root / "state.json.history"
    previous = root / "saved-before-interrupt"
    log = root / "app.log"
    env = {k: v for k, v in os.environ.items() if not k.startswith("NOMOO_")}
    env["NOMOO_SOCKET_PATH"] = str(socket)

    def run(*args):
        result = subprocess.run([cli, *args, "--json"], cwd=root, env=env,
                                capture_output=True, text=True, timeout=8)
        assert result.returncode == 0, (args, result.stdout, result.stderr, log.read_text())
        return json.loads(result.stdout)["data"]

    # Only the foreground job knows precisely when the pre-shutdown save
    # has succeeded. Block the next save after receiving a real Ctrl+C.
    job = root / "quit.py"
    job.write_text("""
from pathlib import Path
import signal, time
root = Path(__file__).parent
def on_interrupt(*_):
    history = root / 'state.json.history'
    history.rename(root / 'saved-before-interrupt')
    history.write_text('blocked')
    print('AFTER_INTERRUPT_恢复指令', flush=True)
    raise SystemExit
signal.signal(signal.SIGINT, on_interrupt)
print('BEFORE_INTERRUPT_READY', flush=True)
while True: time.sleep(1)
""")
    with log.open("wb") as output:
        report = root / "ready.json"
        host = subprocess.Popen([app, "--test-state-and-socket", state, socket, report], cwd=root,
                                env=env, stdout=output, stderr=output)
    try:
        until(report.exists)
        initial, = run("tab", "list")
        tab = initial["id"]
        env["NOMOO_TAB_ID"] = tab
        session = run("terminal", "wait", "--idle", ".3", "--timeout", "4")["sessionId"]
        run("terminal", "type", f"/usr/bin/python3 -I -S {job}")
        run("terminal", "submit")
        run("terminal", "wait", "--text", "BEFORE_INTERRUPT_READY", "--timeout", "4")

        # Reject just the first terminal's output. A bad tab should not
        # interrupt its job or suppress the saving of other healthy tabs.
        until(state.exists)
        first_id = json.loads(state.read_text())[0]["workspaces"][0]["tabs"][0]["focus"]
        blocked = history / first_id
        blocked.mkdir(parents=True)
        sibling = run("tab", "new", "--desk", initial["deskId"])["tab"]["id"]
        target = ["--tab", sibling]
        run("terminal", "wait", *target, "--text", "NOMOO_STARTUP_READY>", "--timeout", "5")
        run("terminal", "type", *target, "printf 'SIBLING_%s\\n' healthy")
        run("terminal", "submit", *target)
        run("terminal", "wait", *target, "--text", "SIBLING_healthy", "--timeout", "4")
        host.send_signal(signal.SIGUSR1)
        until(lambda: b"Nomoo: quit canceled" in log.read_bytes() or host.poll() is not None)
        assert host.poll() is None and not previous.exists()
        assert any("SIBLING_healthy" in f.read_text() for f in history.iterdir() if f.is_file())
        assert run("terminal", "read")["sessionId"] == session
        blocked.rmdir()
        print("PASS pre-shutdown failure keeps job running while other tabs save", flush=True)

        host.send_signal(signal.SIGUSR1)
        until(lambda: history.is_file() or host.poll() is not None)
        until(lambda: log.read_bytes().count(b"Nomoo: quit canceled") == 2 or host.poll() is not None)
        assert host.poll() is None and socket.exists(), log.read_text()
        fallback = previous / first_id
        assert "BEFORE_INTERRUPT_READY" in fallback.read_text() and "AFTER_INTERRUPT" not in fallback.read_text()
        recovered = run("terminal", "read", "--tail", "40")
        assert recovered["sessionId"] == session and "AFTER_INTERRUPT_恢复指令" in recovered["text"]
        assert history.read_text() == "blocked"
        history.unlink()
        previous.rename(history)
        run("terminal", "type", "printf 'RECOVERED_%s\\n' input")
        run("terminal", "submit")
        run("terminal", "wait", "--text", "RECOVERED_input", "--timeout", "4")
        host.send_signal(signal.SIGUSR1)
        assert host.wait(timeout=12) == 0 and not socket.exists()
        final = (history / fallback.name).read_text()
        assert "AFTER_INTERRUPT_恢复指令" in final and "RECOVERED_input" in final
        print("PASS failed final output save cancels quit, preserves pre-interrupt output, resumes input and retries")
    finally:
        if host.poll() is None:
            host.kill()
            host.wait()

    # Quit while the login shell is still copying the old scrollback into
    # Ghostty. The tail must survive whether replay has finished or not.
    marker = "NOMOO_END_恢复"
    for pause in (0, .04):
        (history / first_id).write_text("abc12345\n" * 98000 + marker + "\n")
        host = subprocess.Popen([app, "--test-state-and-socket", state, socket], cwd=root, env=env)
        try:
            until(socket.exists)
            time.sleep(pause)
            host.send_signal(signal.SIGUSR1)
            assert host.wait(timeout=12) == 0 and not socket.exists()
            assert (history / first_id).read_text().count(marker) == 1
        finally:
            if host.poll() is None:
                host.kill()
                host.wait()
    print("PASS immediate quit during cold replay preserves the previous output tail")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="nomoo-quit-") as tmp:
        check(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), Path(tmp).resolve())
