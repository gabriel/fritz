"""Exercise the real Fritz executable with no personal credentials or remote requests."""
import json
import sqlite3
import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import uuid
from http.server import ThreadingHTTPServer
import urllib.request
import urllib.error
from mock_provider import Provider
from pinned_catalog import catalog_snapshot, pinned_catalog

ROOT = Path(__file__).resolve().parents[1]
EXECUTABLE = Path(os.environ.get("FRITZ_TEST_BIN_DIR", ROOT / "target/debug")) / "fritz"
sys.path.insert(0, str(ROOT / "evals"))
import context_cases
from run_tools import load_cases


class AuthenticatedProvider(Provider):
    """Require the imported fixture key on a separate discovery endpoint."""

    def send_metadata(self, value):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(value).encode())

    def redirect(self):
        self.send_response(307)
        self.send_header("Location", self.server.redirect_destination)
        self.end_headers()

    def do_GET(self):
        if self.path == "/redirect/v1/models":
            self.redirect()
            return
        fixtures = {
            "/metadata/anthropic/models": {"data": [{"id": "fixture", "max_input_tokens": 200000, "max_tokens": 64000}]},
            "/metadata/gemini/models": {"models": [{"name": "models/fixture", "supportedGenerationMethods": ["generateContent"], "inputTokenLimit": 1048576, "outputTokenLimit": 65536}]},
            "/metadata/openrouter/models": {"data": [{"id": "fixture", "context_length": 131072, "top_provider": {"context_length": 32768, "max_completion_tokens": 8192}}]},
            "/metadata/compatible/models": {"data": [{"id": "fixture", "max_model_len": 16384}, {"id": "unreported", "context_length": 0}]},
            "/metadata/ollama/api/tags": {"models": [{"name": "fixture"}, {"name": "unreported"}]},
            "/metadata/ollama/api/ps": {"models": [{"name": "fixture", "context_length": 12288}]},
        }
        if self.path in fixtures:
            self.send_metadata(fixtures[self.path])
            return
        if self.path == "/authenticated/v1/models":
            if self.headers.get("Authorization") != "Bearer synthetic-import-key":
                self.send_error(401)
                return
            self.path = "/v1/models"
        super().do_GET()


    def do_POST(self):
        if self.path == "/redirect/v1/chat/completions":
            self.redirect()
            return
        if self.path == "/metadata/ollama/api/show":
            request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if request["model"] == "fixture":
                self.send_metadata({"model_info": {"general.architecture": "fixture", "fixture.context_length": 32768},
                                    "parameters": "temperature 0.1\nnum_ctx 8192"})
            else:
                self.send_error(404)
            return
        super().do_POST()

    def handle_chat(self, payload):
        history = payload["messages"]
        is_summary = "<conversation>" in history[-1]["content"]
        if payload["model"] == "summary-error-test" and is_summary:
            self.send_error(400)
            return True
        if payload["model"] == "summary-size-test" and is_summary:
            # This provider ignores its output limit. The final correction is essential.
            text = "Pier N3. " + "schedule " * 250 + "Correction: use pier W8."
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            event = dict(choices=[dict(delta=dict(content=text), finish_reason="stop")])
            self.wfile.write(f"data: {json.dumps(event)}\n\ndata: [DONE]\n\n".encode())
            return True
        if payload["model"] in ("compact-test", "summary-error-test") and not is_summary:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            self.wfile.write(b'data: {"choices":[{"delta":{"content":"Current reply."},"finish_reason":"stop"}],"usage":{"prompt_tokens":750,"completion_tokens":30}}\n\ndata: [DONE]\n\n')
            return True
        if payload["model"] not in ("compact-test", "overflow-test") or not is_summary:
            if payload["model"] == "partial-overflow-test":
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                self.wfile.write(b'data: {"choices":[{"delta":{"content":"Already streamed."}}]}\n\ndata: {"error":{"code":"context_length_exceeded"}}\n\n')
                return True
            if payload["model"] == "overflow-test" and any(
                message["content"] == "Original context rejected by the fixture" for message in history
            ):
                body = json.dumps({"error": {"code": "context_length_exceeded"}}).encode()
                self.send_response(400)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(body)
                return True
            return False
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        self.wfile.write(b'data: {"choices":[{"delta":{"content":"Saved context from the mock model."},"finish_reason":"stop"}],"usage":{"prompt_tokens":100,"completion_tokens":9}}\n\ndata: [DONE]\n\n')
        return True


