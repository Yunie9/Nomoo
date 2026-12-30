#!/usr/bin/env python3
"""Exercise shortcut overrides through the bundled CLI using a private Nomoo instance."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


def main(app, cli):
    with tempfile.TemporaryDirectory(prefix="nomoo-keys-", dir="/tmp") as directory:
        root = Path(directory)
        socket = root / "app.sock"
        settings, monaco = root / "settings.jsonc", root / "keybindings.jsonc"
        environment = {k: v for k, v in os.environ.items() if not k.startswith("NOMOO_")}
        environment["NOMOO_SOCKET_PATH"] = str(socket)

        def keys(*args, code=0):
            command = [cli, "keybinding", *args, "--json"]
            result = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=8)
            assert result.returncode == code, (args, result.returncode, result.stdout, result.stderr)
            obj = json.loads(result.stdout)
            assert obj["ok"] == (code == 0)
            return obj["data" if code == 0 else "error"]

        for run in range(2):
            proc = subprocess.Popen([app, "--test-state-and-socket", root / "state.json", socket])
            try:
                for _ in range(100):
                    if socket.exists() or proc.poll() is not None:
                        break
                    time.sleep(.1)
                assert proc.poll() is None and socket.exists()
                editor_id = "editor.action.commentLine"
                if not run:
                    initial = settings.read_bytes()
                    activity = keys("list", "--scope", "activity")
                    assert any(item["id"] == "activitySearch" and item["key"] == "cmd+f" for item in activity)
                    assert all(item["scope"] == "activity" for item in activity)
                    assert keys("check", "splitRight", "cmd+d")["available"]
                    assert not keys("check", "cmd+d")["available"]
                    assert keys("check", "cmd+d", "--scope", "activity")["available"]
                    assert not keys("check", "cmd+w", "--scope", "activity")["available"]
                    assert not keys("check", "cmd+k cmd+h", "--scope", "editor")["available"]
                    assert keys("get", "undo")["scope"] == "app"
                    assert keys("get", "undo", "--scope", "editor")["overrides"] == []
                    assert keys("set", "splitRight", "cmd+t", code=7)["code"] == "CONFLICT"
                    assert keys("set", "splitRight", "x", code=64)["code"] == "INVALID_ARGUMENT"
                    assert keys("get", "unknown", code=64)["code"] == "INVALID_ARGUMENT"
                    assert settings.read_bytes() == initial
                    assert keys("set", "splitRight", "cmd+alt+r")["display"] == "⌥⌘R"
                    assert keys("set", "activitySearch", "")["key"] == ""
                    assert keys("set", editor_id, "cmd+k cmd+c")["key"] == "cmd+k cmd+c"
                    delete = "editor.action.deleteLines"
                    prefix = keys("check", delete, "CMD+K")
                    assert not prefix["available"] and [item["id"] for item in prefix["conflicts"]] == [editor_id]
                    assert keys("set", delete, "cmd+k", code=7)["code"] == "CONFLICT"
                    assert keys("check", delete, "cmd+k cmd+y")["available"]
                    assert keys("check", "activitySearch", "cmd+k")["available"]
                    assert keys("check", "copy", "cmd+c")["available"]
                    assert keys("set", "copy", "")["key"] == ""
                    assert not keys("check", "splitDown", "cmd+c")["available"]
                    assert keys("reset", "copy")["key"] == "cmd+c"
                    assert keys("set", "zoomIn", "")["key"] == ""
                    assert keys("set", delete, "shift+cmd+=")["key"] == "shift+cmd+="
                    zoom = keys("check", "zoomIn", "cmd+=")
                    assert not zoom["available"] and [item["id"] for item in zoom["conflicts"]] == [delete]
                    assert keys("reset", "zoomIn", code=7)["code"] == "CONFLICT"
                    assert keys("reset", delete)["overrides"] == []
                    assert keys("reset", "zoomIn")["key"] == "cmd+="
                    assert keys("set", "splitDown", "cmd+k", code=7)["code"] == "CONFLICT"
                    assert keys("set", editor_id, "alt+cmd+r", code=7)["code"] == "CONFLICT"
                else:
                    assert keys("get", "splitRight")["key"] == "alt+cmd+r"
                    assert keys("get", "activitySearch")["key"] == ""
                    assert keys("get", editor_id)["key"] == "cmd+k cmd+c"
                    assert keys("reset", "splitRight")["key"] == "cmd+d"
                    assert keys("reset", "activitySearch")["key"] == "cmd+f"
                    assert keys("reset", editor_id)["overrides"] == []
                    assert json.loads(monaco.read_text()).get("editor", {}).get("rules", []) == []
                    settings.write_text(settings.read_text() + "\n")
                    assert keys("set", "splitRight", "alt+cmd+r", code=7)["code"] == "CONFLICT"
                    assert keys("get", "splitRight")["key"] == "cmd+d"
            finally:
                if proc.poll() is None:
                    proc.send_signal(signal.SIGUSR1)
                    proc.wait(timeout=10)
                assert proc.returncode == 0 and not socket.exists()
        print("PASS binding queries, scope, collisions, editor overrides, restart, reset and stale config")


if __name__ == "__main__":
    main(*sys.argv[1:])
