#!/usr/bin/env python3
"""Exercise the real CLI and host with a dedicated temporary state file and socket."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


def check(app, cli):
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="nomoo-layout-") as tmp:
        folder = Path(tmp)
        socket = folder / "host.sock"
        env = {key: value for key, value in os.environ.items() if not key.startswith("NOMOO_")}
        env["NOMOO_SOCKET_PATH"] = str(socket)

        def run(*args, code=0, stdin=None, raw=False):
            command = [cli, *args] + ([] if raw else ["--json"])
            proc = subprocess.run(command, capture_output=True, text=True, timeout=12, env=env,
                                  input=stdin, cwd=folder)
            assert proc.returncode == code, (command, proc.returncode, proc.stdout, proc.stderr)
            if raw:
                return proc.stdout
            decoded = json.loads(proc.stdout)
            assert decoded["ok"] == (code == 0)
            return decoded["error" if code else "data"]

        host = subprocess.Popen([app, "--test-state-and-socket", folder / "state.json", socket], env=env)
        try:
            for _ in range(100):
                if socket.exists():
                    break
                assert host.poll() is None
                time.sleep(0.1)
            initial = run("tab", "list")[0]
            first = initial["id"]
            desk, pane = initial["deskId"], initial["paneId"]
            workspace = initial["workspaceId"]
            session = initial["sessionId"]
            env.update(NOMOO_TAB_ID=first, NOMOO_SESSION_ID=session, NOMOO_INSTANCE_ID=initial["instanceId"])

            key_checks = 0

            def same_input():
                nonlocal key_checks
                current = run("here")
                assert current["id"] == first and current["sessionId"] == session
                assert current["visible"] and current["selected"]
                # AppKit can give another app the key window at any time.
                # Compare the responder with its window in the same snapshot.
                rows = {row["id"]: row for row in run("tree")}
                window = rows[initial["windowId"]]
                assert window["focusedTabId"] == rows[desk]["focusedTabId"] == first
                assert rows[first]["focused"] == window["focused"], (rows[first], window)
                assert not any(t["focused"] for t in rows.values() if t["type"] == "tab" and t["id"] != first)
                key_checks += int(window["focused"])

            # Verify both ratio orientations. Swap pane identities, resize, merge and split off a tab.
            for direction in ["left", "down", "up", "right"]:
                new = run("pane", "split", "--direction", direction, "--ratio", "0.4", "--title", "Worker")
                target = new["paneId"]
                assert new["title"] == "Worker" and new["sessionId"] != session
                split = run("split", "list", "--desk", desk)[0]
                leading = direction in ["left", "up"]
                assert split["axis"] == ("sideBySide" if direction in ["left", "right"] else "stacked")
                assert split["children"] == ([target, pane] if leading else [pane, target])
                assert abs(split["ratio"] - (0.4 if leading else 0.6)) < .01
                if direction == "left":
                    # A tenth of the new pane is below the minimum width.
                    rejected = run("pane", "split", "--pane", target, "--direction", "right", "--ratio", "0.1", code=7)
                    assert rejected["code"] == "CONFLICT" and "Not enough space" in rejected["message"], rejected
                    assert run("split", "list", "--desk", desk) == [split]
                    assert run("tab", "get", new["id"])["sessionId"] == new["sessionId"]
                    same_input()
                run("pane", "resize", target, "--ratio", "0.3")
                updated = run("split", "get", split["id"])
                assert abs(updated["ratio"] - (0.3 if leading else 0.7)) < .01
                run("pane", "swap", target, "--with", pane)
                assert run("split", "get", split["id"])["children"] == split["children"][::-1]
                run("pane", "merge", target, "--with", pane)
                assert run("tab", "get", new["id"])["paneId"] == pane
                assert run("tab", "get", new["id"])["sessionId"] == new["sessionId"]
                same_input()
            again = run("tab", "split", new["id"], "--pane", pane, "--direction", "left")
            assert again["paneId"] != pane and again["sessionId"] == new["sessionId"]
            detached = run("tab", "split", "self", "--pane", "self", "--direction", "down")
            assert detached["paneId"] != pane and detached["sessionId"] == session
            same_input()
            run("pane", "merge", detached["paneId"], "--with", pane)
            same_input()
            other = run("--api", "2", "desk", "new", "--workspace", workspace, "--title", "Background")["desk"]["id"]
            run("tab", "move", first, "--desk", other, code=7)
            moved = run("tab", "move", new["id"], "--desk", other)
            assert moved["deskId"] == other and moved["sessionId"] == new["sessionId"]
            hidden = run("pane", "split", "--tab", new["id"], "--direction", "up")
            assert hidden["deskId"] == other and not hidden["visible"]
            run("pane", "split", "--tab", new["id"], "--ratio", "1", code=64)
            same_input()

            # Export is deliberately raw JSON by default. Apply creates fresh IDs without starting shells.
            raw = run("layout", "export", "--desk", other, raw=True)
            template = json.loads(raw)
            assert template["title"] == "Background" and template["split"] == "vertical"
            assert not any(item in raw for item in [other, new["id"], new["sessionId"]])
            assert run("layout", "check", "-", stdin=raw) == {"valid": True, "tabs": 3, "panes": 2}
            copy = run("layout", "apply", "-", "--workspace", workspace, stdin=raw)
            assert copy["id"] != other and not copy["selected"]
            assert all(not item["loaded"] for item in run("tab", "list", "--desk", copy["id"]))
            assert run("layout", "export", "--desk", copy["id"]) == template
            tools = {"version": 1, "tabs": [{"type": "files"}, {"type": "activity"}]}
            tool_desk = run("layout", "apply", "-", stdin=json.dumps(tools))
            tabs = run("tab", "list", "--desk", tool_desk["id"])
            assert [t["kind"] for t in tabs] == ["files", "activity"]
            assert all(not t.get("sessionId") and not t["loaded"] for t in tabs)
            exported = run("layout", "export", "--desk", tool_desk["id"])
            assert [t["type"] for t in exported["tabs"]] == ["files", "activity"]
            assert run("layout", "check", "-", stdin=json.dumps(exported))["valid"]
            folder.joinpath("sample.md").write_text("# Example\n")
            relative = {"version": 1, "tabs": [{"type": "file", "path": "sample.md"}]}
            source = folder / "relative.json"
            source.write_text(json.dumps(relative))
            page = run("layout", "apply", str(source))
            assert run("tab", "list", "--desk", page["id"])[0]["path"] == str(folder / "sample.md")

            # A move may not create two drafts for the same file, even when
            # the destination has never been displayed or uses a path alias.
            original = run("tab", "get", page["focusedTabId"])
            folder.joinpath("alias").symlink_to(".", target_is_directory=True)
            for path in ("sample.md", "alias/sample.md"):
                relative["tabs"][0]["path"] = path
                duplicate = run("layout", "apply", "-", stdin=json.dumps(relative))
                tab = run("tab", "get", duplicate["focusedTabId"])
                assert not tab["loaded"] and not original["loaded"]
                move = run("tab", "move", tab["id"], "--desk", page["id"], code=7)
                split = run("tab", "split", original["id"], "--pane", tab["paneId"], code=7)
                assert move["code"] == split["code"] == "CONFLICT"
                for before in (original, tab):
                    assert run("tab", "list", "--desk", before["deskId"]) == [before]

            folder.joinpath("other.md").write_text("# Other\n")
            relative["tabs"][0]["path"] = "other.md"
            unique = run("layout", "apply", "-", stdin=json.dumps(relative))
            moved = run("tab", "move", unique["focusedTabId"], "--desk", page["id"])
            assert moved["paneId"] == original["paneId"] and not moved["loaded"]
            split = run("tab", "split", moved["id"], "--pane", original["paneId"])
            assert split["deskId"] == page["id"] and split["paneId"] != original["paneId"]
            assert run("tab", "move", split["id"], "--pane", original["paneId"])["paneId"] == original["paneId"]
            print("PASS dormant desk moves reject duplicate file paths and aliases, allow same-desk splits")
            relative["tabs"][0]["command"] = "forbidden"
            run("layout", "apply", "-", stdin=json.dumps(relative), code=64)
            same_input()
            print(f"PASS layout CLI, four directions, focus ({key_checks} key-window checks), session retention, dormant templates and invalid input")
        finally:
            if host.poll() is None:
                host.send_signal(signal.SIGUSR1)
                host.wait(timeout=12)


if __name__ == "__main__":
    check(*(Path(arg).resolve() for arg in sys.argv[1:]))
