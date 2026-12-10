#!/usr/bin/env python3
"""Build Fritz, exercise a synthetic chat through its UI, and capture the window."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parent.parent
PROMPT = "Can we close SYNC-42? Compare the Linear issue with GitHub PR #184, check the HTTP spec, and draft an update."
REPLY = """## Keep SYNC-42 open

PR #184 fixes retries when the server sends a delay in seconds. The Linear report describes a different case: the server sent a date, and sync retried immediately.

### What the spec says
[HTTP Semantics, §10.2.3](https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3) allows either format. The change covers only one.

### Draft for Linear
“Seconds are covered in #184. Before closing, add a test with an HTTP date 60 seconds in the future and verify sync waits the full minute.”"""
DRAFT = "Prepare that comment for my review."
ISSUE = "SYNC-42: Sync retries immediately after a 503. Retry-After contained an HTTP date one minute in the future."
PULL_REQUEST = "PR #184: Parse Retry-After as integer seconds. The new test checks a delay of 60 seconds."
RESEARCH = [
    ("read_file", {"path": "Linear-SYNC-42.txt"}, "one minute in the future"),
    ("read_file", {"path": "GitHub-PR-184.txt"}, "integer seconds"),
    ("run_command", {"command": "curl -fsSL --max-time 20 https://www.rfc-editor.org/rfc/rfc9110.txt | grep 'Retry-After = HTTP-date' | sort -u"}, "HTTP-date / delay-seconds"),
]


