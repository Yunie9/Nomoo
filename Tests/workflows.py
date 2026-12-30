#!/usr/bin/env python3
"""Run the bundled app and CLI in a GUI session with private temporary state."""
import base64
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import uuid


def uuid_string():
    return str(uuid.uuid4()).upper()


def duplicate_window(window):
    """Seed a second window through the format actually written by Nomoo."""
    ids = {}

    def copy_value(value):
        if isinstance(value, dict):
            return {key: copy_value(item) for key, item in value.items()}
        if isinstance(value, list):
            return [copy_value(item) for item in value]
        if isinstance(value, str):
            try:
                uuid.UUID(value)
            except ValueError:
                return value
            return ids.setdefault(value, uuid_string())
        return value

    result = copy_value(window)
    result["workspaces"][0]["name"] = "Second window"
    return result


def main(app, cli):
    app = Path(app).resolve()
    cli = Path(cli).resolve()
    with tempfile.TemporaryDirectory(prefix="nomoo-test-", dir="/tmp") as temporary:
        root = Path(temporary)
        socket = root / "app.sock"
        state_file = root / "state.json"
        fixture = root / "preview.md"
        fixture.write_text("# Test preview\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n")
        environment = {k: v for k, v in os.environ.items() if not k.startswith("NOMOO_")}
        environment["NOMOO_SOCKET_PATH"] = str(socket)
        log = root / "app.log"
        process = None

        def start():
            nonlocal process
            with log.open("ab") as out:
                process = subprocess.Popen([app, "--test-state-and-socket", state_file, socket], stdout=out, stderr=out)
            for _ in range(100):
                if process.poll() is not None:
                    raise RuntimeError(f"App exited: {process.returncode}")
                if socket.exists():
                    probe = subprocess.run([cli, "workspace", "list", "--json"], env=environment,
                                           capture_output=True, timeout=5)
                    if probe.returncode == 0:
                        return
                time.sleep(0.1)
            raise RuntimeError("App automation socket did not become ready")

        def stop():
            nonlocal process
            assert process is not None
            process.send_signal(signal.SIGUSR1)
            assert process.wait(timeout=10) == 0
            assert not socket.exists()
            process = None

        def run(*arguments, pane=None, succeeds=True):
            env = environment if pane is None else {**environment, "NOMOO_PANE_ID": pane}
            result = subprocess.run([cli, *arguments], env=env, capture_output=True, text=True, timeout=12)
            assert (result.returncode == 0) == succeeds, (arguments, result.stdout, result.stderr)
            return result.stdout.strip() if succeeds else result.stderr

        def core(*args, pane=None, code=0, context=None):
            env = {**environment, **(context or {})}
            if pane:
                env["NOMOO_PANE_ID"] = pane
            result = subprocess.run([cli, *args, "--json"], env=env, capture_output=True, text=True, timeout=12)
            assert result.returncode == code, (args, result.returncode, result.stdout, result.stderr)
            reply = json.loads(result.stdout)
            assert reply["api"] == 2 and reply["ok"] == (code == 0)
            return reply["error" if code else "data"]

        def typed(prefix, raw):
            return prefix + "_" + base64.urlsafe_b64encode(uuid.UUID(raw).bytes).decode().rstrip("=")

        def workspaces():
            return json.loads(run("workspace", "list", "--json"))

        try:
            start()
            initial = workspaces()
            assert len(initial) == 1
            run("workspace", "new", "--cwd", str(root), "--name", "Working project")
            project = next(item for item in workspaces() if item["name"] == "Working project")
            first_pane = project["paneID"]
            right = run("pane", "split", "--right", pane=first_pane)
            bottom = run("pane", "split", "--down", "--target", right)
            assert len({first_pane, right, bottom}) == 3
            context = core("here", pane=first_pane)
            assert context["tabId"] == typed("tab", first_pane)
            assert context["workspaceId"] == typed("ws", project["id"])
            assert context["sessionId"].startswith("ses_")
            assert core("workspace", "get", "self", pane=first_pane)["rootDirectory"] is None
            root_path = str(root.resolve())
            changed = core("workspace", "set", "self", "--root", root_path, pane=first_pane)
            assert changed["rootDirectory"] == root_path, (changed, root_path)
            assert core("workspace", "set", "self", "--root", str(fixture), pane=first_pane, code=64)
            assert core("desk", "set", "self", "--root", root_path, pane=first_pane, code=64)
            assert core("workspace", "get", context["workspaceId"])["rootDirectory"] == root_path
            assert core("workspace", "set", "self", "--clear-root", pane=first_pane)["rootDirectory"] is None
            assert run("here", "--field", "deskId", pane=first_pane) == context["deskId"]
            assert core("tab", "get", context["shortId"])["id"] == context["tabId"]
            assert core("pane", "get", context["paneId"])["selectedTabId"] == context["id"]
            assert core("here", code=3)["code"] == "NO_CONTEXT"
            assert core("here", context={"NOMOO_TAB_ID":context["id"], "NOMOO_SESSION_ID":"stale"},
                        code=3)["code"] == "TARGET_GONE"
            assert len(core("tab", "list", "--workspace", "self", pane=first_pane)) == 3
            assert len(core("split", "list", "--desk", context["deskId"])) == 2
            assert "here" in core("capabilities")["actions"]
            assert core("tab", "set", context["shortId"], "--status", "oops", code=3)
            assert core("tab", "set", context["id"], "--meta", "bad key=x", code=64)
            pairs = [arg for i in range(8) for arg in ["--meta", f"k{i}=中文"]]
            updated = core("--api", "2", "tab", "set", "self", *pairs, "--status", "running", pane=first_pane)
            assert len(updated["metadata"]) == 8
            assert core("tab", "set", first_pane, "--meta", "extra=x", "--status", "oops", code=64)
            assert core("tab", "get", first_pane)["status"] == "running"
            assert core("tab", "set", first_pane, "--unset-meta", "k0", "--status", "").get("status") is None
            # Legacy commands should agree with the typed calling Tab when
            # both modern and legacy environment variables are present.
            environment["NOMOO_TAB_ID"] = context["id"]
            try:
                run("notify", "--status", "done", "--title", "Background task completed", pane=right)
            finally:
                del environment["NOMOO_TAB_ID"]
            assert core("tab", "get", first_pane)["unread"]
            assert core("tab", "get", first_pane)["unread"]
            legacy_notice = core("notification", "list", "--tab", first_pane)["items"][0]
            assert legacy_notice["kind"] == "done" and legacy_notice["unread"]
            assert core("notification", "read", legacy_notice["id"])["affected"] == 1
            assert core("notification", "read", legacy_notice["id"])["affected"] == 0
            core("tab", "set", first_pane, "--status", "waiting")
            notify = ["--api","2","notify","--kind","waiting","--title","Review","--body","Check file","--silent"]
            assert core(*notify, code=3)["code"] == "NO_CONTEXT"
            assert core("notification", "unread", "--workspace", "self", code=3)["code"] == "NO_CONTEXT"
            assert core(*notify, context={"NOMOO_TAB_ID":context["id"], "NOMOO_SESSION_ID":"stale"},
                        code=3)["code"] == "TARGET_GONE"
            sent = core(*notify, "--request-id","attempt-1",pane=first_pane)
            assert sent["systemDelivery"] == "suppressed" and sent["accepted"]
            assert core(*notify, "--request-id","attempt-1",pane=first_pane)["repeatCount"] == 1
            assert core(*notify,pane=first_pane)["repeatCount"] == 2
            run("notify","--title","Tests failed","--status","failed",pane=first_pane)
            unread = core("notification","unread")
            assert unread["unreadTabCount"] == 1 and unread["unreadNotificationCount"] == 2
            assert core("notification","list","--unread","--workspace","self","--limit","1",pane=first_pane)["total"] == 2
            assert core("notification","focus","--next")["tabId"] == context["id"]
            assert not core("notification","get",sent["id"])["unread"]
            assert core("tab","get",first_pane)["status"] == "waiting"
            assert core("notification","focus","--next",code=3)["code"] == "NO_UNREAD"
            assert core("notification","clear",code=64)
            assert core("notification","clear","--read")["affected"] == 3
            assert core(*notify, "--tab", uuid_string(), code=3)["code"] == "TARGET_GONE"
            waiting = core(*notify, pane=first_pane)
            assert core("notification","read","--tab","self",pane=first_pane)["affected"] == 1
            assert core("notification","clear",waiting["id"])["affected"] == 1
            assert core("notification","get",waiting["id"],code=3)["code"] == "TARGET_GONE"
            markdown = run("file", "open", str(fixture), "--target", bottom)
            assert any(tab["kind"] == "markdown" and tab["id"] == markdown for tab in workspaces()[1]["tabs"])
            source_file = run("file", "open", str(fixture), "--line", "3", "--target", first_pane)
            assert source_file == markdown
            project_tabs = {tab["id"]: tab for tab in workspaces()[1]["tabs"]}
            assert project_tabs[markdown]["paneID"] == project_tabs[bottom]["paneID"]
            assert project_tabs[source_file]["paneID"] in {project_tabs[right]["paneID"], project_tabs[bottom]["paneID"]}
            assert project_tabs[first_pane]["selected"]
            assert "no longer available" in run("notify", "--target", uuid_string(), "--status", "failed",
                                                 "--title", "Stale", succeeds=False)
            assert run("file", "open", str(fixture), "--line", "5", "--target", initial[0]["paneID"]) != markdown
            new_tab = run("tab", "new", "--target", initial[0]["paneID"])
            run("set", "--target", new_tab, "--title", "Build", "--status", "running")
            run("set", "--target", initial[0]["id"], "--title", "Tasks", "--status", "busy")
            preview = next(tab for tab in workspaces()[0]["tabs"] if tab["kind"] == "file")
            run("tab", "move", "--target", preview["id"], "--beside", new_tab, "--down")
            tasks = workspaces()[0]
            assert tasks["name"] == "Tasks" and tasks["status"] == "busy"
            tabs = {tab["id"]: tab for tab in tasks["tabs"]}
            assert tabs[new_tab]["title"] == "Build" and tabs[new_tab]["status"] == "running"
            assert tabs[new_tab]["groupID"] == tabs[preview["id"]]["groupID"]
            assert tabs[new_tab]["paneID"] != tabs[preview["id"]]["paneID"]
            run("tab", "move", "--merge", "--target", preview["id"], "--beside", new_tab)
            merged = {tab["id"]: tab for tab in workspaces()[0]["tabs"]}
            assert merged[new_tab]["paneID"] == merged[preview["id"]]["paneID"]
            assert not merged[new_tab]["selected"] and merged[preview["id"]]["selected"]
            layout_id = run("layout", "new", "--target", new_tab)
            outer = next(t for t in workspaces()[0]["tabs"] if t["layoutID"] == layout_id)
            assert outer["groupID"] == layout_id != tabs[new_tab]["layoutID"]
            run("set", "--target", outer["groupID"], "--title", "Review", "--status", "ready")
            assert workspaces()[0]["tabs"][-1]["layoutTitle"] == "Review"
            group_id = run("desk", "new", "--target", new_tab)
            assert group_id in run("group", "list")
            assert group_id in run("desk", "list")
            group = next(g for g in workspaces()[0]["desks"] if g["id"] == group_id)
            run("tab", "move", "--merge", "--target", preview["id"], "--beside", group["tabIDs"][0])
            moved = core("tab", "get", preview["id"])
            assert moved["deskId"] == typed("desk", group_id) and "sessionId" not in moved
            assert core("desk", "current", pane=new_tab)["id"] != moved["deskId"]
            groups = workspaces()[0]["groups"]
            assert [g["id"] for g in groups if preview["id"] in g["tabIDs"]] == [group_id]
            run("desk", "focus", layout_id)
            assert next(g for g in workspaces()[0]["groups"] if g["selected"])["id"] == layout_id
            stop()
            first_state = json.loads(state_file.read_text())
            assert len(first_state) == 1
            history = root / "state.json.history" / first_pane
            assert history.is_file() and history.stat().st_size > 0 and history.stat().st_mode & 0o077 == 0
            marker = "NOMOO_RESTORED_中文"
            sentinel = root / "must-not-execute"
            history.write_text(f"{marker}\ntouch '{sentinel}'\n" + "previous output\n" * 100)
            assert "windowFrame" in first_state[0]
            assert first_state[0]["selectedWorkspace"] == initial[0]["id"]
            selected = first_state[0]["workspaces"][1]
            tab = selected["tabs"][0]
            assert tab["focus"] == source_file
            # Switching workspaces can cancel a pending read. Until Monaco
            # confirms an offset, restoration must use the requested line.
            def saved_file(node):
                if "terminal" in node:
                    return [item for item in node["terminal"]["_0"]["tabs"] if "file" in item]
                return saved_file(node["pair"]["_3"]) + saved_file(node["pair"]["_4"])

            saved, = saved_file(tab["layout"])
            assert saved["id"] == source_file and saved["line"] == 3, saved
            if "position" in saved:
                position = saved["position"]
                lines = fixture.read_text().splitlines(keepends=True)
                start_offset = len("".join(lines[:2]))
                assert position["source"] and start_offset <= position["offset"] < start_offset + len(lines[2]), saved
            layout = json.dumps(tab["layout"])
            for pane in (first_pane, right, bottom):
                assert pane in layout
            assert "sideBySide" in layout and "stacked" in layout
            # Restore the split workspace as selected for the multi-window routing phase.
            first_state[0]["selectedWorkspace"] = selected["id"]
            # Reopen an old single-session leaf alongside the new multi-tab panes.
            legacy = first_state[0]["workspaces"][0]["tabs"][1]["layout"]["terminal"]
            legacy["_0"] = legacy["_0"]["tabs"][0]
            first_state.append(duplicate_window(first_state[0]))
            state_file.write_text(json.dumps(first_state))

            start()
            restored = workspaces()
            assert len(core("window", "list")) == 2
            assert core("notification","list")["total"] == 0
            assert core("tab", "get", context["id"], code=3)["code"] == "TARGET_GONE"
            renewed = [r for r in core("tree") if r.get("workspaceId") == context["workspaceId"]
                       and r.get("metadata", {}).get("k1") == "中文"]
            assert len(renewed) == 1 and len(renewed[0]["metadata"]) == 7
            assert renewed[0]["id"] != context["id"] and renewed[0]["sessionId"] != context["sessionId"]
            assert len({row["windowID"] for row in restored}) == 2
            assert len(restored) == 4
            assert first_pane not in [row.get("paneID") for row in restored]
            assert "no longer available" in run("pane", "split", "--right", "--target", bottom, succeeds=False)
            restored_project = next(row for row in restored if row["id"] == project["id"])
            restored_tasks = next(row for row in restored if row["id"] == initial[0]["id"])
            assert next(g for g in restored_tasks["groups"] if g["id"] == layout_id)["title"] == "Review"
            assert len({t["paneID"] for t in restored_project["tabs"]}) == 3
            assert sum(t["selected"] for t in restored_project["tabs"]) == 3
            before = restored_project["paneID"]
            after = run("pane", "split", "--right", "--target", before)
            created = run("workspace", "new", "--cwd", str(root), "--name", "Routed workspace", pane=before)
            run("notify", "--status", "done", "--title", "Across windows", pane=after)
            caller = core("here", pane=after)
            selected_before = [(w["id"], w["selectedWorkspaceId"], w["focusedTabId"]) for w in core("window", "list")]
            inactive = core("--api", "2", "desk", "new", "--workspace", "self", "--title", "Review",
                            "--cwd", str(root), pane=after)
            desk = inactive["desk"]["id"]
            anchor = inactive["tab"]["id"]
            assert inactive["workspace"]["id"] == caller["workspaceId"]
            assert core("desk", "get", desk)["focusedTabId"] == anchor
            extra = core("--api", "2", "tab", "new", "--desk", desk, "--title", "Tools")
            assert not extra["tab"]["selected"] and extra["tab"]["paneId"] == inactive["tab"]["paneId"]
            file_args = ["--api", "2", "file", "open", str(fixture) + "#L3", "--tab", anchor, "--placement", "right"]
            doc = run(*file_args, "--field", "tab.id")
            assert run(*file_args, "--field", "tab.id") == doc
            assert core("tab", "get", doc)["paneId"] != inactive["tab"]["paneId"]
            visible = core("window", "get", caller["windowId"])["focusedTabId"]
            assert core("tab", "get", visible)["visible"]
            assert core("--api", "2", "file", "open", str(fixture), "--tab", visible, code=7)
            new_ws = core("--api", "2", "workspace", "new", "--window", caller["windowId"],
                          "--title", "Background", "--root", root_path)
            assert new_ws["workspace"]["rootDirectory"] == root_path
            assert "rootDirectory" not in new_ws["desk"]
            assert not new_ws["workspace"]["selected"]
            assert selected_before == [(w["id"], w["selectedWorkspaceId"], w["focusedTabId"]) for w in core("window", "list")]
            # Warm reopen may happen before or after the UI refresh. Old notices stay closed either way.
            archive_id = new_ws["workspace"]["id"]
            background_notice = [*notify, "--tab", new_ws["tab"]["id"]]
            attempt = [*background_notice, "--request-id", "before-archive"]
            prior = core(*attempt)
            assert core("workspace", "close", archive_id)["archived"]
            assert core("workspace", "reopen", archive_id)["reusedSessions"]
            closed = core("notification", "get", prior["id"])
            assert closed["targetState"] == "closed" and not closed["unread"]
            assert core("notification", "focus", prior["id"], code=3)["code"] == "TARGET_GONE"
            assert core(*attempt, code=3)["code"] == "TARGET_GONE"
            fresh = core(*background_notice)
            assert fresh["id"] != prior["id"] and fresh["unread"] and fresh["sessionId"] == prior["sessionId"]
            assert core("--api", "2", "desk", "focus", desk)["selected"]
            moved_id = extra["tab"]["id"]
            notice_id = core(*notify,"--tab",moved_id)["id"]
            run("tab", "move", "--target", moved_id, "--beside", anchor, "--down")
            moved = core("here", context={"NOMOO_TAB_ID":moved_id, "NOMOO_SESSION_ID":extra["tab"]["sessionId"]})
            moved_notice = core("notification","get",notice_id)
            assert moved_notice["tabId"] == moved_id and moved_notice["targetState"] == "live"
            assert moved["sessionId"] == extra["tab"]["sessionId"] and moved["paneId"] != extra["tab"]["paneId"]
            assert core("tab", "focus", anchor)["selected"]
            stop()
            assert history.read_text().count(marker) == 1 and history.read_text().count("previous output") == 100
            assert not sentinel.exists()
            final = json.loads(state_file.read_text())
            target = next(window for window in final if window["id"] == project["windowID"])
            other = next(window for window in final if window["id"] != project["windowID"])
            assert first_pane in json.dumps(target)  # Stable history ID, distinct from the renewed live ID.
            assert after in json.dumps(target)
            assert after not in json.dumps(other)
            assert created in {row["id"] for row in target["workspaces"]}
            assert created not in {row["id"] for row in other["workspaces"]}
            print("PASS Core IDs, metadata, background creation, live context, isolated app and CLI, nested splits, notification routing, targeted Markdown open across workspaces, "
                  "layout restoration, fresh pane IDs, stale target rejection, and cross-window routing")
        except BaseException:
            if log.exists():
                print(log.read_text(errors="replace"), file=sys.stderr)
            raise
        finally:
            if process and process.poll() is None:
                process.terminate()
                process.wait(timeout=10)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: python3 Tests/workflows.py <Nomoo binary> <nomoo CLI>")
    main(*sys.argv[1:])