def personal_memory(send, receive, connection_id):
    def request(method, params=None, success=True):
        request_id = send(method, params)
        while True:
            event = receive()
            assert event["id"] == request_id, event
            if event["type"] in ("result", "error"):
                assert (event["type"] == "result") == success, event
                return event.get("result")

    def chat(include_memory, expected):
        params = dict(connectionId=connection_id, model="fritz-test", instructions="Reply briefly.",
                      includePersonalMemory=include_memory,
                      messages=[dict(role="user", content="When should I schedule an appointment?")])
        preview = request("chat.preview", params)
        assert preview["memories"] == expected and not preview["tools"]
        request("chat", params)
        system, user = Provider.requests[-1]["messages"]
        assert preview["system"] == system["content"]
        assert system["role"] == "system" and system["content"].startswith(params["instructions"])
        assert user == params["messages"][0]
        if expected:
            assert json.loads(system["content"].splitlines()[-1]) == expected
        else:
            assert system["content"] == params["instructions"]

    assert request("memory.list")["entries"] == []
    entry = dict(id=str(uuid.uuid4()), text="I prefer morning appointments.")
    assert request("memory.save", entry)["entries"] == [entry]
    request("memory.save", dict(id=str(uuid.uuid4()), text="I prefer   MORNING appointments"), success=False)
    chat(False, [])
    chat(True, [entry["text"]])
    with tempfile.TemporaryDirectory() as folder:
        guidance = Path(folder, "AGENTS.md")
        guidance.write_text("Keep filenames intact.")
        for name in ("AGENTS.override.md", "CLAUDE.md", "GEMINI.md"):
            Path(folder, name).write_text("Unrelated instructions.")
        nested = Path(folder, "reports")
        nested.mkdir()
        (nested / "AGENTS.md").write_text("Only for reports.")
        history = [dict(role="user", content="Last week"), dict(role="assistant", content="Monday")]
        params = dict(connectionId=connection_id, model="fritz-test", instructions="Be brief.",
                      openUIInstructions="Use forms.", includePersonalMemory=True, desktopTools=["ask_user"],
                      folderPath=folder, folderAccess="readOnly",
                      browserTabs=[dict(id="a", title="A", url="https://example.org", nativeObservation=True)],
                      messages=history + [dict(role="user", content="Which day?")])
        before = len(Provider.requests)
        preview = request("chat.preview", params)
        changed = request("chat.preview", dict(params, messages=history + [dict(role="user", content="x" * 5000)]))
        assert changed["estimatedTokens"] == preview["estimatedTokens"]
        assert preview["estimatedTokens"] > preview["toolTokens"] > 0
        assert preview["historyTokens"] > 0
        assert len(Provider.requests) == before
        request("chat", params)
        actual = Provider.requests[-1]
        assert preview["system"] == actual["messages"][0]["content"]
        assert all(text in preview["system"] for text in ("Be brief.", "Use forms.", entry["text"], "Keep filenames intact."))
        assert "Unrelated instructions." not in preview["system"] and "Only for reports." not in preview["system"]
        expected = {item["function"]["name"]: item["function"] for item in actual["tools"]}
        assert {"ask_user", "read_file", "read_page"} <= expected.keys() and "edit_file" not in expected
        assert {tool["name"]: dict(tool, parameters=json.loads(tool["parameters"])) for tool in preview["tools"]} == expected

        custom = dict(params, promptSections={
            "folder": "In {folder} for {maxTurns} turns. {access}", "folderHeader": "Local rules",
            "browser": "Inspect that tab.", "desktop": "Clarify dates.", "chatHeader": "Preferences",
            "memory": "Background facts", "calendar": "Disabled calendar",
        }, toolDescriptions={"ask_user": "Ask which day.", "edit_file": "Not enabled."},
            folderInstructions="Check dates.")
        edited = request("chat.preview", custom)
        request("chat", custom)
        sent = Provider.requests[-1]
        assert sent["messages"][0]["content"] == edited["system"]
        assert edited["system"].splitlines() == [
            f"In {Path(folder).resolve()} for 24 turns. You can list and read files.", "",
            "Local rules", "Check dates.", "", "Inspect that tab.", "", "Clarify dates.", "",
            "Preferences", "Be brief.", "", "Use forms.", "", "Background facts", json.dumps([entry["text"]]),
        ]
        assert edited["defaultFolderInstructions"] == "Keep filenames intact."
        assert edited["defaultPromptSections"]["browser"] in preview["system"]
        assert edited["defaultToolDescriptions"]["ask_user"] == expected["ask_user"]["description"]
        expected["ask_user"]["description"] = "Ask which day."
        assert {item["function"]["name"]: item["function"] for item in sent["tools"]} == expected
        assert request("chat.preview", params)["system"] == preview["system"]
        request("chat.preview", dict(params, promptSections={"browser": "é" * 8193}), success=False)

        guidance.write_text("  \n")
        blank = request("chat.preview", params)
        assert blank["defaultFolderInstructions"] is None
        guidance.unlink()
        assert request("chat.preview", params)["system"] == blank["system"]
        assert request("chat.preview", dict(params, folderPath=str(nested)))["defaultFolderInstructions"] == "Only for reports."
        guidance.symlink_to("missing-target")
        request("chat.preview", params, success=False)
        assert request("chat.preview", dict(params, folderAccess="disabled"))["defaultFolderInstructions"] is None

    updated = dict(entry, text="I prefer afternoon appointments.")
    assert request("memory.save", updated)["entries"] == [updated]
    added = dict(id=str(uuid.uuid4()), text="Use metric units.")
    saved = request("memory.save", added)["entries"]
    assert {item["id"]: item["text"] for item in saved} == {
        updated["id"]: updated["text"], added["id"]: added["text"],
    }
    request("memory.save", dict(added, text="é" * 513), success=False)
    assert request("memory.delete", dict(id=added["id"]))["entries"] == [updated]
    chat(True, [updated["text"]])
    assert request("memory.delete", dict(id=entry["id"]))["entries"] == []
    chat(True, [])
    print("PASS: FritzClaw memory creation, editing, deletion, and per-turn chat context")


def context_probes(send, receive, connection_id):
    """Run the actual chat probes against a deliberately wrong answer. Inspect the wire independently."""
    def run(method, params):
        request_id = send(method, params)
        events = []
        while True:
            event = receive()
            assert event["id"] == request_id, event
            events.append(event)
            if event["type"] in ("result", "error"):
                return dict(status=event["type"], events=events)

    params = dict(connectionId=connection_id, model="compact-test", context=context_cases.CONTEXT)
    for case in load_cases(ROOT / "evals/context_cases.json")["cases"]:
        if case["target"] != "chat":
            continue
        index = len(Provider.requests)
        with tempfile.TemporaryDirectory() as project:
            turns = context_cases.evaluate(run, params, case, Path(project))
        *setup, response = turns
        assert all(turn["passed"] for turn in setup) and response["method"] == "chat", turns
        misses = [c for c in response["checks"] if not c["passed"]]
        assert [c["check"] for c in misses] == ["answer"] and not response["passed"], (case["id"], misses)
        calls = Provider.requests[index:]
        assert len(calls) == response["model_calls"] and response["usage_complete"]
        system, *messages = calls[-1]["messages"]
        assert system["role"] == "system" and all("tools" not in call for call in calls)
        if "memory" in case:
            assert case["memory"] not in json.dumps(calls[:-1])
            if case.get("share", True) and not case.get("delete"):
                assert json.loads(system["content"].splitlines()[-1]) == [case.get("edit", case["memory"])]
            if "edit" in case or case.get("delete") or not case.get("share", True):
                assert case["memory"] not in json.dumps(calls)
            assert case["memory"] not in json.dumps(messages)
        if "history" in case:
            checkpoint, *messages = messages
            if case["strategy"] == "model":
                prompt = calls[0]["messages"][-1]["content"]
                assert prompt.index("NR-72") < prompt.index("Thursday") and case["message"] not in prompt
                assert "Saved context from the mock model." in checkpoint["content"]
            else:
                assert len(calls) == 1
                assert all(fact in checkpoint["content"] for fact in ("BW-37", "Delft", "Wednesday"))
        assert messages == context_cases.messages(case)[len(case.get("history", [])):]
        for entry in run("memory.list", {})["events"][-1]["result"]["entries"]:
            assert run("memory.delete", dict(id=entry["id"]))["status"] == "result"
    print("PASS: Context probe checkpoints, profile isolation and rejection of wrong answers")