class ScreenshotProvider(BaseHTTPRequestHandler):
    """Keyless loopback fixture; this is example copy, not a model evaluation."""
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path != "/v1/models":
            self.send_error(404)
            return
        data = json.dumps({"data": [{"id": "screenshot-example", "name": "Example model"}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path != "/v1/chat/completions" or payload.get("model") != "screenshot-example":
            self.send_error(400)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        try:
            results = [m["content"] for m in payload["messages"] if m["role"] == "tool"]
            for result, (_, _, evidence) in zip(results, RESEARCH):
                if evidence not in result:
                    raise RuntimeError(f"Missing capture evidence: {evidence}")
            if len(results) < len(RESEARCH):
                name, arguments, _ = RESEARCH[len(results)]
                call = {"index": 0, "id": f"research-{len(results)}", "type": "function",
                        "function": {"name": name, "arguments": json.dumps(arguments)}}
                event = {"choices": [{"delta": {"tool_calls": [call]}, "finish_reason": "tool_calls"}]}
                self.wfile.write(f"data: {json.dumps(event)}\n\ndata: [DONE]\n\n".encode())
                return
            for offset in range(0, len(REPLY), 24):
                event = {"choices": [{"delta": {"content": REPLY[offset:offset + 24]}}]}
                self.wfile.write(f"data: {json.dumps(event)}\n\n".encode())
                self.wfile.flush()
                time.sleep(0.025)
            self.wfile.write(b'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n')
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass


def run(*args, **kwargs):
    return subprocess.run([str(arg) for arg in args], check=True, **kwargs)


def wait_for(description, predicate, timeout=30):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.2)
    raise RuntimeError(f"Timed out waiting for {description}.")


def applescript(pid, body, *args):
    # All UI operations target this launch's verified PID, never an app name.
    source = f'''on run argv
        tell application "System Events"
            tell first application process whose unix id is {pid}
                {body}
            end tell
        end tell
    end run'''
    return run("osascript", "-", *args, input=source, text=True, capture_output=True).stdout.strip()


def enter_message(pid, text):
    wait_for("the Message field", lambda: applescript(pid, '''set frontmost to true
    delay 0.2
    set allElements to get entire contents of window 1
    repeat with field in allElements
        try
            if role of field is "AXTextField" and description of field is "Message" then
                set value of attribute "AXFocused" of field to true
                keystroke "a" using command down
                keystroke (item 1 of argv)
                return "entered"
            end if
        end try
    end repeat
    return "waiting"''', text) == "entered")


def seed_workspace(data, connection_id):
    """Seed synthetic source records in a fresh, folder-attached project."""
    folder = data / "Sync client"
    folder.mkdir()
    (folder / "Linear-SYNC-42.txt").write_text(ISSUE)
    (folder / "GitHub-PR-184.txt").write_text(PULL_REQUEST)
    project_id = str(uuid.uuid4()).upper()
    thread_id = str(uuid.uuid4()).upper()
    with sqlite3.connect(data / "projects.sqlite") as db:
        db.execute("INSERT INTO projects(id, name, directory, created_at) VALUES (?, ?, ?, unixepoch())",
                   (project_id, folder.name, str(folder)))
        db.execute("""INSERT INTO threads(id, project_id, title, automatic_title, created_at, updated_at)
                      VALUES (?, ?, 'Retry timing review', 0, unixepoch(), unixepoch())""", (thread_id, project_id))
        preferences = {"connectionID": connection_id, "modelID": "screenshot-example", "draft": "",
                       "effort": "medium", "speed": "standard", "projectAccessOverride": "commands"}
        db.execute("INSERT INTO preferences VALUES (?, ?)", (thread_id, json.dumps(preferences)))
        db.execute("UPDATE navigation SET thread_id = ? WHERE singleton = 1", (thread_id,))
    return thread_id


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skip-build", action="store_true", help="Use this checkout's existing staged Release app")
    parser.add_argument("--width", type=int, default=1120, help="Window width in points (default: 1120)")
    parser.add_argument("--height", type=int, default=740, help="Window height in points (default: 740)")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("Capture requires macOS, a logged-in desktop, Accessibility and Screen Recording access.")
    if args.width < 900 or args.height < 620:
        parser.error("Fritz requires a window of at least 900 × 620 points.")
    app = ROOT / "dist/Fritz.app"
    scratch = ROOT / "dist/website-capture"
    scratch.mkdir(parents=True, exist_ok=True)
    helper = scratch / "capture-window"
    run("python3", ROOT / "scripts/build-cache.py", "xcrun", "swiftc", "-parse-as-library",
        ROOT / "scripts/website/capture-window.swift", "-o", helper)

    def app_pid():
        return int(run(helper, "pid", app, capture_output=True, text=True).stdout.strip())

    if app_pid():
        raise RuntimeError("This checkout's Release app is already running. Quit it before capturing.")
    if not args.skip_build:
        run("mise", "build", cwd=ROOT, env={**os.environ, "CONFIGURATION": "release"})
    with (app / "Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    if "FritzDataDirectory" in info or info["CFBundleIdentifier"] != "dev.fritz.app":
        raise RuntimeError("Capture requires the staged Release app so FRITZ_DATA_DIR is honored.")
    server = ThreadingHTTPServer(("127.0.0.1", 0), ScreenshotProvider)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    pid = 0
    temporary = tempfile.TemporaryDirectory(prefix="data-", dir=scratch)
    directory = temporary.name
    try:
        data = Path(directory)
        database = data / "projects.sqlite"
        env = {**os.environ, "FRITZ_DATA_DIR": directory, "FRITZ_MODELS_DIR": str(data / "Models")}
        provider = run(app / "Contents/Resources/fritz", "add-provider", "--name", "Screenshot example",
            "--provider", "openai-compatible", "--base-url", f"http://127.0.0.1:{server.server_port}/v1",
            "--model", "screenshot-example", "--default", env=env, capture_output=True)

        def launch():
            nonlocal pid
            run("open", "-n", "--env", f"FRITZ_DATA_DIR={directory}",
                "--env", f"FRITZ_MODELS_DIR={data / 'Models'}", app)
            pid = wait_for("the staged Fritz process", app_pid)
            print("Opened the staged Fritz app.", flush=True)
            wait_for("the chat window", lambda: applescript(pid, "return count of windows") != "0")

        def quit_app():
            nonlocal pid
            run(helper, "quit", app)
            wait_for("Fritz shutdown", lambda: app_pid() == 0)
            pid = 0

        launch()
        wait_for("workspace schema", lambda: database.exists())
        quit_app()
        thread_id = seed_workspace(data, json.loads(provider.stdout)["defaultConnectionId"])
        for appearance in ("light", "dark"):
            with sqlite3.connect(data / "workspace.sqlite") as db:
                db.execute("INSERT OR REPLACE INTO settings VALUES ('appearance', ?)", (json.dumps(appearance),))
            launch()
            applescript(pid, f'''set frontmost to true
                set position of window 1 to {{40, 60}}
                set size of window 1 to {{{args.width}, {args.height}}}
                return size of window 1''')
            # Find the real composer through Accessibility; Return invokes its normal send action.
            if appearance == "light":
                enter_message(pid, PROMPT)
                print("Entered the example prompt.", flush=True)

                def send_prompt():
                    with sqlite3.connect(database) as db:
                        if db.execute("SELECT count(*) FROM entries WHERE thread_id = ?", (thread_id,)).fetchone()[0]:
                            return True
                    applescript(pid, '''set frontmost to true
                        delay 0.2
                        set allElements to get entire contents of window 1
                        repeat with field in allElements
                            try
                                if role of field is "AXTextField" and description of field is "Message" then
                                    set value of attribute "AXFocused" of field to true
                                    key code 36
                                    exit repeat
                                end if
                            end try
                        end repeat''')
                    return False

                wait_for("the submitted prompt to be persisted", send_prompt)
                print("Sent the example prompt.", flush=True)

            def completed():
                with sqlite3.connect(database) as db:
                    row = db.execute("""SELECT preview, tool_count FROM entries
                                        WHERE thread_id = ? AND role = 'assistant' AND status = 1""",
                                     (thread_id,)).fetchone()
                return row and row[0].lstrip() == REPLY and row[1] == len(RESEARCH)

            wait_for("the completed, persisted example reply", completed)
            enter_message(pid, DRAFT)
            # Move keyboard focus out of the composer to avoid a blinking caret.
            applescript(pid, 'key code 48')
            time.sleep(1)  # Native Markdown and window materials finish rendering.
            size = applescript(pid, "return size of window 1")
            if size != f"{args.width}, {args.height}":
                raise RuntimeError(f"Window was clamped to {size}; use a larger display or smaller --width/--height.")
            run(helper, "capture", app, ROOT / f"website/public/fritz-{appearance}.png")
            quit_app()
    finally:
        if pid and app_pid() == pid:
            run(helper, "quit", app)
            wait_for("Fritz cleanup", lambda: app_pid() == 0)
        server.shutdown()
        server.server_close()
        temporary.cleanup()


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, sqlite3.Error, subprocess.CalledProcessError) as error:
        print(f"Capture failed: {error}", file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr.strip(), file=sys.stderr)
        sys.exit(1)
