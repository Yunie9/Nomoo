#!/usr/bin/env python3
"""Isolated app + bundled CLI tests. Never target an existing Nomoo instance."""
import json
import os
from pathlib import Path
import plistlib
import signal
import socket
import subprocess
import sys
import tempfile
import time


def main(bundle):
    app = Path(bundle).resolve() / "Contents"
    cli = app / "Helpers/nomoo"
    with tempfile.TemporaryDirectory(prefix="nomoo-tty-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        sock = root / "test.sock"
        env = {k: v for k, v in os.environ.items() if not k.startswith("NOMOO_")}
        env["NOMOO_SOCKET_PATH"] = str(sock)
        process = subprocess.Popen([app / "MacOS/Nomoo", "--test-state-and-socket", root / "state", sock], env=env)

        def run(*args, code=0, stdin=None):
            result = subprocess.run([cli, *args], env=env, capture_output=True, text=True, input=stdin, timeout=12)
            assert result.returncode == code, (args, result.returncode, result.stdout, result.stderr)
            body = json.loads(result.stdout)
            return body["data"] if not code else body["error"]

        def term(action, *args, tab=None, **options):
            target = ["--tab", tab] if tab else []
            return run("terminal", action, "--json", *target, *args, **options)

        try:
            for _ in range(100):
                if sock.exists():
                    break
                time.sleep(0.05)
            assert sock.exists()
            capabilities = run("capabilities", "--json")
            assert "terminal.capture" in capabilities["actions"]
            bundle_id = plistlib.loads((app / "Info.plist").read_bytes())["CFBundleIdentifier"]
            profile = "release" if bundle_id == "dev.nomoo.app" else "dev"
            env.update(NOMOO_INSTANCE_ID=capabilities["instanceId"],
                       NOMOO_PROFILE="dev" if profile == "release" else "release")
            assert run("capabilities", "--json", code=9)["code"] == "UNREACHABLE"
            legacy = subprocess.run([cli, "workspace", "list"], env=env, capture_output=True, timeout=5)
            assert legacy.returncode != 0 and b"terminal belongs to" in legacy.stderr
            env["NOMOO_PROFILE"] = profile
            assert run("capabilities", "--json")["instanceId"] == capabilities["instanceId"]
            print("PASS bundled CLI rejects cross-profile connections for both command APIs")
            tab = run("tab","list","--json")[0]["id"]
            assert term("read", code=3)["code"] == "NO_CONTEXT"
            for kind in ("workspace", "desk", "tab"):
                assert f"{kind} set self --auto-title" in run(kind, "set", "--help", "--json")["usage"]
                assert run(kind, "set", "self", "--auto-title", "--json", code=3)["code"] == "NO_CONTEXT"
            env["NOMOO_TAB_ID"] = tab
            shell = term("wait", "--idle", "0.35", "--timeout", "4")
            assert shell["sessionId"] and shell["columns"] > 0 and shell["rows"] > 0
            # An incomplete client must not hold the listener's two-second
            # read budget ahead of an independent command.
            with socket.socket(socket.AF_UNIX) as stalled:
                stalled.connect(str(sock))
                ready = term("wait", "--idle", "0.1", "--timeout", "1.5")
                assert ready["sessionId"] == shell["sessionId"]
            # Freeze only this disposable host. A short wait must time out
            # even during a single socket call, while a lost write reply must
            # never tell callers that retrying is safe.
            process.send_signal(signal.SIGSTOP)
            try:
                started = time.monotonic()
                late = term("wait", "--idle", "1", "--timeout", "0.15", code=8)
                assert late["code"] == "TIMEOUT" and time.monotonic() - started < 2, late
                lost = run("tab", "set", tab, "--title", "EXPIRED_WRITE", "--json", code=8)
                assert lost["code"] == "TIMEOUT" and not lost["retryable"], lost
            finally:
                process.send_signal(signal.SIGCONT)
            # Allow the resumed listener to drain the pre-existing backlog,
            # and establish a fresh revision for the subsequent typing test.
            shell = term("wait", "--idle", "0.25", "--timeout", "4")
            automatic = run("tab", "get", tab, "--json")["title"]
            assert automatic != "EXPIRED_WRITE"
            print("PASS simultaneous clients, bounded wait and abandoned write", flush=True)
            assert run("tab", "set", tab, "--title", "Manual override", "--json")["title"] == "Manual override"
            assert run("tab", "set", tab, "--title", "Invalid", "--auto-title", "--json", code=64)
            caller = run("here", "--json")
            for kind in ("workspace", "desk"):
                target = caller[kind + "Id"]
                updated = run(kind, "set", "self", "--title", "Pinned", "--status", "waiting", "--json")
                assert updated["id"] == target and updated["title"] == "Pinned"
                assert run(kind, "set", target, "--title", "Both", "--auto-title", "--json", code=64)
                if kind == "workspace":
                    assert run(kind, "set", target, "--root", str(root), "--json")["title"] == "Pinned"
                restored = run(kind, "set", "self", "--auto-title", "--json")
                assert restored["id"] == target and restored["status"] == "waiting"
                assert restored["title"] == (root.name if kind == "workspace" else "Manual override"), restored
                run(kind, "set", "self", "--status", "", "--json")
                if kind == "workspace":
                    run(kind, "set", target, "--clear-root", "--json")
            assert run("tab", "get", tab, "--auto-title", "--json", code=64)
            assert run("tab", "get", tab, "--json")["title"] == "Manual override"
            assert run("tab", "set", tab, "--auto-title", "--json")["title"] == automatic
            print("PASS Workspace, Desk and Tab manual title and automatic title restoration", flush=True)
            assert term("type", "interrupted", "--if-foreground", "unknown", code=7)
            assert term("type", "never\nsubmit", code=64)
            assert term("key", "Enter", "Cmd+W", code=64)
            assert term("read", "--tail", "2001", code=64)
            assert term("type", "never", "--if-screen-revision", "stale",code=7)
            assert term("wait","--text","NOT_PRESENT_923", "--timeout","0.1",code=8)["code"] == "TIMEOUT"
            revision = shell["screenRevision"]
            sent = ["printf 'NOMOO_%s\\\\n' shell", "--request-id", "once"]
            assert term("type",*sent)["dispatched"] == 1
            assert term("type",*sent)["dispatched"] == 1
            assert term("type","other","--request-id","once",code=7)
            assert "NOMOO_shell" not in term("wait","--change","--since",revision,"--timeout","2")["text"]
            assert term("submit")["dispatched"] == 1
            assert "NOMOO_shell" in term("wait","--text","NOMOO_shell","--timeout","2")["text"]
            assert "NOMOO_shell" in term("read","--tail","200")["text"]
            print("PASS shell text, explicit Enter, guards, retry and wait", flush=True)
            values = ["有 空 格", "", "'\"$*", "$(touch SHOULD_NOT_RUN)", "a\nb", "--json", "--help", "; exit 2"]
            program = (
                "import json, os, sys; "
                "assert 'NOMOO_LAUNCH_DIRECTORY' not in os.environ; "
                "json.dump([os.getcwd(),sys.argv[1:]],open('args.json','w')); "
                "print('ARGV_OK'); sys.exit(17)"
            )
            command = ["--cwd",root,"--request-id","argv","--",sys.executable,"-c",program,*values]
            spawn = term("spawn",*command)
            created = spawn["tab"]["id"]
            assert term("spawn",*command)["tabId"] == created
            assert term("read","--if-session",shell["sessionId"],tab=created,code=3)
            end = term("wait","--exit","--timeout","5",tab=created)
            assert end.get("exitCode") == 17, end
            assert json.loads((root/"args.json").read_text()) == [str(root), values]
            assert not (root/"SHOULD_NOT_RUN").exists()
            assert "ARGV_OK" in term("read",tab=created)["text"]
            assert run("tab","get",tab,"--json")["selected"]
            print("PASS background spawn, argv, cwd, process exit, stale sessions and focus", flush=True)
            program = """import os, sys, tty
tty.setraw(0)
os.write(1,b'\\x1b[?1049h\\x1b[?2004hREADY')
data = b''
while b'\\x03' not in data:
    data += os.read(0,4096)
    os.write(1, b'\\r\\n' + data.hex().encode())
open('input','wb').write(data)
"""
            live = term("spawn","--cwd",root,"--",sys.executable,"-u","-c",program)["tabId"]
            ready = term("wait","--regex","RE.DY","--timeout","5",tab=live)
            assert ready.get("foregroundId"), ready
            assert term("type","--stdin","--if-screen-revision",ready["screenRevision"],
                        "--if-foreground",ready["foregroundId"],stdin="你好",tab=live)["dispatched"] == 1
            term("key","Up","Enter","Space",tab=live)
            term("paste","--stdin",stdin="alpha\nbeta",tab=live)
            term("interrupt",tab=live)
            result = term("wait","--exit","--timeout","5",tab=live)
            assert result.get("exitCode") == 0, result
            expected = "你好".encode() + b"\x1b[A\r \x1b[200~alpha\nbeta\x1b[201~\x03"
            actual = (root/"input").read_bytes()
            assert actual == expected, actual
            print("PASS background TUI, Chinese, key sequence, bracketed paste and Ctrl+C")
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGUSR1)
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


if __name__ == "__main__":
    main(sys.argv[1])