def hancho_chat(send, receive):
    """Exercise Hancho's authenticated metadata and chat routes through a saved Fritz connection."""
    key = "hch_synthetic"
    model = "imported-973bef"

    class Hancho(Provider):
        requests = []

        def authorized(self):
            if self.headers.get("Authorization") == f"Bearer {key}":
                return True
            self.send_error(401)
            return False

        def metadata(self, data):
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(data).encode())

        def do_GET(self):
            if not self.authorized():
                return
            if self.path != "/api/ps":
                self.send_error(404)
                return
            self.metadata({"models": [{"model": model, "context_length": 6144}]})

        def do_POST(self):
            if not self.authorized():
                return
            if self.path == "/api/show":
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if body != {"model": model}:
                    self.send_error(404)
                    return
                self.metadata({"capabilities": ["completion", "tools"]})
                return
            super().do_POST()

    def request(method, params, success=True):
        request_id = send(method, params)
        text = ""
        while True:
            event = receive()
            assert event["id"] == request_id and key not in json.dumps(event)
            if event["type"] == "delta":
                text += event["text"]
            if event["type"] in ("result", "error"):
                assert (event["type"] == "result") == success, event
                return text if method == "chat" else event.get("result", event.get("message"))

    with ThreadingHTTPServer(("127.0.0.1", 0), Hancho) as server:
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        connection = dict(id=str(uuid.uuid4()), name="Hancho", provider="openai-compatible",
                          baseUrl=f"http://127.0.0.1:{server.server_port}/v1", modelId=model)
        try:
            draft = dict(connection=connection, hancho=True)
            assert "HTTP 401" in request("models.list", dict(draft, apiKey="invalid"), False)
            wrong = dict(connection, baseUrl="https://example.org/v1")
            assert "Hancho" in request("models.list", dict(draft, connection=wrong, apiKey=key), False)
            request("providers.save", dict(connection=connection, apiKey=key))
            result = request("models.list", dict(connectionId=connection["id"], hancho=True))
            running, = result["models"]
            assert running["id"] == model and running["supportsTools"]
            assert running["context"]["effectiveWindowTokens"] == 6144
            text = request("chat", dict(connectionId=connection["id"], model=running["id"],
                                       messages=[dict(role="user", content="Hello")], desktopTools=["ask_user"]))
            assert "Hello from Fritz" in text
            payload, = Hancho.requests
            assert payload["model"] == model and payload["stream"] and payload["tools"]
        finally:
            server.shutdown()
            thread.join()
            request("providers.remove", {"id": connection["id"]})


def context_discovery(send, receive, endpoint):
    fixtures = {
        "anthropic": {"inputTokens": 200000, "outputTokens": 64000},
        "gemini": {"inputTokens": 1048576, "outputTokens": 65536},
        "openrouter": {"windowTokens": 131072, "effectiveWindowTokens": 32768, "outputTokens": 8192},
        "compatible": {"windowTokens": 16384},
        "ollama": {"windowTokens": 32768, "effectiveWindowTokens": 12288},
    }
    for family, limits in fixtures.items():
        connection = dict(id=str(uuid.uuid4()), name="Metadata fixture", modelId="fixture",
                          provider="openai-compatible" if family == "compatible" else family,
                          baseUrl=endpoint.replace("/v1", "/metadata/" + family))
        request = send("models.list", {"connection": connection, "apiKey": "synthetic-metadata-key"})
        event = receive()
        assert event["id"] == request and event["type"] == "result", event
        models = {model["id"]: model["context"] for model in event["result"]["models"]}
        assert models["fixture"] == {"source": "provider", **limits}, models
        if family in ("ollama", "compatible"):
            assert models["unreported"] == {"source": "unknown"}, models


