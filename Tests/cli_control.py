#!/usr/bin/env python3
"""Lifecycle, action discovery and ordered batch smoke tests in a disposable app instance."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


def check(app, cli):
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="nomoo-control-") as tmp:
        folder = Path(tmp)
        socket = folder / "control.sock"
        env = {key: value for key, value in os.environ.items() if not key.startswith("NOMOO_")}
        env["NOMOO_SOCKET_PATH"] = str(socket)

        def run(*args, code=0, steps=None):
            cmd = [cli, *args]
            cmd.insert(cmd.index("--") if "--" in cmd else len(cmd), "--json")
            result = subprocess.run(cmd, env=env, cwd=tmp, capture_output=True, text=True, timeout=12,
                                    input=None if steps is None else json.dumps(steps))
            assert result.returncode == code, (cmd, result.returncode, result.stdout, result.stderr)
            value = json.loads(result.stdout)
            assert value["ok"] == (not code), value
            return value["data"] if "data" in value else value["error"]

        def start():
            proc = subprocess.Popen([app, "--test-state-and-socket", folder/"state.json", socket], env=env)
            for _ in range(120):
                if socket.exists():
                    return proc
                assert proc.poll() is None
                time.sleep(.05)
            proc.terminate()
            proc.wait(timeout=10)
            raise AssertionError("Instance did not start")

        def stop():
            if host.poll() is None:
                host.send_signal(signal.SIGUSR1)
                assert host.wait(timeout=12) == 0 and not socket.exists()

        def close(kind, target, action="close", during=None):
            preview = run(kind, action, target, "--dry-run")
            assert preview["tabIds"] and preview["dirtyTabIds"] == []
            op = run(kind, action, target, "--yes", "--if-revision", preview["revision"])
            if during:
                assert op["state"] == "pending", op
                during()
            for _ in range(100):
                op = run("operation", "get", op["operationId"])
                if op["state"] != "pending":
                    break
                time.sleep(.1)
            assert op["state"] == "completed", op

        schema = run("schema")
        assert "terminal.read" in schema["actions"] and "keybinding.get" in schema["actions"]
        assert "waiting" in run("help", "notify")["usage"]
        assert "terminal" in run("help")["subcommands"]
        assert run("terminal", "type", "test", "--help")["command"] == "terminal type"
        # There is no listener yet. Ambiguous calls must fail before any operation
        # or process probe, including --option=value and duplicate guards.
        for args in [
            ("terminal", "type", "test", "--tab", "self", "--tab=self"),
            ("terminal", "spawn", "--cwd", "", "--", "/usr/bin/true"),
            ("tab", "new", "--desk=self", "--desk", "self"),
            ("tab", "close", "self", "--yes", "--if-revision", "a", "--if-revision=b"),
            ("tab", "unknown"),
            ("keybinding", "set", "splitRight", "cmd+d", "--quiet"),
        ]:
            assert run(*args, code=64)["code"] == "INVALID_ARGUMENT"
        for args in [("pane", "split"), ("keybinding", "get"), ("desk", "close"), ("batch",)]:
            assert "--invalid" in run(*args, "--invalid", code=64)["message"]
        assert run("tree", code=9)["retryable"] is True
        assert run("tab", "new", code=9)["retryable"] is False
        assert run("terminal", "spawn", "--", "/usr/bin/true", "--tab", "--tab",
                   code=9)["retryable"] is False
        for path in ("", ".id", "tab..id"):
            invalid = subprocess.run([cli, "tab", "new", "--field", path], env=env,
                                     capture_output=True, text=True, timeout=3)
            assert invalid.returncode == 64 and not invalid.stdout, invalid
        too_large = [{"id":"big","action":"file.open","params":{"path":"x"*17000}}]
        assert run("batch", steps=too_large, code=10)["code"] == "TOO_LARGE"
        assert run("batch", steps=[{"id":"a","action":"desk.new","params":{"cwd":""}}],
                   code=64)["code"] == "INVALID_ARGUMENT"
        for shell in ("zsh", "bash", "fish"):
            source = subprocess.check_output([cli,"completion",shell],env=env,text=True)
            assert "terminal" in source and "keybinding" in source
            if shell != "fish":
                subprocess.run(["/bin/"+shell,"-n"],input=source,text=True,check=True)
        host = start()
        try:
            assert set(run("capabilities")["actions"]) == set(schema["actions"])
            assert any(a["id"] == "splitRight" and a["shortcut"] == "⌘D" for a in run("action","list"))
            caller = run("tab","list")[0]
            env.update(NOMOO_TAB_ID=caller["id"],NOMOO_SESSION_ID=caller["sessionId"],NOMOO_INSTANCE_ID=caller["instanceId"])
            steps = [{"id":"dev","action":"desk.new","params":{"workspace":"self","title":"Dev"}},
                     {"id":"build","action":"tab.new","params":{"desk":{"$ref":"dev.desk.id"},"title":"Build"}},
                     {"id":"status","action":"tab.set","params":{"id":{"$ref":"build.tab.id"},"status":"running"}},
                     {"id":"msg","action":"notify","params":{"tab":{"$ref":"build.tab.id"},"kind":"waiting","title":"Review","silent":True}}]
            assert run("batch",steps=steps+[steps[0]],code=64)["code"]=="INVALID_ARGUMENT"
            assert len(run("--api","2","desk","list")) == 1
            result = run("batch",steps=steps+[
                {"id":"again","action":"notify","params":{"tab":{"$ref":"build.tab.id"},
                 "kind":{"$ref":"msg.kind"},"title":"Review again","silent":True}}
            ])
            assert result[2]["data"]["status"] == "running" and result[3]["data"]["accepted"]
            assert result[4]["data"]["kind"] == "waiting" and result[4]["data"]["accepted"]
            assert result[0]["data"]["workspace"]["rootDirectory"] is None
            desk = result[0]["data"]["desk"]["id"]
            tab = result[1]["data"]["tab"]["id"]
            assert run("here")["visible"]
            assert run("action","run","newTab","--tab",tab,code=7)["code"] == "CONFLICT"
            if run("here")["focused"]:
                assert run("action","run","toggleSidebar")["dispatched"]
                assert run("action","run","toggleSidebar")["dispatched"]
            assert run("desk","next")["id"] == desk
            assert run("desk","prev",desk)["id"] == caller["deskId"]
            stale = run("desk","close",desk,"--dry-run")
            assert run("desk","close",desk,code=6)["code"] == "CONFIRMATION_REQUIRED"
            run("tab","new","--desk",desk)
            assert run("desk","close",desk,"--yes","--if-revision",stale["revision"],code=7)["code"] == "CONFLICT"
            close("tab",tab)
            assert run("tab","get",tab,code=3)["code"]=="TARGET_GONE"
            close("desk",desk)
            assert len(run("--api","2","desk","list"))==1
            partial = [{"id":"bad","action":"tab.get","params":{"id":tab}},steps[0]]
            assert [x["state"] for x in run("batch",steps=partial,code=3)]==["failed","skipped"]
            independent = [partial[0], {"id":"dependent","action":"tab.get","params":{"id":{"$ref":"bad.id"}}},
                           {"id":"self","action":"tab.get","params":{"id":"self"}}]
            resumed = run("batch", "--continue-on-error", steps=independent, code=3)
            assert [x["state"] for x in resumed] == ["failed", "skipped", "completed"]
            assert resumed[2]["data"]["id"] == caller["id"]
            split = run("pane","split","--direction","right")
            # A fresh PTY changes foreground jobs as login hands off to the shell.
            run("terminal","wait","--tab",split["id"],"--idle","0.35","--timeout","5")
            close("pane",split["paneId"])
            assert run("here")["sessionId"] == caller["sessionId"]
            # Closing a running Tab must let its own job handle Ctrl+C first.
            marker = folder / "interrupted"
            release = folder / "allow-exit"
            program = ("import os,signal,sys,time\n"
                       "def stop(sig, frame):\n"
                       "    with open(sys.argv[1], 'w') as f: f.write(str(sig))\n"
                       "    while not os.path.exists(sys.argv[2]): time.sleep(.01)\n"
                       "    sys.exit(0)\n"
                       "signal.signal(signal.SIGINT,stop)\n"
                       "print('CLOSE_READY',flush=True)\n"
                       "time.sleep(15)")
            running = run("terminal","spawn","--",sys.executable,"-c",program,str(marker),str(release))["tabId"]
            run("terminal","wait","--tab",running,"--text","CLOSE_READY","--timeout","5")
            notice = run("--api","2","notify","--kind","waiting","--title","Closing","--silent","--tab",running)

            # Block layout publication before interrupting the foreground job.
            state = folder / "state.json"
            backup = folder / "state.backup"
            if state.exists():
                state.rename(backup)
            state.mkdir()
            try:
                preview = run("tab", "close", running, "--dry-run")
                op = run("tab", "close", running, "--yes", "--if-revision", preview["revision"])
                for _ in range(100):
                    if op["state"] != "pending":
                        break
                    time.sleep(.05)
                    op = run("operation", "get", op["operationId"])
                assert op["state"] == "failed" and "before stopping" in op["message"], op
                assert not marker.exists() and run("tab", "get", running)["id"] == running
            finally:
                state.rmdir()
                if backup.exists():
                    backup.rename(state)
            print("PASS failed checkpoint leaves foreground job running and allows retry")

            def while_closing():
                try:
                    assert run("tab","get",running)["id"] == running
                    for command in [
                        ("tab","set",running,"--title","Too late"),
                        ("--api","2","desk","focus",caller["deskId"]),
                        ("pane","split","--tab",running),
                        ("tab","close",running,"--dry-run"),
                        ("notification","focus",notice["id"])
                    ]:
                        assert run(*command,code=7)["code"] == "BUSY", command
                    assert run("notification","get",notice["id"])["unread"]
                finally:
                    release.touch()

            close("tab",running,during=while_closing)
            assert marker.read_text() == str(int(signal.SIGINT))
            assert run("here")["sessionId"] == caller["sessionId"]
            created = run("workspace","new","--title","History")
            ws = created["workspace"]["id"]
            assert run("tab","list","--workspace",ws,"--desk",caller["deskId"],code=7)["code"] == "CONFLICT"
            assert run("tab","list","--workspace",ws,"--desk",created["desk"]["id"])[0]["id"] == created["tab"]["id"]
            assert run("workspace","close",ws,"--dry-run")["archive"]
            assert run("workspace","close",ws)["archived"]
            history = run("workspace","history")[0]
            assert history["id"] == ws and history["inMemory"] and history["running"]
            assert run("workspace","reopen",ws)["reusedSessions"]
            assert run("here")["visible"]
            assert run("tab","get",created["tab"]["id"])["sessionId"] == created["tab"]["sessionId"]
            run("workspace","close",ws)
            close("workspace",ws,"delete")
            assert not run("workspace","history")
            # A file-only Desk can stay in memory without a single live terminal.
            files = run("workspace","new","--title","Files")
            ws = files["workspace"]["id"]
            (folder / "example.md").write_text("# Demo")
            template = {"version": 1, "tabs": [{"type": "file", "path": "example.md"}]}
            (folder / "layout.json").write_text(json.dumps(template))
            run("layout", "apply", "layout.json", "--workspace", ws)
            run("terminal","wait","--tab",files["tab"]["id"],"--idle","0.35","--timeout","5")
            close("desk", files["desk"]["id"])
            run("workspace","close",ws)
            history = run("workspace","history")[0]
            assert history["inMemory"] and not history["running"], history
            assert not run("workspace","reopen",ws)["reusedSessions"]
            run("workspace","close",ws)
            close("workspace",ws,"delete")
            ws = run("workspace","new","--title","Restart")["workspace"]["id"]
            run("workspace","close",ws)
            stop()
            host = start()
            assert not run("workspace","reopen",ws)["reusedSessions"]
            assert run("--api","2","workspace","get",ws)["title"] == "Restart"
            assert not run("workspace","history")
            stop()
            config = folder / "settings.jsonc"
            options = json.loads(config.read_text())
            options["privacy"] = {"allowTerminalCLI": False, "saveTerminalOutput": False}
            config.write_text(json.dumps(options))
            snapshots = folder / "state.json.history"
            def saved_output():
                return {path.name: path.stat().st_mtime_ns for path in snapshots.glob("*")}
            before = saved_output()
            assert before, "Missing output snapshots before disabling history"
            host = start()
            assert not any(item.startswith("terminal.") for item in run("capabilities")["actions"])
            current = run("tab","list")[0]
            target = current["id"]
            assert run("--api","2","workspace","list")
            assert run("--api","2","layout","export","--desk",current["deskId"])
            notice = run("--api","2","notify","--kind","waiting","--title","Privacy","--silent","--tab",target)
            assert run("notification","get",notice["id"])["title"] == "Privacy"
            for verb, args in [("read", []), ("type", ["test"]), ("spawn", ["--", "/usr/bin/true"])]:
                assert run("terminal",verb,"--tab",target,*args,code=5)["code"] == "DENIED"
            def shortcut(path, code=0, external=False):
                context = {"NOMOO_SOCKET_PATH": str(socket)} if external else env
                result = subprocess.run([cli, path], cwd=folder, env=context, text=True,
                                        capture_output=True, timeout=12)
                assert result.returncode == code and not result.stdout, (path, result)

            env.update(NOMOO_TAB_ID=target, NOMOO_SESSION_ID=current["sessionId"],
                       NOMOO_INSTANCE_ID=current["instanceId"])
            project = folder / "中文 project"
            project.mkdir()
            sample = project / "notes.txt"
            sample.write_text("first\nsecond\nthird\n")
            shortcut(".")
            opened = next(w for w in run("--api", "2", "workspace", "list") if w["selected"])
            assert Path(opened["rootDirectory"]).samefile(folder)
            shortcut(str(project))
            shortcut(str(folder), external=True)
            roots = run("--api", "2", "workspace", "list")
            assert [w["id"] for w in roots if w["selected"]] == [opened["id"]]
            assert sum(bool(w["rootDirectory"]) and Path(w["rootDirectory"]).samefile(folder) for w in roots) == 1
            shortcut("中文 project/notes.txt:2")
            shortcut(str(sample))
            files = [t for t in run("tab", "list") if t.get("path") and Path(t["path"]).samefile(sample)]
            assert len(files) == 1 and files[0]["visible"] and files[0]["deskId"] == current["deskId"]
            literal = project / "notes.txt:2"
            literal.write_text("literal")
            shortcut(str(literal))
            assert any(t["visible"] and t.get("path") and Path(t["path"]).samefile(literal) for t in run("tab", "list"))
            (folder / "tree").write_text("reserved name")
            assert run("tree")
            shortcut("./tree", external=True)
            shortcut("missing.txt", code=64)
            shortcut("中文 project/notes.txt:0", code=64)
            print("PASS foreground shortcuts, exact names, caller targeting and workspace reuse")
            stop()
            assert saved_output() == before, "Output saved after disabling snapshots"
            print("PASS CLI help, actions, batches, safe close, live/file-only/cold archive restore and privacy settings")
        finally:
            stop()


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve(),Path(sys.argv[2]).resolve())
