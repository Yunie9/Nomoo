#!/usr/bin/env python3
"""Exercise interrupted recovery and write failures in disposable Nomoo instances."""
from contextlib import contextmanager
import base64
import fcntl
import json
import re
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import tempfile
import time
import uuid


def check(app, cli, root):
    state = root / "state.json"
    archive = root / "state.json.closed"
    socket = root / "app.sock"
    env = {k: v for k, v in os.environ.items() if not k.startswith("NOMOO_")}
    env["NOMOO_SOCKET_PATH"] = str(socket)

    def run(*args, error=None):
        result = subprocess.run([cli, "--api", "2", *args, "--json"], cwd=root, env=env,
                                capture_output=True, text=True, timeout=10)
        reply = json.loads(result.stdout)
        assert result.returncode == (7 if error else 0), (args, reply)
        assert reply["ok"] == (error is None), (args, reply)
        if error:
            assert reply["error"]["code"] == error, (args, reply)
        else:
            return reply["data"]

    @contextmanager
    def instance(*, interrupt=False):
        host = subprocess.Popen([app, "--test-state-and-socket", state, socket], cwd=root, env=env)
        try:
            for _ in range(160):
                assert host.poll() is None, host.returncode
                # SIGKILL leaves a stale socket path. Wait for a live listener.
                if socket.exists():
                    probe = subprocess.run([cli, "--api", "2", "window", "list", "--json"],
                                           cwd=root, env=env, capture_output=True, timeout=5)
                    if probe.returncode == 0:
                        break
                time.sleep(.05)
            else:
                raise AssertionError("Instance did not start")
            yield
            if interrupt:
                host.kill()
                assert host.wait(timeout=5) == -signal.SIGKILL
        finally:
            if host.poll() is None:
                host.send_signal(signal.SIGUSR1)
                try:
                    code = host.wait(timeout=12)
                except subprocess.TimeoutExpired:
                    host.kill()
                    host.wait()
                    raise
                assert code == 0 and not socket.exists()

    @contextmanager
    def temporarily_block_layout():
        # Nonempty directories reject atomic file replacement even with elevated privileges.
        backup = state.rename(root / "previous.json")
        state.mkdir()
        marker = state / "occupied"
        marker.touch()
        try:
            yield
        finally:
            marker.unlink()
            state.rmdir()
            backup.rename(state)

    def layout():
        return ([(row["id"], row.get("selected")) for row in run("tree")],
                run("workspace", "history"),
                {row["id"] for row in json.loads(archive.read_text())})

    def create(title):
        window = run("window", "list")[0]["id"]
        return run("workspace", "new", "--window", window, "--title", title)["workspace"]["id"]

    def print_marker(tab, suffix):
        # The entire marker only appears in the command's output.
        target = ["--tab", tab["id"]]
        marker = "NOMOO_ARCHIVE_" + suffix
        run("terminal", "wait", *target, "--idle", "0.35", "--timeout", "5")
        run("terminal", "type", *target, r"printf '\033[38;2;0;144;222mNOMOO_ARCHIVE_%s\033[0m\n' " + suffix)
        run("terminal", "submit", *target)
        run("terminal", "wait", *target, "--text", marker, "--timeout", "5")
        return marker

    def restored_tab(workspace, session, *markers):
        tab, = run("tab", "list", "--workspace", workspace)
        assert tab["sessionId"] != session
        target = ["--tab", tab["id"]]
        run("terminal", "wait", *target, "--idle", "0.35", "--timeout", "5")
        output = run("terminal", "read", *target, "--tail", "2000")["text"]
        assert re.search(r"\n\n↺  History restored · \d{2}:\d{2}\n\n", output) and "]10;rgb:" not in output, output
        for marker in markers:
            assert output.count(marker) == 1, ("Missing or duplicated archive output after SIGKILL", marker, output)
        return tab

    def close(kind, target, action="close"):
        revision = run(kind, action, target, "--dry-run")["revision"]
        operation = run(kind, action, target, "--yes", "--if-revision", revision)
        for _ in range(100):
            operation = run("operation", "get", operation["operationId"])
            if operation["state"] != "pending":
                return operation
            time.sleep(.05)
        raise AssertionError(operation)

    with instance(interrupt=True):
        active = run("workspace", "list")[0]["id"]
        closed = create("Archived")
        original_tab, = run("tab", "list", "--workspace", closed)
        marker = print_marker(original_tab, "READY")
        run("workspace", "close", closed)

    original = state.read_bytes(), archive.read_bytes()
    with (root / "state.json.lock").open("rb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with instance():
            before = layout()
            assert before[1][0]["id"] == closed
            run("workspace", "delete", closed, "--yes", error="BUSY")
            run("workspace", "close", active, error="BUSY")
            run("workspace", "reopen", closed, error="BUSY")
            assert layout() == before
    assert (state.read_bytes(), archive.read_bytes()) == original
    print("PASS read-only instance leaves active and archived workspaces untouched", flush=True)

    with instance(interrupt=True):
        # The last Tab uses a separate window-level commit.
        last, = run("tab", "list", "--workspace", active)
        run("terminal", "wait", "--tab", last["id"], "--idle", "0.35", "--timeout", "5")
        with temporarily_block_layout():
            op = close("tab", last["id"])
            assert op["state"] == "failed" and op.get("message"), op
            assert run("tab", "get", last["id"])["sessionId"] == last["sessionId"]
        # This successful archive flushes outstanding automatic layout saves.
        live = create("Live")
        run("workspace", "close", live)
        before = layout()
        assert {item["id"]: item["running"] for item in before[1]} == {closed: False, live: True}
        with temporarily_block_layout():
            for args in [("reopen", closed, "--focus"), ("reopen", live), ("close", active)]:
                run("workspace", *args, error="CONFLICT")
                assert layout() == before, (args, "failed write changed layout or archive")
        # The operation result and the live window must agree even if the
        # final layout cannot replace the previous file.
        parent = run("desk", "list", "--workspace", active)[0]["id"]
        sibling = run("tab", "new", "--desk", parent)["tab"]
        run("terminal", "wait", "--tab", sibling["id"], "--idle", "0.35", "--timeout", "5")
        before = layout()
        with temporarily_block_layout():
            op = close("tab", sibling["id"])
            assert op["state"] == "failed", op
            assert layout() == before, (op, "failed close removed a live tab")
            assert run("terminal", "read", "--tab", sibling["id"])["sessionId"] == sibling["sessionId"]
        # A known storage failure must not interrupt a running foreground job.
        target = ["--tab", sibling["id"]]
        run("terminal", "type", *target, "sleep 30")
        run("terminal", "submit", *target)
        for _ in range(80):
            task = run("terminal", "process", *target)
            if task.get("process") == "sleep":
                break
            time.sleep(.05)
        else:
            raise AssertionError(task)
        with temporarily_block_layout():
            op = close("tab", sibling["id"])
            assert op["state"] == "failed" and op.get("message"), op
            assert run("terminal", "process", *target)["foregroundId"] == task["foregroundId"]
        assert close("tab", sibling["id"])["state"] == "completed"
        assert not any(t["id"] == sibling["id"] for t in run("tab", "list"))
        print("PASS failed close preserves live tab and session until a successful retry", flush=True)
        # Simulate a transient save failure. Do not trigger any further changes
        # or quit the app until the delayed retry is observable on disk.
        with temporarily_block_layout():
            run("workspace", "set", active, "--title", "Retry checkpoint")
            time.sleep(.8)
        for _ in range(80):
            if any(w["name"] == "Retry checkpoint" for window in json.loads(state.read_text())
                   for w in window["workspaces"]):
                break
            time.sleep(.05)
        else:
            raise AssertionError("Scheduled retry did not persist the pending title")
        print("PASS automatic layout retry after a transient write failure", flush=True)
        warm = run("workspace", "reopen", live)
        cold = run("workspace", "reopen", closed, "--focus")
        assert warm["reusedSessions"] and not cold["reusedSessions"]
        restored = restored_tab(closed, original_tab["sessionId"], marker)
        history = root / "state.json.history"
        previous, = [file for file in history.iterdir() if file.is_file() and marker in file.read_text()]
        saved = previous.read_bytes()
        latest = print_marker(restored, "RETRY")
        before = layout()
        mode = history.stat().st_mode & 0o777
        history.chmod(0o500)
        try:
            run("workspace", "close", closed, error="CONFLICT")
        finally:
            history.chmod(mode)
        assert layout() == before and previous.read_bytes() == saved
        current = run("tab", "get", restored["id"])
        assert current["visible"] and current["sessionId"] == restored["sessionId"]
        assert run("window", "list")[0]["focusedTabId"] == restored["id"]
        run("workspace", "close", closed)
        assert latest in previous.read_text()
        for colored in (marker, latest):
            assert "\033[38;2;0;144;222m" + colored in previous.read_text()
        assert run("workspace", "reopen", closed, "--focus")["reusedSessions"]
        print("PASS history write failure preserves prior output, focus and session until retry", flush=True)
        run("workspace", "close", active)
    with instance():
        assert [row["id"] for row in run("workspace", "history")] == [active]
        assert sorted(row["id"] for row in run("workspace", "list")) == sorted([live, closed])
        restored_tab(closed, restored["sessionId"], marker, latest)
    print("PASS failed archive and live/cold restore leave layout intact, retry survives restart")
    print("PASS SIGKILL after archive and reopen preserves output and unique workspace membership")

    # Archiving the last Workspace creates a replacement. The live canvas
    # and the committed layout must use the same IDs even before autosave.
    with instance(interrupt=True):
        run("workspace", "close", live)
        run("workspace", "close", closed)
        saved, = json.loads(state.read_text())
        raw = uuid.UUID(saved["selectedWorkspace"]).bytes
        replacement, = run("workspace", "list")
        assert replacement["id"] == "ws_" + base64.urlsafe_b64encode(raw).decode().rstrip("=")
        assert replacement["id"] not in {active, live, closed}
        window, = run("window", "list")
        assert window["selectedWorkspaceId"] == replacement["id"]
        terminal, = run("tab", "list", "--workspace", replacement["id"])
        assert window["focusedTabId"] == terminal["id"]
        print_marker(terminal, "REPLACEMENT")
    with instance():
        recovered, = run("workspace", "list")
        assert recovered["id"] == replacement["id"]
        assert {w["id"] for w in run("workspace", "history")} == {active, live, closed}
    print("PASS last workspace archive creates a usable replacement that survives interruption")

    # Make only the archive immutable. A writable active layout alone must
    # never authorize interrupting an archived job before deletion.
    with instance():
        protected = create("Protected")
        tab, = run("tab", "list", "--workspace", protected)
        target = ["--tab", tab["id"]]
        run("terminal", "wait", *target, "--idle", "0.35", "--timeout", "5")
        run("terminal", "type", *target, "sleep 60")
        run("terminal", "submit", *target)
        for _ in range(80):
            task = run("terminal", "process", *target)
            if task.get("process") == "sleep":
                break
            time.sleep(.05)
        else:
            raise AssertionError(task)
        run("workspace", "close", protected)
        flags = archive.stat().st_flags
        os.chflags(archive, flags | stat.UF_IMMUTABLE)
        try:
            op = close("workspace", protected, action="delete")
            assert op["state"] == "failed" and "before stopping" in op["message"], op
        finally:
            os.chflags(archive, flags)
        assert run("workspace", "reopen", protected, "--focus")["reusedSessions"]
        assert run("terminal", "process", *target)["foregroundId"] == task["foregroundId"]
        run("workspace", "close", protected)
        assert close("workspace", protected, action="delete")["state"] == "completed"
        assert protected not in [w["id"] for w in run("workspace", "history")]
    print("PASS blocked archive deletion preserves the foreground job until a successful retry")

    # Launching a fallback window must never replace an unreadable snapshot.
    state.write_bytes(state.read_bytes()[:16])
    original = state.read_bytes(), archive.read_bytes()
    with instance():
        fallback, = run("workspace", "list")
        run("workspace", "close", fallback["id"], error="BUSY")
    assert (state.read_bytes(), archive.read_bytes()) == original
    print("PASS damaged layout and valid archive remain unchanged after fallback and quit")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="nomoo-recovery-") as tmp:
        check(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), Path(tmp))