def context_management(send, receive, connection_id):
    def chat(model, messages, context, success=True, **options):
        params = dict(connectionId=connection_id, model=model, messages=messages,
                      context=context, **options)
        request_id = send("chat", params)
        events = []
        while True:
            event = receive()
            assert event["id"] == request_id, event
            events.append(event)
            if event["type"] in ("result", "error"):
                assert (event["type"] == "result") == success, events
                return events

    def user(content):
        return {"role": "user", "content": content}

    def assistant(content):
        return {"role": "assistant", "content": content}

    current = user("Current question " * 50)
    messages = [user("Old itinerary " * 330), assistant("Old suggestions " * 95),
                user("Recent itinerary " * 200), assistant("Recent suggestions " * 80), current]
    options = dict(contextTokens=4096, reserveTokens=1024, keepRecentTokens=2048)
    chat("compact-test", [current], {"reportedContext": {
        "source": "provider", "inputTokens": 8192, "outputTokens": 768,
    }})
    assert Provider.requests[-1]["max_tokens"] == 768

    index = len(Provider.requests)
    events = chat("compact-test", messages, options, compactionInstructions="Retain flight numbers.")
    calls = Provider.requests[index:]
    assert len(calls) == 2, calls
    assert "tools" not in calls[0] and "<conversation>" in calls[0]["messages"][-1]["content"]
    assert "Retain flight numbers." in calls[0]["messages"][-1]["content"]
    assert "Retain flight numbers." not in calls[1]["messages"][0]["content"]
    receipt, = (event for event in events if event["type"] == "context_compacted")
    assert receipt["prefixMessages"] == 2 and receipt["strategy"] == "model", receipt
    assert calls[1]["messages"][1]["content"] == receipt["summary"]
    assert calls[1]["messages"][2:] == messages[receipt["prefixMessages"]:]
    assert "Saved context from the mock model." in receipt["summary"]
    assert all("Saved context" not in event["text"] for event in events if event["type"] == "delta")

    snapshots = [event for event in events if event["type"] == "context_usage"]
    estimate, measured = snapshots
    assert estimate["estimated"] and 0 < estimate["usedContextTokens"] < 4096, estimate
    assert estimate["contextTokens"] == 4096, estimate
    assert measured["usedContextTokens"] == 780 and measured["contextTokens"] == 4096, measured
    assert measured["estimated"] is False, measured

    index = len(Provider.requests)
    resumed = [user(receipt["summary"]), current]
    events = chat("compact-test", resumed, {**options, "hasPreviousSummary": True})
    assert len(Provider.requests[index:]) == 1
    assert all(event["type"] != "context_compacted" for event in events)

    index = len(Provider.requests)
    events = chat("summary-error-test", messages, options)
    receipt, = (e for e in events if e["type"] == "context_compacted")
    assert receipt["strategy"] == "excerpts" and "Old itinerary" in receipt["summary"]
    attempt, answer = Provider.requests[index:]
    assert "<conversation>" in attempt["messages"][-1]["content"]
    assert answer["messages"][1:] == [user(receipt["summary"]), *messages[2:]]

    # A maximal excerpt would push this turn over the explicit input budget.
    large = user("q" * 9700)
    events = chat("compact-test", [user("🧭" * 9000), assistant("Meet at W8."), large], options)
    estimate, *_ = (e for e in events if e["type"] == "context_usage")
    assert estimate["estimated"] and estimate["usedContextTokens"] <= 3072, estimate
    assert "Meet at W8." in Provider.requests[-1]["messages"][1]["content"]
    assert Provider.requests[-1]["messages"][-1] == large

    # Never persist a partial summary ending before a correction.
    index = len(Provider.requests)
    events = chat("summary-size-test", [user("Pier N3. " + "schedule " * 250),
                                        assistant("Correction: use pier W8."), large], options)
    attempt, answer = Provider.requests[index:]
    receipt, = (e for e in events if e["type"] == "context_compacted")
    assert 0 < attempt["max_tokens"] < 1024
    assert "pier W8" in receipt["summary"] and answer["messages"][1]["content"] == receipt["summary"]
    assert receipt["strategy"] == "excerpts" and answer["messages"][-1] == large

    # Saved receipts can dwarf the actual dialogue. The summary model needs
    # the status, and raw payloads must stay out of the extra request.
    index = len(Provider.requests)
    tools = [dict(id="call_old", name="read_file", arguments='{"path":"OLD_PATH"}',
                  result=json.dumps("OLD_BODY" * 2500), failed=True)]
    transcript = [user("Check ticket Z472."), dict(assistant("The reservation is unverified."), tools=tools),
                  *messages[2:]]
    chat("compact-test", transcript, options)
    prompt, answer = Provider.requests[index:]
    summary_request = prompt["messages"][-1]["content"]
    assert all(term in summary_request for term in ("Z472", "unverified", "read_file", "failed"))
    assert "OLD_" not in summary_request and "tools" not in prompt
    assert answer["messages"][2:] == messages[2:]

    # Both the original decision and later corrections must survive when the
    # prefix is too big for a summary request, including on the next reduction.
    tight = dict(options, keepRecentTokens=256)
    question = user("What is our current booking? " + "context " * 140)
    history = [
        user("Ferry F42 to Malmö. " + "timetable " * 1800 + "Bring Zoë's bicycle."),
        dict(assistant("The initial booking is Tuesday at 10:00."), tools=[
            dict(id="call_ticket", name="read_file", arguments='{"path":"RAW_TOOL_ARG"}',
                 result='"RAW_TOOL_OUTPUT"', failed=False)]),
        user("Correction: Friday at 14:35. Keep the bicycle."),
        assistant("The seat is still unconfirmed."),
    ]
    for facts in (["F42", "Malmö", "Zoë", "Friday at 14:35", "unconfirmed"],
                  ["F42", "Friday at 14:35", "seat 12B", "pier 7"]):
        index = len(Provider.requests)
        events = chat("compact-test", history + [question], tight)
        receipt, = (e for e in events if e["type"] == "context_compacted")
        assert receipt["prefixMessages"] == len(history) and receipt["strategy"] == "excerpts"
        summary = receipt["summary"]
        assert all(fact in summary for fact in facts), (facts, summary)
        assert summary.count("<summary>") == 1 and len(summary) < 1700
        assert "RAW_TOOL" not in summary and question["content"] not in summary
        answer, = Provider.requests[index:]
        assert answer["messages"][1:] == [user(summary), question]
        tight["hasPreviousSummary"] = True
        history = [user(summary), user("Update to seat 12B. " + "manifest " * 1600),
                   assistant("The departure is from pier 7.")]

    index = len(Provider.requests)
    events = chat("compact-test", messages, {**options, "automaticCompaction": False}, success=False)
    assert "configured Harness context budget" in events[-1]["message"]
    assert len(Provider.requests) == index

    index = len(Provider.requests)
    messages = [user("Original context rejected by the fixture"), assistant("Old reply"), user("New question")]
    events = chat("overflow-test", messages, {})
    assert len(Provider.requests[index:]) == 3, Provider.requests[index:]
    assert any(event["type"] == "context_compacted" for event in events)
    assert Provider.requests[-1]["messages"][-1] == messages[-1]

    index = len(Provider.requests)
    events = chat("partial-overflow-test", messages, {}, success=False)
    assert len(Provider.requests[index:]) == 1
    assert any(event.get("text") == "Already streamed." for event in events)
    assert all(event["type"] != "context_compacted" for event in events)


def provider_redirect_boundary(send, receive, cli, endpoint, origin):
    requests = []

    class RedirectDestination(Provider):
        def record(self):
            requests.append(self.command)
            self.send_error(500)

        do_GET = record
        do_POST = record

    with ThreadingHTTPServer(("127.0.0.1", 0), RedirectDestination) as destination:
        threading.Thread(target=destination.serve_forever, daemon=True).start()
        origin.redirect_destination = f"http://127.0.0.1:{destination.server_address[1]}/unexpected"
        try:
            name = "Redirect fixture"
            base_url = endpoint.replace("/v1", "/redirect/v1")
            registry = json.loads(cli(
                "add-provider", "--name", name, "--provider", "openai-compatible",
                "--base-url", base_url, "--model", "fixture",
            ).stdout)
            connection_id = next(c["id"] for c in registry["connections"] if c["name"] == name)
            for method, params in [
                ("models.list", {}),
                ("chat", {"model": "fixture", "messages": [{"role": "user", "content": "Synthetic chat"}]}),
            ]:
                request = send(method, {"connectionId": connection_id, **params})
                while True:
                    event = receive()
                    assert event["id"] == request, event
                    if event["type"] in ("result", "error"):
                        assert event["type"] == "error" and "HTTP 307" in event["message"], event
                        break
            assert not requests, requests
            cli("remove-provider", name)
        finally:
            destination.shutdown()
    print("PASS: discovery and chat stop at the selected provider's redirect")


