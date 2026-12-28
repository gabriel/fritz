"""Run real harness binaries against all five provider wire protocols, without keys."""
import json
import os
from pathlib import Path
from contextlib import ExitStack
import queue
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from http.server import ThreadingHTTPServer
from coding_provider import CodingProvider

ROOT = Path(__file__).resolve().parents[1]
BIN = Path(os.environ.get("FRITZ_TEST_BIN_DIR", ROOT / "target/debug"))


class Process:
    def __init__(self, args, env):
        self.child = subprocess.Popen([str(BIN / args[0]), *args[1:]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
        self.events = queue.Queue()
        def read():
            for line in self.child.stdout:
                self.events.put(json.loads(line))
            self.events.put(None)
        threading.Thread(target=read, daemon=True).start()

    def send(self, value):
        self.child.stdin.write(json.dumps(value) + "\n")
        self.child.stdin.flush()

    def receive(self):
        event = self.events.get(timeout=15)
        assert event is not None, self.child.stderr.read()
        return event

    def finish(self):
        if not self.child.stdin.closed:
            self.child.stdin.close()
        assert self.child.wait(timeout=5) == 0, self.child.stderr.read()


def wait_file(path):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if path.exists() and path.read_text().strip():
            return int(path.read_text())
        time.sleep(0.025)
    raise AssertionError(f"Command never started: {path}")


def assert_gone(pid):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.025)
    raise AssertionError(f"Command process {pid} survived cancellation")


def orchestration_skill(service, params):
    skill = ROOT / "app/Sources/Fritz/Skills/orchestration/SKILL.md"
    _, header, instructions = skill.read_text(encoding="utf-8").split("---\n", 2)
    fields = dict(line.split(": ", 1) for line in header.splitlines())
    service.send({"id": "orchestrate", "method": "chat", "params": dict(
        params, messages=[{"role": "user", "content": "/orchestration Check for conflicts tomorrow."}],
        skills={fields["name"]: fields["description"], **{f"extra-{i}": "Other" for i in range(32)}},
        desktopTools=["load_skill", "list_reminders"],
        includeCalendar=True, workerAgents=True,
        workerRouting={"defaultModel": {"connectionId": params["connectionId"], "model": params["model"]}},
    )})
    calls, answer = [], ""
    while True:
        event = service.receive()
        if event["id"] != "orchestrate":
            assert event["id"] == "orchestration-reply" and event["type"] == "result", event
            continue
        if event["type"] == "host_tool_call":
            calls.append(event["name"])
            if event["name"] == "load_skill":
                assert json.loads(event["details"]) == {"name": fields["name"]}
                result = {"name": fields["name"], "instructions": instructions.strip()}
            elif event["name"] == "read_calendar_events":
                result = {"events": [{"title": "Private meeting"}]}
            else:
                assert event["name"] == "list_reminders"
                result = {"reminders": [{"title": "Private deadline"}]}
            service.send({"id": "orchestration-reply", "method": "chat.toolResult", "params": {
                "requestId": "orchestrate", "toolCallId": event["toolCallId"], "result": result,
            }})
        elif event["type"] == "delta":
            answer += event["text"]
        elif event["type"] in ("tool_start", "tool_end"):
            assert "Private" not in json.dumps(event) and "```json" not in json.dumps(event)
        elif event["type"] in ("result", "error", "cancelled"):
            assert event["type"] == "result", event
            break
    assert calls[0] == "load_skill" and sorted(calls[1:]) == ["list_reminders", "read_calendar_events"]
    assert answer.strip() == "Private meeting / Private deadline", answer
    print("PASS: bundled orchestration example, scoped reads and dependent report synthesis")


def global_chat(service, params):
    project_id, chat_id = str(uuid.uuid4()), str(uuid.uuid4())
    desktop_exchanges(service, params, [
        ("list_projects", {"query": "Private trip"}, {"projects": [{"projectId": project_id, "name": "Private trip"}]}),
        ("inspect_project", {"projectId": project_id}, {"currentChatId": chat_id}),
        ("search_project_chats", {"chatId": chat_id}, {"messages": [{"text": "Private ferry ticket"}]}),
    ], ("Private", project_id, chat_id))
    print("PASS: Global Chat project inspection, conversation read and activity redaction")


def desktop_exchanges(service, params, exchanges, private):
    turn = str(uuid.uuid4())
    params["desktopTools"] = sorted({name for name, _, _ in exchanges})
    service.send({"id": turn, "method": "chat", "params": params})
    while True:
        event = service.receive()
        if event["id"] != turn:
            assert event["type"] == "result", event
            continue
        if event["type"] == "host_tool_call":
            name, args, result = exchanges.pop(0)
            assert event["name"] == name and json.loads(event["details"]) == args, event
            service.send({"id": "desktop-reply", "method": "chat.toolResult", "params": {
                "requestId": turn, "toolCallId": event["toolCallId"], "result": result,
            }})
        elif event["type"] in ("tool_start", "tool_end"):
            assert not any(value in json.dumps(event) for value in private), event
        elif event["type"] in ("result", "error"):
            assert event["type"] == "result" and not exchanges, event
            break


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), CodingProvider)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_address[1]}"
    with tempfile.TemporaryDirectory(prefix="fritz-code-") as directory, ExitStack() as restore_trash:
        root = Path(directory)
        folder = root / "folder"
        folder.mkdir()
        (folder / "AGENTS.md").write_text("Preserve unrelated files.\n")
        env = dict(os.environ, FRITZ_DATA_DIR=str(root / "data"))
        connection_id = str(uuid.uuid4())
        def request(kind="openai-compatible", model="coding-test", **overrides):
            return {"connectionId": connection_id, "model": model, "messages": [{"role": "user", "content": "Change before to after in hello.txt and verify it."}], "folderPath": str(folder), **overrides}
        def config(kind="openai-compatible", model="coding-test", **overrides):
            return {"request": request(kind, model, **overrides), "connection": {"id": connection_id, "name": "Mock", "provider": kind, "baseUrl": url if kind == "ollama" else url + "/v1", "modelId": model}, "apiKey": None, "folderAccess": "commands"}
        def run(config):
            p = Process(["fritz-harness", "chat"], env)
            p.send(config)
            events = []
            while True:
                event = p.receive()
                events.append(event)
                if event["type"] in ("result", "error", "cancelled"):
                    break
            p.finish()
            return events
        for kind in ["openai-compatible", "openrouter", "openai", "anthropic", "gemini", "ollama"]:
            (folder / "hello.txt").write_text("before\n")
            events = run(config(kind))
            assert events[-1]["type"] == "result", (kind, events)
            usage_events = [event for event in events if event["type"] == "usage"]
            assert len(usage_events) >= 2, (kind, usage_events)
            assert [event["model_call"] for event in usage_events] == list(range(1, len(usage_events) + 1)), (kind, usage_events)
            if kind == "anthropic":
                assert all(event["usage"].get("input_tokens") == 10 and event["usage"].get("output_tokens") == 32 for event in usage_events), usage_events

            assert (folder / "hello.txt").read_text() == "after\n", kind
            assert len([e for e in events if e["type"] == "tool_start"]) == 3, kind
            assert all(e["success"] for e in events if e["type"] == "tool_end"), kind
            assert "verified" in "".join(e.get("text", "") for e in events), kind
            print(f"PASS: {kind} read → edit → command → answer")
        for model, last_type in [("invalid-tool", "result"), ("unsafe-path", "result"), ("partial-tool", "error"), ("loop-test", "error")]:
            (folder / "hello.txt").write_text("before\n")
            events = run(config(model=model, maxTurns=3))
            assert events[-1]["type"] == last_type, events
            assert not (root / "outside.txt").exists()
            if model == "partial-tool":
                assert not any(e["type"] == "tool_start" for e in events)
            if model == "loop-test":
                assert len([e for e in events if e["type"] == "tool_start"]) == 2
        for kind in ["openai-compatible", "openrouter", "openai", "anthropic", "gemini", "ollama"]:
            events = run(config(kind, folderPath=None))
            assert events[-1]["type"] == "result", (kind, events)
            assert not any(e["type"].startswith("tool_") for e in events), kind
            assert "tools" not in CodingProvider.requests[-1], kind
        events = run(config(model="invalid-monitor", maxTurns=3))
        starts = [e for e in events if e["type"] == "tool_start"]
        assert [e["name"] for e in starts] == ["route_workers", "worker_read"]
        assert all(e["details"] == "{}" and "fake" not in json.dumps(e) for e in starts)
        assert events[-1]["type"] == "result", events
        (folder / "worker.txt").write_text("secret")
        (folder / "notes").mkdir()
        (folder / "notes" / "AGENTS.md").write_text("secret guidance")
        for model in ["workers-test", "workers-budget", "workers-restricted", "workers-correct", "workers-unverified"]:
            worker_config = config(model=model, maxTurns=3 if model == "workers-budget" else 12)
            worker_config.update(
                workerAgents=True, instructions="parent secret",
                workerRouting={"defaultModel": {"connectionId": connection_id, "model": model}},
                workerModels={"Ready": {"default": {
                    "connection": worker_config["connection"], "model": model, "api_key": None,
                }}},
            )
            if model in ("workers-correct", "workers-unverified"):
                events = run(worker_config)
                assert events[-1]["type"] == "result", events
                assert "Evidence checked." in "".join(e["text"] for e in events if e["type"] == "delta")
                assert "Unsupported claim" not in json.dumps(events)
                outcomes = [e["workerOutcome"] for e in events if "workerOutcome" in e]
                assert outcomes == (["completed", "completed"] if model == "workers-correct"
                                    else ["insufficient_evidence", "blocked"]), events
                assert sum(e.get("corrected", False) for e in events) == 1
                assert sum(e.get("workerId") == "notes" for e in events) == (3 if model == "workers-correct" else 2)
                continue
            if model == "workers-restricted":
                worker_config["workerRouting"]["localOnlySources"] = ["folder"]
                events = run(worker_config)
                assert events[-1]["type"] == "result", events
                assert "Source restricted." in "".join(e["text"] for e in events if e["type"] == "delta")
                assert not any(e.get("name") == "worker_read" or "workerId" in e for e in events)
                continue
            wrong = {"defaultModel": {"connectionId": connection_id, "model": "unapproved"}}
            rejected = run(dict(worker_config, workerRouting=wrong))
            assert rejected[-1]["type"] == "error" and "workspace selection" in rejected[-1]["message"], rejected
            events = run(worker_config)
            assert events[-1]["type"] == "result", events
            answer = "".join(e["text"] for e in events if e["type"] == "delta").strip()
            assert answer == ("Budget reached." if model == "workers-budget" else "Coordinator answer."), events
            assert "secret" not in json.dumps(events) and "Private" not in json.dumps(events), events
            starts = [e for e in events if e["type"] == "tool_start"]
            ends = [e for e in events if e["type"] == "tool_end"]
            assert {e["toolCallId"] for e in starts} == {e["toolCallId"] for e in ends}
            assert [e["name"] for e in starts].count("worker_read") == (1 if model == "workers-test" else 0)
            assert (folder / "worker.txt").read_text() == "secret"
            if model == "workers-test":
                assert sum(e["success"] for e in ends) == 3  # read, report and synthesis
                records = [json.loads(e["details"]) for e in starts if e["name"] == "run_workers"]
                plans = [r["plan"] for r in records if "plan" in r]
                assert len(plans) == 1 and [t["id"] for t in plans[0]] == ["notes", "bad", "blocked", "brief"]
                assert all(set(t) == {"id", "source", "depends_on"} for t in plans[0])
                assert plans[0][-1]["depends_on"] == ["notes"]
                assert "Read notes" not in json.dumps(starts)
                assert [r["workerId"] for r in records if r.get("blocked")] == ["blocked"]
                reads = [json.loads(e["details"]) for e in starts if e["name"] == "worker_read"]
                assert reads == [{"workerId": "notes", "tool": "read_file"}]
                assert [e["folderInstructionPath"] for e in ends if e["name"] == "worker_read"] == ["notes/AGENTS.md"]
                usage = [e["model_call"] for e in events if e["type"] == "usage"]
                assert usage == list(range(1, 9)), events
                workers = [e["workerId"] for e in events if e["type"] == "usage" and "workerId" in e]
                assert sorted(workers) == ["bad", "brief", "notes", "notes"], events
        print("PASS: concurrent isolated workers, dependency validation, read scope, failures and shared budget")
        # A provider cannot execute unadvertised tools without an attached workspace.
        events = run(config(model="cancel-command", folderPath=None))
        assert events[-1]["type"] == "error" and "without an attached folder" in events[-1]["message"]
        assert not any(e["type"] == "tool_start" for e in events)
        assert not (folder / "running.pid").exists()
        events = run(config(folderPath=str(root / "missing")))
        assert events[-1]["type"] == "error"
        # A direct harness must stop the command and descendants on private-stdin EOF.
        for termination in ("eof", "sigterm"):
            p = Process(["fritz-harness", "chat"], env)
            p.send(config(model="cancel-command"))
            shell = wait_file(folder / "running.pid")
            descendant = wait_file(folder / "descendant.pid")
            if termination == "sigterm":
                p.child.terminate()
            else:
                p.child.stdin.close()
            p.finish()
            assert_gone(shell)
            assert_gone(descendant)
            (folder / "running.pid").unlink()
            (folder / "descendant.pid").unlink()
        # Service/CLI launches exercise the packaged sibling lookup and private credential handoff.
        data = root / "data"
        data.mkdir(exist_ok=True)
        saved = subprocess.run([str(BIN / "fritz"), "add-provider", "--name", "Test", "--provider", "openai-compatible", "--base-url", config()["connection"]["baseUrl"], "--model", "coding-test", "--default"], capture_output=True, text=True, env=env, check=True)
        connection_id = json.loads(saved.stdout)["defaultConnectionId"]
        (folder / "hello.txt").write_text("before\n")
        cli = subprocess.run([str(BIN / "fritz"), "chat", "Fix hello.txt", "--folder", str(folder), "--folder-access", "commands"], capture_output=True, text=True, env=env, timeout=15)
        assert cli.returncode == 0 and "verified" in cli.stdout, cli.stderr
        service = Process(["fritz", "--agent"], env)
        service.send({"id": "catalog", "method": "tools.list", "params": {}})
        catalog = service.receive()["result"]
        assert set(catalog) == {"decision", "browser", "integrations"}, catalog
        names = {tool["name"] for group in catalog.values() for tool in group}
        assert {"ask_user", "search_past_chats", "list_projects", "inspect_project", "search_project_chats"} <= names
        assert not any(name.startswith(("linear_", "github_", "inbox_", "project_")) for name in names)
        for method, params in [
            ("linear.inbox", {}), ("memory.recallPastChats", {}), ("github.list", {}),
            ("inbox.list", {}), ("projects.list", {}),
            ("chat", {"projectPath": str(folder)}), ("chat", {"projectAccess": "commands"}),
            ("chat", {"recallPastChats": True}),
        ]:
            service.send({"id": "retired", "method": method, "params": params})
            event = service.receive()
            assert event["type"] == "error" and event["id"] == "retired", event
            if method == "chat":
                assert "Unsupported chat parameter" in event["message"], event
        default = {"connectionId": connection_id, "model": "coding-test"}
        for enabled, policy, expected in [(False, None, False), (True, None, False),
                                          (True, {"fast": default}, False),
                                          (True, {"defaultModel": default}, True)]:
            service.send({"id": "preview-workers", "method": "chat.preview", "params": request(
                workerAgents=enabled, workerRouting=policy, folderPath=None, desktopTools=["create_reminder", "search_mail"],
            )})
            preview = service.receive()["result"]
            plans = [tool for tool in preview["tools"] if tool["name"] == "run_workers"]
            assert len(plans) == int(expected)
            if expected:
                task = json.loads(plans[0]["parameters"])["properties"]["tasks"]["items"]
                assert set(task["properties"]["source"]["enum"]) == {"none", "mail"}
        # Desktop API grants are independent. Never give the model a key, URL, voice ID or path field.
        service.send({"id": "preview-apis", "method": "chat.preview", "params": request(
            folderPath=None, desktopTools=["elevenlabs_speech", "elevenlabs_sound_effect",
                                           "api_detect_language", "api_translate", "api_speech"],
            desktopAPIs={"api_detect_language": ["detect_language"], "api_translate": ["deepl_free"],
                         "api_speech": ["deepgram"]},
        )})
        tools = {tool["name"]: json.loads(tool["parameters"]) for tool in service.receive()["result"]["tools"]}
        for name, field, limit in [("elevenlabs_speech", "text", 2500), ("elevenlabs_sound_effect", "text", 450)]:
            schema = tools[name]
            assert schema["required"] == [field] and set(schema["properties"]) == {field}
            assert schema["properties"][field]["maxLength"] == limit and not schema["additionalProperties"]
        for name, services, fields in [
            ("api_detect_language", ["detect_language"], {"service", "text"}),
            ("api_translate", ["deepl_free"], {"service", "target", "text"}),
            ("api_speech", ["deepgram"], {"service", "text"}),
        ]:
            schema = tools[name]
            assert set(schema["required"]) == set(schema["properties"]) == fields
            assert schema["properties"]["service"]["enum"] == services and not schema["additionalProperties"]
        for removed in ["api_lookup", "search_open_library"]:
            service.send({"id": "removed-tool", "method": "chat.preview", "params": request(
                folderPath=None, desktopTools=[removed],
            )})
            assert "Unknown desktop tool" in service.receive()["message"]
        service.send({"id": "missing-grant", "method": "chat.preview", "params": request(
            folderPath=None, desktopTools=["api_speech"],
        )})
        assert "No enabled API" in service.receive()["message"]
        # Drive and publishing grants must not expose Gmail or give workers a new source.
        service.send({"id": "preview-drive", "method": "chat.preview", "params": request(
            folderPath=None, workerAgents=True, workerRouting={"defaultModel": default},
            desktopTools=["search_google_drive", "read_google_document", "read_google_sheet", "cloudflare_deploy_site"],
        )})
        tools = {tool["name"]: json.loads(tool["parameters"]) for tool in service.receive()["result"]["tools"]}
        deploy = tools["cloudflare_deploy_site"]
        assert deploy["required"] == ["name"] and not deploy["additionalProperties"]
        assert set(deploy["properties"]) == {"name", "html", "directory"}
        assert "search_gmail" not in tools and "read_gmail" not in tools
        assert tools["read_google_sheet"]["required"] == ["id"] and "range" in tools["read_google_sheet"]["properties"]
        task = tools["run_workers"]["properties"]["tasks"]["items"]
        assert task["properties"]["source"]["enum"] == ["none"]
        service.send({"id": "workers", "method": "chat", "params": request(
            model="workers-stop", workerAgents=True, includeCalendar=True, folderPath=None,
            workerRouting={"defaultModel": {"connectionId": connection_id, "model": "workers-stop"}},
            desktopTools=["list_reminders", "create_reminder"],
        )})
        while True:
            event = service.receive()
            if event["type"] == "host_tool_call":
                assert event["name"] == "read_calendar_events"
                pending = event["toolCallId"]
                break
            assert event["type"] not in ("result", "error"), event
        service.send({"id": "stop-workers", "method": "cancel", "params": {"requestId": "workers"}})
        assert service.receive()["type"] == "cancelled"
        assert service.receive()["id"] == "stop-workers"
        service.send({"id": "late", "method": "chat.toolResult", "params": {
            "requestId": "workers", "toolCallId": pending, "result": {"events": []},
        }})
        assert service.receive()["type"] == "error"
        print("PASS: cancelling a worker read closes its host relay")
        # Exercise current request permissions through the agent and its child.
        # The provider deliberately requests the same tools even when omitted.
        reads = {"list_files", "read_file"}
        write_tools = ["edit_file"]
        if sys.platform == "darwin":
            write_tools.append("trash_file")
        writes = reads | {"create_file", *write_tools}
        attempts = ["read_file", *write_tools, "run_command"]
        sentinel = folder / "command-ran"
        for access, advertised, successful in [
            (None, reads, ["read_file"]),
            ("readWrite", writes, ["read_file", *write_tools]),
            ("disabled", set(), []),
            ("commands", writes | {"run_command"}, attempts),
        ]:
            (folder / "hello.txt").write_text("before\n")
            model = "folder-access"
            if sys.platform == "darwin":
                name = f"trash-{uuid.uuid4()}"
                source = folder / f"{name}.txt"
                trashed = Path.home() / ".Trash" / source.name
                source.write_text("A recoverable Fritz test file.\n")
                restore_trash.callback(trashed.unlink, missing_ok=True)
                model += f"-{name}"
            params = request(model=model)
            if access is not None:
                params["folderAccess"] = access
            first_request = len(CodingProvider.requests)
            service.send({"id": "permissions", "method": "chat", "params": params})
            completed = []
            while True:
                event = service.receive()
                assert event["id"] == "permissions", event
                if event["type"] == "tool_end":
                    completed.append((event["name"], event["success"]))
                    if event["name"] == "read_file" and event["success"]:
                        assert event["folderInstructionPath"] == "notes/AGENTS.md", event
                    else:
                        assert "folderInstructionPath" not in event, event
                    if not event["success"]:
                        assert "Folder access does not allow" in event["details"], event
                if event["type"] in ("result", "error", "cancelled"):
                    assert event["type"] == "result", (access, event)
                    break
            assert completed == [
                (name, name in successful) for name in attempts
            ], (access, completed)
            wire = CodingProvider.requests[first_request]
            assert {tool["function"]["name"] for tool in wire.get("tools", [])} == advertised, access
            assert ("Preserve unrelated files." in json.dumps(wire)) == (access != "disabled")
            assert (folder / "hello.txt").read_text() == ("after\n" if "edit_file" in successful else "before\n")
            assert sentinel.exists() == ("run_command" in successful)
            if sys.platform == "darwin":
                assert source.exists() == ("trash_file" not in successful)
                if "trash_file" in successful:
                    assert trashed.read_text() == "A recoverable Fritz test file.\n"
        print("PASS: folder access controls advertisement, dispatch, and folder guidance")
        if sys.platform == "darwin":
            outside = root / "outside.txt"
            outside.write_text("keep outside")
            (folder / "subfolder").mkdir()
            (folder / "subfolder" / "keep").write_text("keep folder")
            (folder / "outside-link.txt").symlink_to(outside)
            (folder / "inside-link.txt").symlink_to(folder / "hello.txt")
            (folder / ".git").mkdir()
            (folder / ".git" / "config").write_text("keep metadata")
            events = run(config(model="trash-paths"))
            assert events[-1]["type"] == "result", events
            failures = [e for e in events if e["type"] == "tool_end"]
            assert len(failures) == 6 and all(not e["success"] for e in failures), failures
            assert "relative folder path" in failures[0]["details"]
            assert all("regular file" in e["details"] for e in failures[1:5]), failures
            assert "relative folder path" in failures[5]["details"]
            assert outside.read_text() == "keep outside"
            assert (folder / "subfolder" / "keep").read_text() == "keep folder"
            assert (folder / "outside-link.txt").is_symlink()
            assert (folder / "inside-link.txt").is_symlink()
            assert (folder / "hello.txt").read_text() == "after\n"
            assert (folder / ".git" / "config").read_text() == "keep metadata"
            print("PASS: Trash rejects folder root, directories, symlinks, traversal and Git metadata")
        # Exercise the bidirectional service/harness wire with an app-side tab.
        # A mismatched reply cannot complete the pending invocation.
        tab = {"id": str(uuid.uuid4()), "title": "Live Tool Fixture", "url": url + "/browser-fixture"}
        service.send({"id": "browser", "method": "chat", "params": request(model="live-browser-native", browserTabs=[{**tab, "nativeObservation": True}])})
        host_actions = []
        receipt = "Waiting for input."
        value = ""
        fill_started = False
        while True:
            event = service.receive()
            if event["id"] == "mismatch":
                assert event["type"] == "error", event
                continue
            if event["id"] != "browser":
                assert event["type"] == "result", event
                continue
            if event["type"] == "tool_start" and event["name"] == "fill_field":
                assert "live input" not in json.dumps(event), event
                fill_started = True
            elif event["type"] == "host_tool_call":
                name, args = event["name"], json.loads(event["details"])
                assert args["tab"] == tab["id"], event
                host_actions.append(name)
                if len(host_actions) == 1:
                    service.send({"id": "mismatch", "method": "chat.toolResult", "params": {
                        "requestId": "browser", "toolCallId": "wrong-call", "result": {"error": "misrouted"},
                    }})
                if name == "read_page":
                    result = {"snapshot_id": str(uuid.uuid4()), "url": tab["url"], "title": "Delivery",
                              "nodes": [{"role": {"value": "paragraph", "source": "accessibility"}, "text": "Ships Tuesday"},
                                        {"role": {"value": "checkbox", "source": "accessibility"},
                                         "name": {"value": "Pickup", "source": "accessibility"},
                                         "states": {"checked": {"value": True, "source": "accessibility"}}}],
                              "truncated": False}
                elif name == "inspect_page":
                    capture = str(uuid.uuid4())
                    result = {"snapshot_id": capture, "url": tab["url"], "title": tab["title"],
                              "truncated": len(host_actions) == 1, "handoff": False, "nodes": [
                        {"role": {"value": "text", "source": "html"}, "text": receipt},
                        {"role": {"value": "group", "source": "html"},
                         "name": {"value": "Delivery", "source": "visible_text"}, "children": [
                            {"role": {"value": "textbox", "source": "html"},
                             "name": {"value": "Note", "source": "html"}, "ref": capture + ":0",
                             "states": {"editable": {"value": True, "source": "html"}}},
                            {"role": {"value": "button", "source": "html"},
                             "name": {"value": "Apply note", "source": "visible_text"}, "ref": capture + ":1"},
                        ]},
                    ]}
                    if result["truncated"]:
                        result["next_cursor"] = capture
                elif name == "fill_field":
                    assert fill_started and args["element"] == capture + ":0" and args["value"] == "live input"
                    value = args["value"]
                    result = {"performed": True, "status": "verified", "accepted": True}
                else:
                    assert name == "click_element" and args["element"] == capture + ":1"
                    receipt = "Applied " + value
                    result = {"performed": True, "status": "dispatched"}
                service.send({"id": str(uuid.uuid4()), "method": "chat.toolResult", "params": {
                    "requestId": "browser", "toolCallId": event["toolCallId"], "result": result,
                }})
            elif event["type"] in ("result", "error"):
                assert event["type"] == "result", event
                break
        assert host_actions == ["inspect_page", "fill_field", "inspect_page", "click_element", "inspect_page", "read_page"]
        print("PASS: scoped live browser calls and replies alongside folder tools")
        # A read-only browser turn has just one tool, even with a provider
        # that supports the interactive browser and folder tools in normal chat.
        condition = request(model="read-only-tab", folderPath=None, browserTabs=[
            {**tab, "nativeObservation": True, "observationOnly": True}])
        service.send({"id": "condition", "method": "chat", "params": condition})
        answer = ""
        while True:
            event = service.receive()
            if event["id"] != "condition":
                continue
            if event["type"] == "host_tool_call":
                assert event["name"] == "read_page" and json.loads(event["details"]) == {"tab": tab["id"]}
                service.send({"id": "page-result", "method": "chat.toolResult", "params": {
                    "requestId": "condition", "toolCallId": event["toolCallId"], "result": {
                        "snapshot_id": str(uuid.uuid4()), "url": tab["url"], "title": "Delivery",
                        "nodes": [{"role": {"value": "paragraph", "source": "accessibility"}, "text": "Pickup ready"}], "truncated": False}}})
            elif event["type"] == "delta":
                answer += event["text"]
            elif event["type"] in ("error", "result"):
                assert event["type"] == "result", event
                break
        assert json.loads(answer) == {"matched": True, "observation": "Pickup ready"}
        print("PASS: Read-only scope reads a tab through the shared Rust reader with only read_page available")
        event_url = f"fritz://calendar-event/{uuid.uuid4()}"
        for enabled in (False, True, False):
            params = request(model="calendar-test", folderPath=None, messages=[
                {"role": "user", "content": "Check Calendar" if enabled else "Say hello"}
            ])
            if enabled:
                params["includeCalendar"] = True
            service.send({"id": "calendar", "method": "chat", "params": params})
            invoked = False
            reply = ""
            while True:
                event = service.receive()
                if event["id"] != "calendar":
                    assert event["id"] == "calendar-reply" and event["type"] == "result", event
                    continue
                if event["type"] == "host_tool_call":
                    assert enabled and not invoked and event["name"] == "read_calendar_events", event
                    assert json.loads(event["details"]) == {"startDate": "2027-01-12", "endDate": "2027-01-13"}
                    invoked = True
                    service.send({"id": "calendar-reply", "method": "chat.toolResult", "params": {
                        "requestId": "calendar", "toolCallId": event["toolCallId"], "result": {"events": [
                            {"title": "Fritz Calendar Verification", "sourceURL": event_url}
                        ], "truncated": False},
                    }})
                elif event["type"] == "tool_end":
                    assert event_url not in json.dumps(event), event
                    assert "Fritz Calendar Verification" not in json.dumps(event), event
                elif event["type"] == "delta":
                    reply += event["text"]
                elif event["type"] in ("result", "error"):
                    assert event["type"] == "result", event
                    break
            assert invoked == enabled
            assert (f"[Event source]({event_url})" in reply) == enabled, reply
        orchestration_skill(service, request(model="workers-orchestration", folderPath=None))
        # A desktop turn can look up an earlier discussion and check Calendar before a proposal.
        # The host's decline is returned to the model and message text is absent from activity.
        service.send({"id": "integrations", "method": "chat", "params": request(
            model="integration-tools", folderPath=None, includeCalendar=True,
            desktopTools=["channel_send", "draft_message", "search_messages", "search_past_chats", "search_this_chat", "load_skill"], desktopChannels=["whatsapp", "telegram", "slack"],
            skills={"daily-plan": "Review the daily itinerary."}, messages=[
                {"role": "user", "content": "Check our previous plans and Messages for the venue, draft tomorrow's summary in Messages to +12025550123 and send it to WhatsApp."}
            ],
        )})
        calls = []
        while True:
            event = service.receive()
            if event["id"] != "integrations":
                assert event["id"] == "integration-reply" and event["type"] == "result", event
                continue
            if event["type"] == "host_tool_call":
                calls.append(event["name"])
                if event["name"] == "load_skill":
                    assert json.loads(event["details"]) == {"name": "daily-plan"}
                    result = {"name": "daily-plan", "instructions": "Check the previous discussion first."}
                elif event["name"] == "search_past_chats":
                    assert json.loads(event["details"]) == {"query": "Private plans"}
                    result = {"chats": [{"excerpt": "Synthetic Private Appointment"}]}
                elif event["name"] == "search_this_chat":
                    assert json.loads(event["details"]) == {"query": "Private booking"}
                    result = {"matches": [{"excerpt": "Private pier 7"}]}
                elif event["name"] == "read_calendar_events":
                    result = {"events": [{"title": "Synthetic Private Appointment", "sourceURL": event_url}]}
                elif event["name"] == "search_messages":
                    assert json.loads(event["details"]) == {"query": "Private venue"}
                    result = {"messages": [{"from": "private@example.com", "text": "Private garden"}]}
                elif event["name"] == "draft_message":
                    assert json.loads(event["details"]) == {"to": "+12025550123", "text": "Tomorrow: Synthetic Private Appointment at Private garden"}
                    result = {"composerRequested": True}
                else:
                    assert event["name"] == "channel_send", event
                    assert json.loads(event["details"]) == {"channel": "whatsapp", "text": "Tomorrow: Synthetic Private Appointment"}
                    result = {"error": "The message was not approved. Do not retry."}
                service.send({"id": "integration-reply", "method": "chat.toolResult", "params": {
                    "requestId": "integrations", "toolCallId": event["toolCallId"], "result": result,
                }})
            elif event["type"] in ("tool_start", "tool_end"):
                assert "Synthetic Private Appointment" not in json.dumps(event), event
                assert all(value not in json.dumps(event) for value in
                           ("+12025550123", "Private venue", "private@example.com", "Private garden")), event
                assert all(value not in json.dumps(event) for value in ("Private plans", "Private booking", "Private pier 7")), event
                assert "Check the previous discussion first." not in json.dumps(event), event
            elif event["type"] in ("result", "error"):
                assert event["type"] == "result", event
                break
        assert calls == ["load_skill", "search_past_chats", "search_this_chat", "read_calendar_events", "search_messages", "draft_message", "channel_send"], calls
        print("PASS: desktop integration admission, proposed send relay and redacted tool activity")
        global_chat(service, request(model="project-tools", folderPath=None, messages=[
            {"role": "user", "content": "Look up the ferry in our trip project."}
        ]))
        field, button = str(uuid.uuid4()), str(uuid.uuid4())
        desktop_exchanges(service, request(model="computer-use", folderPath=None, messages=[
            {"role": "user", "content": "Edit and save the title in the shared window."}
        ]), [
            ("inspect_window", {}, {"items": [{"label": "Private draft", "id": field, "action": "set"}]}),
            ("set_field", {"id": field, "text": "Private edit"}, {"valueVerified": True}),
            ("inspect_window", {}, {"items": [{"label": "Private save", "id": button, "action": "press"}]}),
            ("press_control", {"id": button}, {"error": "Private action declined."}),
        ], ("Private", field, button))
        print("PASS: Computer Use control references, edit verification, decline and activity redaction")
        service.finish()
        print("PASS: Calendar read is per-message, with a source link and redacted tool activity")
        for termination in ("cancel", "eof", "sigterm"):
            service = Process(["fritz", "--agent"], env)
            service.send({"id": "run", "method": "chat", "params": request(model="cancel-command", folderAccess="commands")})
            shell = wait_file(folder / "running.pid")
            descendant = wait_file(folder / "descendant.pid")
            if termination == "cancel":
                service.send({"id": "stop", "method": "cancel", "params": {"requestId": "run"}})
                while True:
                    event = service.receive()
                    if event["id"] == "stop":
                        assert event["type"] == "result"
                        break
                service.send({"id": "health", "method": "health"})
                assert service.receive()["id"] == "health"
            if termination == "sigterm":
                service.child.terminate()
                assert service.child.wait(timeout=5) == -signal.SIGTERM
                service.child.stdin.close()
            else:
                service.finish()
            assert_gone(shell)
            assert_gone(descendant)
            (folder / "running.pid").unlink()
            (folder / "descendant.pid").unlink()
        print("PASS: recovery, path rejection, incomplete tools, turn limit, conversations without a workspace, EOF, SIGTERM, service Stop, descendant cleanup, and CLI")
    server.shutdown()


if __name__ == "__main__":
    main()
