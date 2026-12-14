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
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import NamedTuple

ROOT = Path(__file__).resolve().parent.parent


class Example(NamedTuple):
    prompt: str
    reply: str
    draft: str


WEBSITE = Example(
    "Plan a quiet weekend for two under $80. Keep Sunday morning free.",
    """## A slow weekend for two

| When | Plan | Cost |
| --- | --- | ---: |
| Saturday morning | Farmers’ market and coffee | $24 |
| Saturday afternoon | Picnic by the lake | $18 |
| Sunday afternoon | Matinee for two | $28 |

**Total for two · $70**

Sunday morning stays open. That leaves $10 for a pastry on the way home.""",
    "What if it rains on Saturday?",
)


README = Example(
    "I have 30 minutes and a balcony. What can I plant for summer?",
    """## Start a small herb garden

Pick a sunny spot and use pots with drainage holes.

| Herb | Where to put it | When to water |
| --- | --- | --- |
| Basil | Full sun | When the surface dries |
| Mint | Its own pot, part shade | Keep the soil damp |
| Thyme | Full sun | Let the soil dry out |

**Short on space?** Start with basil. One pot is enough for a few leaves to tear over pasta.""",
    "What if my balcony only gets morning sun?",
)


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
            reply = self.server.example.reply
            for offset in range(0, len(reply), 24):
                event = {"choices": [{"delta": {"content": reply[offset:offset + 24]}}]}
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


def seed_workspace(data, connection_id):
    """Use the conversation created on first launch in the disposable profile."""
    with sqlite3.connect(data / "projects.sqlite") as db:
        thread_id, = db.execute("SELECT id FROM threads").fetchone()
        preferences = {"connectionID": connection_id, "modelID": "screenshot-example", "draft": "",
                       "effort": "medium", "speed": "standard"}
        db.execute("INSERT OR REPLACE INTO preferences VALUES (?, ?)", (thread_id, json.dumps(preferences)))
    return thread_id


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--readme", action="store_true", help="Capture chat and Local Models for the GitHub README")
    parser.add_argument("--skip-build", action="store_true", help="Use this checkout's existing staged Release app")
    parser.add_argument("--width", type=int, default=600, help="Window width in points (default: 600)")
    parser.add_argument("--height", type=int, default=620, help="Window height in points (default: 620)")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("Capture requires macOS, a logged-in desktop, Accessibility and Screen Recording access.")
    if args.width < 540 or args.height < 440:
        parser.error("Fritz requires a window of at least 540 × 440 points.")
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
    example = README if args.readme else WEBSITE
    output = ROOT / ("docs/screenshots" if args.readme else "website/public")
    output.mkdir(parents=True, exist_ok=True)
    server = ThreadingHTTPServer(("127.0.0.1", 0), ScreenshotProvider)
    server.example = example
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

        def enter_message(text, action):
            wait_for("the Message field", lambda: run(
                helper, "message", app, text, action, capture_output=True, text=True
            ).stdout.strip() == "entered")

        def launch():
            nonlocal pid
            run("open", "-n", "--env", f"FRITZ_DATA_DIR={directory}",
                "--env", f"FRITZ_MODELS_DIR={data / 'Models'}", app,
                "--args", "-ApplePersistenceIgnoreState", "YES")
            pid = wait_for("the staged Fritz process", app_pid)
            print("Opened the staged Fritz app.", flush=True)
            wait_for("the chat window", lambda: applescript(pid, 'return exists window "Fritz"') == "true")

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
            time.sleep(1)
            if appearance == "light":
                enter_message(example.prompt, "send")

            def completed():
                with sqlite3.connect(database) as db:
                    row = db.execute("""SELECT preview, tool_count FROM entries
                                        WHERE thread_id = ? AND role = 'assistant' AND status = 1""",
                                     (thread_id,)).fetchone()
                return row and row[0].lstrip() == example.reply and row[1] == 0

            wait_for("the completed, persisted example reply", completed)
            enter_message(example.draft, "draft")

            time.sleep(1)  # Native Markdown and window materials finish rendering.
            size = applescript(pid, "return size of window 1")
            if size != f"{args.width}, {args.height}":
                raise RuntimeError(f"Window was clamped to {size}; use a larger display or smaller --width/--height.")
            prefix = "chat" if args.readme else "fritz"
            run(helper, "capture", app, output / f"{prefix}-{appearance}.png")
            if args.readme:
                applescript(pid, 'click menu item "Local Models…" of menu 1 of menu bar item "Models" of menu bar 1')
                wait_for("Local Models", lambda: applescript(pid, 'return exists window "Local Models"') == "true")
                # Keep just the catalog visible to the single-window capture helper.
                applescript(pid, '''set position of window "Local Models" to {40, 60}
                    set size of window "Local Models" to {1120, 485}
                    set value of attribute "AXMinimized" of window "Fritz" to true''')
                time.sleep(2)
                if applescript(pid, 'return size of window "Local Models"') != "1120, 485":
                    raise RuntimeError("Local Models requires room for a 1120 × 485 point window.")
                run(helper, "capture", app, output / f"local-models-{appearance}.png")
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