def managed_local_api():
    """Test listener ownership and explicit model startup without requiring weights."""
    with tempfile.TemporaryDirectory(prefix="fritz-api-test-") as directory:
        models = Path(directory) / "Models"
        env = dict(os.environ, HOME=directory, FRITZ_DATA_DIR=str(Path(directory) / "Data"))
        env.pop("FRITZ_MODELS_DIR", None)
        for command in ["local-models", "decision-models"]:
            inventory = subprocess.run([str(EXECUTABLE), command, "list"], env=env,
                                       check=True, capture_output=True, text=True)
            assert all(item["directory"] == str(models) for item in json.loads(inventory.stdout)["models"])
        assert not models.exists(), "Listing models must not create ~/Models"
        process = subprocess.Popen([str(EXECUTABLE), "local-models", "serve", "--port", "0", "--managed"],
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   text=True, env=env)
        events = queue.Queue()
        threading.Thread(target=lambda: [events.put(json.loads(line)) for line in process.stdout], daemon=True).start()

        def receive():
            return events.get(timeout=15)

        def control(action, model):
            process.stdin.write(json.dumps({"action": action, "modelId": model}) + "\n")
            process.stdin.flush()

        def request(path, payload=None):
            data = None if payload is None else json.dumps(payload).encode()
            req = urllib.request.Request(address + path, data=data, headers={"Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(req, timeout=15) as response:
                    return response.status, json.load(response)
            except urllib.error.HTTPError as error:
                return error.code, json.load(error)

        try:
            started = receive()
            assert started["type"] == "service"
            address = started["address"]
            assert address.startswith("http://127.0.0.1:")
            assert request("/api/tags") == (200, {"models": []})
            assert not models.exists(), "Starting a listener must not install a model"
            model = "qwen3-0.6b-q4_k_m"
            generation = {"model": model, "prompt": "Fixture", "stream": False}
            assert request("/api/generate", generation)[0] == 404
            models.mkdir()
            (models / "qwen3-0.6b-q4_k_m.gguf").write_bytes(b"invalid GGUF lifecycle fixture")
            assert [item["model"] for item in request("/api/tags")[1]["models"]] == [model]

            status, body = request("/api/generate", generation)
            assert status == 503 and "Start this model in Fritz" in body["error"]
            control("start", model)
            assert receive()["status"] == "starting", "API inference must not request a model load"
            failed = receive()
            assert failed["status"] == "failed" and "Could not load the installed GGUF" in failed["error"]
            control("stop", model)
            assert receive() == {"type": "model", "modelId": model, "status": "stopped"}
            assert request("/api/tags")[0] == 200, "Stopping weights must leave the listener running"
            assert request("/api/generate", generation)[0] == 503

            process.stdin.close()
            assert process.wait(timeout=5) == 0, process.stderr.read()
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=5)
        # Quit's SIGTERM path also releases the listener without needing a command.
        process = subprocess.Popen([str(EXECUTABLE), "local-models", "serve", "--port", "0", "--managed"],
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   text=True, env=env)
        try:
            assert json.loads(process.stdout.readline())["type"] == "service"
            process.terminate()
            assert process.wait(timeout=5) == 0, process.stderr.read()
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=5)
        print("PASS: empty local API, stopped-model HTTP 503, explicit loader failure, stop, EOF and SIGTERM shutdown")


def provider_migration(endpoint):
    """Copy only referenced synthetic keys, commit once, and survive process restart."""
    with tempfile.TemporaryDirectory(prefix="fritz-migration-") as directory:
        root = Path(directory)
        source_service = f"dev.fritz.provider-credentials.test-{uuid.uuid4()}"
        target_service = f"dev.fritz.provider-credentials.test-{uuid.uuid4()}"
        source_env = dict(os.environ, FRITZ_DATA_DIR=str(root / "source"), FRITZ_KEYCHAIN_SERVICE=source_service)
        target_env = dict(os.environ, FRITZ_DATA_DIR=str(root / "target"), FRITZ_KEYCHAIN_SERVICE=target_service)

        def cli(env, *args, input=None):
            result = subprocess.run([str(EXECUTABLE), *args], input=input, env=env,
                                    capture_output=True, text=True, timeout=15)
            assert result.returncode == 0, result.stderr
            return json.loads(result.stdout) if result.stdout.strip() else None

        source = cli(source_env, "add-provider", "--name", "Migrated", "--provider", "openai-compatible",
                     "--base-url", endpoint.replace("/v1", "/authenticated/v1"), "--model", "fritz-test",
                     "--api-key-stdin", input="synthetic-import-key")["connections"][0]
        duplicate = dict(source, id=str(uuid.uuid4()), name="Same endpoint", modelId="slow-test")
        other = dict(source, id=str(uuid.uuid4()), name="Other", baseUrl=endpoint)
        request = dict(migrationId="fixture-v1", defaultConnectionId=duplicate["id"], providers=[
            dict(connection=source, credentialSource=dict(service=source_service, account=source["id"])),
            dict(connection=duplicate), dict(connection=other)])

        def migrate(payload, method="providers.migrate"):
            result = subprocess.run([str(EXECUTABLE), "--agent"], env=target_env, text=True,
                                    input=json.dumps(dict(id="migration", method=method, params=payload)) + "\n",
                                    capture_output=True, timeout=15)
            assert result.returncode == 0, result.stderr
            events = [json.loads(line) for line in result.stdout.splitlines()]
            assert len(events) == 1 and "synthetic-import-key" not in result.stdout
            return events[0]

        try:
            status = dict(migrationId=request["migrationId"])
            initial = migrate(status, "providers.migrationStatus")
            assert initial["type"] == "result", initial
            assert initial["result"]["migration"] is None
            invalid = dict(request, providers=request["providers"] + [dict(connection=dict(other, id=str(uuid.uuid4()), baseUrl="invalid"))])
            assert migrate(invalid)["type"] == "error"
            assert cli(target_env, "providers")["connections"] == []
            with sqlite3.connect(root / "target/providers.sqlite") as database:
                assert database.execute("SELECT COUNT(*) FROM provider_migrations").fetchone()[0] == 0
            event = migrate(request)
            assert event["type"] == "result", event
            mapping = event["result"]["connectionIds"]
            assert migrate(status, "providers.migrationStatus")["result"]["migration"] == event["result"]
            assert mapping[source["id"]] == source["id"] == mapping[duplicate["id"]]
            assert len(cli(target_env, "providers")["connections"]) == 2
            assert cli(target_env, "providers")["defaultConnectionId"] == source["id"]
            assert cli(target_env, "providers")["connections"][0]["modelId"] == duplicate["modelId"]
            # A new process authenticates using the destination namespace, and the
            # source still authenticates independently after copying.
            debug_env = dict(target_env, FRITZ_WORKSPACE_DIR=str(root / "debug"))
            assert len(cli(debug_env, "models", "--connection", source["id"])) == 4
            assert len(cli(source_env, "models", "--connection", source["id"])) == 4

            # Upgrade an old checkout into a fresh shared configuration. A
            # subsequent removal must survive reopening the same checkout.
            shared = dict(target_env, FRITZ_DATA_DIR=str(root / "shared"),
                          FRITZ_WORKSPACE_DIR=source_env["FRITZ_DATA_DIR"],
                          FRITZ_SESSION_KEYCHAIN_SERVICE=source_service,
                          FRITZ_KEYCHAIN_SERVICE=f"dev.fritz.provider-credentials.test-{uuid.uuid4()}")
            def list_after_upgrade():
                result = subprocess.run([str(EXECUTABLE), "--agent"], env=shared, text=True, check=True,
                                        input=json.dumps(dict(id="upgrade", method="providers.list", params={})) + "\n",
                                        capture_output=True, timeout=15)
                assert "synthetic-import-key" not in result.stdout
                return json.loads(result.stdout)["result"]["connections"]

            try:
                assert list_after_upgrade() == [source]
                assert len(cli(dict(shared, FRITZ_WORKSPACE_DIR=str(root / "beta")), "models",
                               "--connection", source["id"])) == 4
                cli(shared, "remove-provider", source["id"])
                assert not list_after_upgrade()
            finally:
                for item in cli(shared, "providers")["connections"]:
                    cli(shared, "remove-provider", item["id"])
            cli(target_env, "default-provider", other["id"])
            assert migrate(request)["result"] == event["result"]
            assert cli(target_env, "providers")["defaultConnectionId"] == other["id"]
            with sqlite3.connect(root / "target/providers.sqlite") as database:
                assert database.execute("SELECT COUNT(*) FROM provider_migrations").fetchone()[0] == 1
                for table in ["providers", "provider_migrations"]:
                    assert all("synthetic-import-key" not in row[0] for row in database.execute(f"SELECT payload FROM {table}"))
        finally:
            for env in [source_env, target_env]:
                for item in cli(env, "providers")["connections"]:
                    cli(env, "remove-provider", item["id"])
    print("PASS: atomic provider migration, Rust credential copying, deduplication, default, restart and one-time completion")


def main():
    managed_local_api()
    server = ThreadingHTTPServer(("127.0.0.1", 0), AuthenticatedProvider)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    endpoint = f"http://127.0.0.1:{server.server_address[1]}/v1"
    provider_migration(endpoint)
    with tempfile.TemporaryDirectory(prefix="fritz-test-") as directory:
        keychain_service = f"dev.fritz.provider-credentials.test-{uuid.uuid4()}"
        env = dict(os.environ, FRITZ_DATA_DIR=directory, FRITZ_WORKSPACE_DIR=str(Path(directory) / "workspace"),
                   FRITZ_MODELS_DIR=str(Path(directory) / "Models"), FRITZ_KEYCHAIN_SERVICE=keychain_service)

        def cli(*args, success=True):
            result = subprocess.run([str(EXECUTABLE), *args], text=True, capture_output=True, env=env, timeout=15)
            assert (result.returncode == 0) == success, result.stderr
            return result

        registry = json.loads(cli("providers").stdout)
        assert registry["connections"] == []
        # The built-in catalog is offline; listing and chat never install weights.
        local_models = json.loads(cli("local-models", "list").stdout)["models"]
        assert len(local_models) > 1 and not any(model["installed"] for model in local_models)
        assert not (Path(directory) / "Models").exists()
        assert "Unknown Fritz local model" in cli("local-models", "install", "../../outside", success=False).stderr
        # This exact blob lacks the text decoder's required normalization parameter.
        incompatible = "ollama-medgemma-latest-d1d201b9e957"
        assert incompatible not in {item["id"] for item in local_models}
        assert "incompatible" in cli("local-models", "list", incompatible, success=False).stderr
        assert "incompatible" in cli("local-models", "install", incompatible, success=False).stderr
        assert not (Path(directory) / "Models").exists()
        # The custom-folder fixture below creates a single placeholder GGUF.
        # Split downloads require all shards at their pinned sizes.
        catalog = catalog_snapshot(pinned_catalog().read_bytes())
        available_ids = {model["id"] for model in local_models}
        llm_pin = next(pin for pin in catalog["local_chat"]["models"]
                       if pin["id"] in available_ids and not pin.get("shards"))
        native_id = llm_pin["id"]
        cli("add-provider", "--name", "Fritz", "--provider", "fritz", "--model", native_id)
        assert "already exists" in cli("add-provider", "--name", "Same local model", "--provider", "fritz", "--model", native_id, success=False).stderr
        other_native_id = next(model["id"] for model in local_models if model["id"] != native_id)
        cli("add-provider", "--name", "Other local model", "--provider", "fritz", "--model", other_native_id)
        cli("remove-provider", "Other local model")
        assert json.loads(cli("models", "--connection", "Fritz").stdout) == []
        assert "not installed" in cli("chat", "Hi", "--connection", "Fritz", success=False).stderr
        assert "not installed" in cli("chat", "Hi", "--connection", "Fritz", "--folder", directory, success=False).stderr
        assert not (Path(directory) / "Models").exists()
        assert "does not use an endpoint" in cli("add-provider", "--name", "Invalid", "--provider", "fritz", "--base-url", endpoint, success=False).stderr
        cli("remove-provider", "Fritz")
        registry = json.loads(cli("add-provider", "--name", "Test", "--provider", "openai-compatible", "--base-url", endpoint, "--model", "fritz-test", "--default").stdout)
        assert "already exists" in cli("add-provider", "--name", "Same endpoint", "--provider", "openai-compatible", "--base-url", endpoint + "/", "--model", "other", success=False).stderr
        cli("add-provider", "--name", "Other endpoint", "--provider", "openai-compatible", "--base-url", endpoint + "/other")
        cli("remove-provider", "Other endpoint")
        connection = registry["connections"][0]
        assert registry["defaultConnectionId"] == connection["id"]
        assert len(json.loads(cli("models").stdout)) == 4
        assert len(json.loads(cli("models", "--connection", connection["id"].upper()).stdout)) == 4
        assert "Hello from Fritz" in cli("chat", "Hello").stdout
        assert "HTTP 401" in cli("chat", "Hello", "--model", "error-test", success=False).stderr
        assert "before the response finished" in cli("chat", "Hello", "--model", "disconnect-test", success=False).stderr
        assert "reasoning" not in Provider.requests[0]
        assert Provider.requests[0]["messages"][0] == {
            "role": "system", "content": "You are Fritz, a helpful assistant.",
        }
        cli("add-provider", "--name", "Test", "--provider", "ollama", success=False)
        with sqlite3.connect(Path(directory) / "providers.sqlite") as database:
            assert all("apiKey" not in row[0] for row in database.execute("SELECT payload FROM providers"))
        assert not (Path(directory) / "providers.json").exists()

        agent = subprocess.Popen([str(EXECUTABLE), "--agent"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
        events = queue.Queue()
        threading.Thread(target=lambda: [events.put(json.loads(line)) for line in agent.stdout], daemon=True).start()

        def send(method, params=None):
            request_id = str(uuid.uuid4())
            agent.stdin.write(json.dumps({"id": request_id, "method": method, "params": params or {}}) + "\n")
            agent.stdin.flush()
            return request_id

        def receive():
            return events.get(timeout=10)

        health = send("health")
        event = receive()
        assert event["id"] == health and event["result"]["name"] == "fritz"
        # Only signed releases staged in this profile can become active. The
        # same unsigned data remains harmless on restart in a separate CLI.
        workspace = Path(env["FRITZ_WORKSPACE_DIR"])
        workspace.mkdir(exist_ok=True)
        pending = workspace / "model-catalog-v2.signed.pending"
        current = workspace / "model-catalog-v2.signed"
        pending.write_bytes(pinned_catalog().read_bytes())
        invalid = send("catalog.activate", {"version": 999999})
        event = receive()
        assert event["id"] == invalid and event["type"] == "error", event
        assert "signature" in event["message"] and not current.exists()
        pending.rename(current)
        assert json.loads(cli("local-models", "list", native_id).stdout)["models"][0]["id"] == native_id
        current.unlink()
        if sys.platform == "darwin":
            # The bundled agent must reject endpoint injection before any network I/O.
            invalid = send("integrations.request", {
                "key": "fixture-secret",
                "request": {"operation": "translate", "service": "deepl_free", "text": "Hello",
                            "target": "DE", "url": "https://invalid.example/fixture-secret"},
            })
            error = receive()
            assert error["id"] == invalid and error["type"] == "error", error
            assert "Invalid speech or language request" in error["message"] and "fixture-secret" not in str(error)
            # A reviewed site may exceed the ordinary agent line limit. Neither
            # malformed uploads nor other large messages may reach a provider.
            payload = "A" * 3_000_000 + "!"
            large = send("health", {"padding": payload})
            error = receive()
            assert error["id"] == large and error["message"] == "Request too large.", error
            invalid = send("cloudflare.deploy", {
                "account": "0" * 32, "token": "fixture-secret", "name": "site",
                "subdomain": "example", "worker": "invalid",
                "files": {"/index.html": {"type": "text/html", "data": payload}},
            })
            error = receive()
            assert error["id"] == invalid and "Invalid site asset" in error["message"], error
            assert "fixture-secret" not in str(error)
            status_id = send("whatsapp.request", {"method": "GET", "path": "whatsapp"})
            status = receive()
            assert status["id"] == status_id and status["type"] == "result", status
            whatsapp = status["result"]["connection"]
            assert whatsapp["phase"] == "disconnected" and not whatsapp["remote_enabled"], status
            reply_id = send("channel.chat", {
                "text": "WhatsApp fixture", "model": "error-test", "folderPath": directory,
                "includePersonalMemory": True, "includeCalendar": True,
                "desktopTools": ["channel_send"],
                "messages": [{"role": "user", "content": "Private history"}],
            })
            reply = receive()
            assert reply["id"] == reply_id and reply["type"] == "result", reply
            assert "Hello from Fritz" in reply["result"]["text"], reply
            request = Provider.requests[-1]
            assert request["model"] == "fritz-test" and not request.get("tools"), request
            assert request["messages"] == [
                {"role": "system", "content": "You are Fritz, a helpful assistant."},
                {"role": "user", "content": "WhatsApp fixture"},
            ], request
        hancho_chat(send, receive)
        context_discovery(send, receive, endpoint)
        context_management(send, receive, connection["id"])
        personal_memory(send, receive, connection["id"])
        context_probes(send, receive, connection["id"])
        assert Path(env["FRITZ_WORKSPACE_DIR"], "personal-memory").is_dir()
        assert not Path(directory, "personal-memory").exists()
        # Imported configurations may omit keys, but malformed batches write nothing.
        imported = dict(id=str(uuid.uuid4()), name="TypeSafe", provider="jev", modelId="jev-latest")
        invalid = dict(imported, id=str(uuid.uuid4()), baseUrl="https://example.com")
        send("providers.import", {"providers": [{"connection": imported}, {"connection": invalid}]})
        assert receive()["type"] == "error"
        send("providers.list")
        assert len(receive()["result"]["connections"]) == 1
        send("providers.import", {"providers": [{"connection": imported}]})
        registry = receive()["result"]
        assert len(registry["connections"]) == 2
        assert registry["defaultConnectionId"] == connection["id"]
        send("models.list", {"connectionId": imported["id"]})
        assert "Add an API key" in receive()["message"]
        send("providers.default", {"id": imported["id"]})
        assert receive()["type"] == "error"
        send("providers.remove", {"id": imported["id"]})
        assert len(receive()["result"]["connections"]) == 1
        # Import keys stay in Keychain, survive keyless overwrites, and cannot be
        # carried to a changed endpoint by passing a whitespace-only replacement.
        keyed = dict(connection, id=str(uuid.uuid4()), name="Import credential fixture",
                     baseUrl=endpoint.replace("/v1", "/authenticated/v1"))
        # Prove the fixture rejects a missing credential before testing preservation.
        send("models.list", {"connection": keyed})
        assert "HTTP 401" in receive()["message"]
        try:
            send("providers.import", {"providers": [{"connection": keyed, "apiKey": "synthetic-import-key"}]})
            event = receive()
            assert "synthetic-import-key" not in json.dumps(event)
            assert event["type"] == "result", event
            send("providers.import", {"providers": [{"connection": dict(keyed, modelId="other")}]})
            assert receive()["type"] == "result"
            # A fresh CLI process must retrieve the persisted key and authenticate.
            assert len(json.loads(cli("models", "--connection", keyed["id"]).stdout)) == 4
            send("providers.import", {"providers": [{"connection": dict(keyed, baseUrl="http://localhost:1/v1"), "apiKey": "  "}]})
            assert "Enter a key again" in receive()["message"]
            with sqlite3.connect(Path(directory) / "providers.sqlite") as database:
                assert all("synthetic-import-key" not in row[0] for row in database.execute("SELECT payload FROM providers"))
        finally:
            # Also clean up when a credential assertion fails.
            saved = json.loads(cli("providers").stdout)["connections"]
            if any(item["id"] == keyed["id"] for item in saved):
                cli("remove-provider", keyed["id"])
        assert len(json.loads(cli("providers").stdout)["connections"]) == 1
        local_list = send("localModels.list", {"modelId": native_id})
        event = receive()
        assert event["id"] == local_list and event["result"]["models"][0]["installed"] is False
        send("localModels.install", {"modelId": "unknown"})
        assert receive()["type"] == "error"
        # Model-specific folders travel through the real pipe and survive a fresh
        # process. Existing file-presence installations avoid network/weight downloads.
        decision_pin = catalog["local_decision"]["models"][0]
        for prefix, command, kind, pin, filenames in [
            ("localModels", "local-models", "fritz", llm_pin, [llm_pin["file"]]),
            ("decisionModels", "decision-models", "ollaya", decision_pin, [item["file"] for item in decision_pin["files"]]),
        ]:
            custom = Path(directory) / f"Selected {prefix}"
            custom.mkdir()
            for filename in filenames:
                (custom / filename).write_bytes(b"synthetic file-presence fixture")
            for invalid in ["relative/folder", str(custom / filenames[0])]:
                send(f"{prefix}.install", {"modelId": pin["id"], "directory": invalid})
                assert receive()["type"] == "error"
            send(f"{prefix}.list", {"modelId": pin["id"], "directory": str(custom)})
            assert receive()["result"]["models"][0]["installed"] is True
            send(f"{prefix}.list", {"modelId": pin["id"]})
            before = receive()["result"]["models"][0]
            assert before["installed"] is False and before["directory"] == env["FRITZ_MODELS_DIR"]
            send(f"{prefix}.install", {"modelId": "unknown", "directory": str(custom)})
            assert receive()["type"] == "error"
            send(f"{prefix}.install", {"modelId": pin["id"], "directory": str(custom)})
            event = receive()
            while event["type"] == "progress":
                event = receive()
            assert event["type"] == "result" and event["result"]["installed"] is True, event
            # Fresh CLI processes use the saved path in both inventory and provider discovery.
            installed = json.loads(cli(command, "list", pin["id"]).stdout)["models"][0]
            assert installed["directory"] == str(custom.resolve()) and installed["installed"] is True
            assert Path(installed["path"]).parent == custom.resolve()
            draft = dict(connection, id=str(uuid.uuid4()), name="Custom folder", provider=kind,
                         baseUrl="", modelId=pin["id"])
            send("models.list", {"connection": draft})
            assert pin["id"] in [model["id"] for model in receive()["result"]["models"]]
            send(f"{prefix}.install", {"modelId": pin["id"], "directory": str(custom / filenames[0] / "Blocked")})
            event = receive()
            while event["type"] == "progress":
                event = receive()
            assert event["type"] == "error", event
            assert json.loads(cli(command, "list", pin["id"]).stdout)["models"][0]["directory"] == str(custom.resolve())
            # Missing custom storage must not silently load a copy from the default folder.
            default = Path(env["FRITZ_MODELS_DIR"])
            default.mkdir(exist_ok=True)
            for filename in filenames:
                (default / filename).write_bytes(b"default copy must not be selected")
            (custom / filenames[0]).unlink()
            assert json.loads(cli(command, "list", pin["id"]).stdout)["models"][0]["installed"] is False
        unchanged = next(model for model in json.loads(cli("local-models", "list").stdout)["models"] if model["id"] == other_native_id)
        assert unchanged["directory"] == env["FRITZ_MODELS_DIR"] and unchanged["installed"] is False
        chat = send("chat", {"connectionId": connection["id"].upper(), "model": "slow-test", "messages": [{"role": "user", "content": "Hello"}]})
        event = receive()
        assert event["id"] == chat and event["type"] == "model_wait", event
        event = receive()
        assert event["id"] == chat and event["type"] == "delta", event
        cancel = send("cancel", {"requestId": chat})
        terminal = [receive(), receive()]
        assert any(e["id"] == chat and e["type"] == "cancelled" for e in terminal)
        assert any(e["id"] == cancel and e["type"] == "result" for e in terminal)
        # A reopened thread can carry an earlier photo and tool exchange through
        # the private pipe. Both must arrive as native history without running the tool again.
        calls_before = len(Provider.requests)
        replay = send("chat", {
            "connectionId": connection["id"], "model": "fritz-test",
            "folderPath": directory, "instructions": "Use the name Pine for this project.", "messages": [
                {"role": "user", "content": "Review the previous file receipt", "images": [
                    {"mediaType": "image/jpeg", "base64": "/9j/2Q=="},
                ]},
                {"role": "assistant", "content": "The file was inspected.", "tools": [{
                    "id": "call_history_fixture", "name": "read_file",
                    "arguments": '{"path":"history-fixture.txt"}',
                    "result": '{"text":"Saved receipt"}', "failed": False,
                }]},
                {"role": "user", "content": "Continue"},
            ],
        })
        while True:
            event = receive()
            assert event["id"] == replay, event
            assert event["type"] not in ("tool_start", "tool_end", "error", "cancelled"), event
            if event["type"] == "result":
                break
        assert len(Provider.requests) == calls_before + 1
        history = Provider.requests[-1]["messages"]
        assert history[0]["role"] == "system"
        assert "Use the name Pine for this project." in history[0]["content"]
        assert directory in history[0]["content"]
        assert history[1] == {"role": "user", "content": [
            {"type": "text", "text": "Review the previous file receipt"},
            {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64,/9j/2Q=="}},
        ]}, history[1]
        call = next(item["tool_calls"][0] for item in history if "tool_calls" in item)
        result = next(item for item in history if item["role"] == "tool")
        assert call["id"] == result["tool_call_id"] == "call_history_fixture"
        assert json.loads(call["function"]["arguments"]) == {"path": "history-fixture.txt"}
        assert json.loads(result["content"]) == {"text": "Saved receipt"}
        # A changed endpoint cannot reuse a saved connection's credentials.
        modified = dict(connection, baseUrl="http://localhost:1/v1")
        send("models.list", {"connection": modified})
        assert "Enter a key again" in receive()["message"]
        provider_redirect_boundary(send, receive, cli, endpoint, server)
        # The agent stays responsive after cancellation and request errors.
        send("unknown")
        assert receive()["type"] == "error"
        send("health")
        assert receive()["type"] == "result"
        agent.stdin.close()
        assert agent.wait(timeout=5) == 0
        cli("remove-provider", "Test")
        assert json.loads(cli("providers").stdout)["connections"] == []
        print("PASS: CLI, catalog, streaming, provider errors, interrupted stream, cancellation, credential routing, persistence, and agent shutdown")
    server.shutdown()


if __name__ == "__main__":
    main()
