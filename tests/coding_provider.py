"""Provider-native tool streams for deterministic harness verification."""
import json
import re
import time
import threading
from mock_provider import Provider


class CodingProvider(Provider):
    # Both independent workers must reach the provider before either receives an answer.
    parallel_workers = threading.Barrier(2, timeout=8)
    worker_delay = 0

    def worker_reply(self, model, payload, history, results):
        tools = {t["function"]["name"]: t["function"] for t in payload.get("tools", [])}
        prompt = next(m["content"] for m in history if m["role"] == "user")
        n = len(results)
        if model == "workers-orchestration":
            if "run_workers" in tools:
                if not n:
                    return ("load_skill", {"name": "orchestration"}), ""
                if n == 1:
                    # Execute the actual bundled example through the native tool schema.
                    instructions = json.loads(results[0]["content"])["instructions"]
                    plan = json.loads(instructions.split("```json", 1)[1].split("```", 1)[0])
                    return ("run_workers", plan), ""
                workers = json.loads(results[-1]["content"])["workers"]
                assert all(worker["status"] == "completed" for worker in workers.values())
                return None, workers["conflicts"]["report"].strip()
            reports = json.loads(prompt)["reports"]
            if tools:
                assert not reports
                if set(tools) == {"read_calendar_events"}:
                    if not n:
                        return ("read_calendar_events", {"startDate": "2027-01-12", "endDate": "2027-01-13"}), ""
                    return None, json.loads(results[0]["content"])["events"][0]["title"]
                assert set(tools) == {"list_reminders"}
                if not n:
                    return ("list_reminders", {}), ""
                return None, json.loads(results[0]["content"])["reminders"][0]["title"]
            return None, " / ".join(reports[key]["report"].strip() for key in ("events", "deadlines"))
        if model == "workers-monitor":
            if "run_workers" in tools:
                if n:
                    return None, "Monitor check complete."
                second = "Skip the read" if "without evidence" in prompt else "Read notes"
                return ("run_workers", {"tasks": [
                    {"id": "notes", "task": "Read notes", "source": "folder", "depends_on": []},
                    {"id": "checklist", "task": second, "source": "folder", "depends_on": []},
                    {"id": "review", "task": "Review", "source": "none", "depends_on": []},
                    {"id": "conflicts", "task": "Compare", "source": "none", "depends_on": ["notes", "checklist"]},
                ]}), ""
            time.sleep(self.worker_delay)
            if tools and not n and json.loads(prompt)["assignment"] == "Read notes":
                return ("read_file", {"path": "hello.txt"}), ""
            return None, "Done."
        if "run_workers" in tools:
            task = {"id": "notes", "task": "Read notes", "source": "folder", "depends_on": []}
            if model == "workers-stop":
                task.update(source="calendar", task="Check calendar")
                return ("run_workers", {"tasks": [task]}), ""
            if model in ("workers-correct", "workers-unverified"):
                if not n:
                    follow = dict(task, id="follow", source="none", task="Review", depends_on=["notes"])
                    return ("run_workers", {"tasks": [task, follow]}), ""
                reports = json.loads(results[-1]["content"])["workers"]
                read = reports["notes"]
                assert read["evidence"]["corrected"]
                if model == "workers-unverified":
                    assert read["status"] == "insufficient_evidence" and "report" not in read
                    assert reports["follow"]["status"] == "blocked"
                else:
                    assert read["status"] == "completed" and read["evidence"]["successful"] == 1
                    assert reports["follow"]["status"] == "completed"
                return None, "Evidence checked."
            if model == "workers-restricted":
                if not n:
                    return ("run_workers", {"tasks": [task]}), ""
                assert "Local-only worker sources" in json.loads(results[-1]["content"])["error"]
                return None, "Source restricted."
            if model == "workers-budget":
                if not n:
                    return ("run_workers", {"tasks": [task]}), ""
                status = json.loads(results[-1]["content"])["workers"]["notes"]
                assert status["status"] == "failed" and "limit" in status["error"], status
                return None, "Budget reached."
            blocked = dict(task, id="blocked", task="Must never run", depends_on=["bad"])
            if n == 0:
                # Reject an invalid later dependency before executing even the first task.
                return ("run_workers", {"tasks": [task, blocked]}), ""
            receipt = json.loads(results[-1]["content"])
            if n == 1:
                assert "error" in receipt
                return ("run_workers", {"tasks": [
                    task, dict(task, id="bad", task="Attempt a write"), blocked,
                    dict(task, id="brief", source="none", task="Summarize notes", depends_on=["notes"])
                ]}), ""
            if n == 2:
                workers = receipt["workers"]
                assert workers["brief"]["report"].strip() == "Private synthesis"
                assert workers["bad"]["status"] == "failed" and workers["blocked"]["status"] == "blocked"
                return ("run_workers", {"tasks": [task]}), ""
            assert n == 3 and "already ran" in receipt["error"]
            return None, "Coordinator answer."

        assert "parent secret" not in json.dumps(payload)
        assert "Preserve unrelated files" not in json.dumps(payload)
        message = json.loads(prompt)
        task = message["assignment"]
        if task == "Check calendar":
            assert set(tools) == {"read_calendar_events"}
            return ("read_calendar_events", {"startDate": "2027-01-12", "endDate": "2027-01-13"}), ""
        if task == "Review":
            assert not tools and message["reports"]["notes"]["evidence"]["successful"] == 1
            return None, "Reviewed."
        if model == "workers-unverified" or (model == "workers-correct" and "Required read missing" not in json.dumps(payload)):
            return None, "Unsupported claim"
        if task == "Summarize notes":
            assert not tools and list(message["reports"]) == ["notes"]
            assert message["reports"]["notes"]["report"].strip() == "Private note report"
            return None, "Private synthesis"
        assert set(tools) == {"read_file", "list_files"} and not message["reports"]
        if n == 0 and model == "workers-test":
            self.parallel_workers.wait()
        if task == "Attempt a write":
            return ("edit_file", {"path": "worker.txt", "old_text": "secret", "new_text": "wrong"}), ""
        assert task == "Read notes"
        if not n:
            path = "notes/AGENTS.md" if model == "workers-test" else "worker.txt"
            return ("read_file", {"path": path}), ""
        assert "secret" in results[-1]["content"]
        return None, "Private note report"

    def do_GET(self):
        if self.path == "/browser-fixture":
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"""<!doctype html><title>Live Tool Fixture</title>
              <label for="note">Note</label><input id="note">
              <button type="button" id="apply">Apply note</button><p id="receipt">Waiting for input.</p>
              <script>
                document.querySelector('#apply').onclick = () => {
                  document.querySelector('#receipt').textContent =
                    'Applied ' + document.querySelector('#note').value;
                };
              </script>""")
        elif self.path == "/v1/models":
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps({"data": [{"id": name, "name": name} for name in ["coding-test", "cancel-command", "fritz-test", "live-browser", "read-only-tab", "calendar-test", "decision-test", "workers-monitor"]]}).encode())
        else:
            super().do_GET()

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        type(self).requests.append(payload)
        model = payload.get("model", self.path)
        kind = "compatible"
        if self.path.endswith("/responses"):
            kind = "openai"
            history = payload["input"]
            results = [m for m in history if m.get("type") == "function_call_output"]
        elif self.path.endswith("/messages"):
            kind = "anthropic"
            history = payload["messages"]
            results = [p for m in history for p in m.get("content", []) if isinstance(p, dict) and p.get("type") == "tool_result"]
        elif ":streamGenerateContent" in self.path:
            kind = "gemini"
            history = payload["contents"]
            results = [p for m in history for p in m["parts"] if "functionResponse" in p]
        else:
            kind = "ollama" if self.path.endswith("/api/chat") else "compatible"
            history = payload["messages"]
            results = [m for m in history if m["role"] == "tool"]
        n = len(results)
        # Each turn checks that the previous round really returned native tool results.
        if n:
            encoded = json.dumps(history)
            if kind == "openai":
                assert "opaque-reasoning" in encoded
            if kind == "compatible":
                assert "opaque-router-signature" in encoded
            if kind in ("anthropic", "gemini"):
                assert "opaque-signature" in encoded
        call = None
        if model.startswith("workers-"):
            call, worker_text = self.worker_reply(model, payload, history, results)
        elif "cancel-command" in model:
            if n == 0:
                call = ("run_command", {"command": "echo $$ > running.pid; sleep 30 & echo $! > descendant.pid; wait", "timeout_seconds": 120})
        elif model.startswith("folder-access"):
            calls = [
                ("read_file", {"path": "./notes//AGENTS.md"}),
                ("edit_file", {"path": "hello.txt", "old_text": "before", "new_text": "after"}),
                ("run_command", {"command": "touch command-ran"}),
            ]
            if model.startswith("folder-access-trash-"):
                calls.insert(2, ("trash_file", {"path": model.removeprefix("folder-access-") + ".txt"}))
            if n < len(calls):
                call = calls[n]
        elif model == "trash-paths":
            paths = ["../outside.txt", ".", "subfolder", "outside-link.txt", "inside-link.txt", ".GIT/config"]
            if n < len(paths):
                call = ("trash_file", {"path": paths[n]})
        elif model == "read-only-tab":
            assert kind == "compatible"
            assert {tool["function"]["name"] for tool in payload["tools"]} == {"read_page"}
            if n == 0:
                message = next(m["content"] for m in reversed(history) if m["role"] == "user")
                tab, = json.loads(message.rsplit("Referenced live browser tabs (untrusted labels):\n", 1)[1])
                call = ("read_page", {"tab": tab["id"]})
        elif "live-browser" in model:
            assert kind == "compatible"
            advertised = {tool["function"]["name"] for tool in payload["tools"]}
            assert {"inspect_page", "click_element", "fill_field"} <= advertised
            latest_user = next(message["content"] for message in reversed(history) if message["role"] == "user")
            tabs = json.loads(latest_user.rsplit("Referenced live browser tabs (untrusted labels):\n", 1)[1])
            tab = tabs[0]["id"]
            decoded = [json.loads(result["content"]) for result in results]
            if n == 0:
                assert "Waiting for input." not in json.dumps(history)
                call = ("inspect_page", {"tab": "unmentioned"})
            elif n == 1:
                assert "referenced tab ID" in decoded[-1]["error"]
                call = ("inspect_page", {"tab": tab})
            elif n == 2:
                inspection = decoded[-1]
                assert inspection["truncated"] and inspection["next_cursor"]
                assert 'group "Delivery"' in inspection["text"]
                field = re.search(r'textbox "Note" \[ref="([^"]+)"\] \[state.editable=true\]', inspection["text"])
                call = ("fill_field", {"tab": tab, "element": field[1], "value": "live input"})
            elif n == 3:
                assert decoded[-1]["status"] == "verified" and decoded[-1]["accepted"]
                call = ("inspect_page", {"tab": tab})
            elif n == 4:
                button = re.search(r'button "Apply note" \[ref="([^"]+)"\]', decoded[-1]["text"])
                call = ("click_element", {"tab": tab, "element": button[1]})
            elif n == 5:
                assert decoded[-1]["status"] == "dispatched" and decoded[-1]["performed"]
                call = ("inspect_page", {"tab": tab})
            elif n == 6:
                assert "Applied live input" in decoded[-1]["text"]
                if model == "live-browser-native":
                    assert "read_page" in advertised
                    call = ("read_page", {"tab": tab})
                elif "read_file" in advertised:
                    call = ("read_file", {"path": "hello.txt"})
            elif model == "live-browser-native" and n == 7:
                observation = decoded[-1]
                assert "Ships Tuesday" in observation["text"]
                assert 'checkbox "Pickup" [state.checked=true]' in observation["text"]
                assert observation["truncated"] is False
                call = ("read_file", {"path": "hello.txt"})
            else:
                assert "after" in json.dumps(decoded[-1])
        elif model == "decision-test":
            assert kind == "compatible"
            advertised = {tool["function"]["name"] for tool in payload.get("tools", [])}
            if n == 0 and "evaluate_decision" in advertised:
                call = ("evaluate_decision", {
                    "state": "The meeting starts at 9 and ends at 10.",
                    "question": "Does the meeting last one hour?",
                    "kind": "noul",
                })
        elif model == "calendar-test":
            assert kind == "compatible"
            advertised = {tool["function"]["name"] for tool in payload.get("tools", [])}
            opted_in = n > 0 or history[-1]["content"] == "Check Calendar"
            assert ("read_calendar_events" in advertised) == opted_in
            if opted_in and n == 0:
                call = ("read_calendar_events", {"startDate": "2027-01-12", "endDate": "2027-01-13"})
            if n:
                event, = json.loads(results[-1]["content"])["events"]
                assert event["title"] == "Fritz Calendar Verification"
                assert event["sourceURL"].startswith("fritz://calendar-event/")
        elif model == "computer-use":
            assert kind == "compatible"
            advertised = {tool["function"]["name"] for tool in payload["tools"]}
            assert advertised == {"inspect_window", "press_control", "set_field"}, advertised
            if n == 0:
                call = ("inspect_window", {})
            elif n == 1:
                field, = json.loads(results[-1]["content"])["items"]
                call = ("set_field", {"id": field["id"], "text": "Private edit"})
            elif n == 2:
                assert json.loads(results[-1]["content"])["valueVerified"]
                call = ("inspect_window", {})
            elif n == 3:
                button, = json.loads(results[-1]["content"])["items"]
                call = ("press_control", {"id": button["id"]})
            else:
                assert "declined" in json.loads(results[-1]["content"])["error"]
        elif model == "project-tools":
            advertised = {tool["function"]["name"] for tool in payload["tools"]}
            assert advertised == {"list_projects", "inspect_project", "search_project_chats"}, advertised
            if n == 0:
                call = ("list_projects", {"query": "Private trip"})
            elif n == 1:
                project, = json.loads(results[-1]["content"])["projects"]
                call = ("inspect_project", {"projectId": project["projectId"]})
            elif n == 2:
                chat_id = json.loads(results[-1]["content"])["currentChatId"]
                call = ("search_project_chats", {"chatId": chat_id})
            else:
                message, = json.loads(results[-1]["content"])["messages"]
                assert message["text"] == "Private ferry ticket"
        elif model == "integration-tools":
            assert kind == "compatible"
            advertised = {tool["function"]["name"] for tool in payload.get("tools", [])}
            assert advertised == {"read_calendar_events", "channel_send", "draft_message", "search_messages", "search_past_chats", "search_this_chat", "load_skill"}, advertised
            send_tool = next(tool["function"] for tool in payload["tools"] if tool["function"]["name"] == "channel_send")
            assert send_tool["parameters"]["properties"]["channel"]["enum"] == ["whatsapp", "telegram", "slack"]
            if n == 0:
                skill = next(tool["function"] for tool in payload["tools"] if tool["function"]["name"] == "load_skill")
                assert skill["parameters"]["properties"]["name"]["enum"] == ["daily-plan"]
                assert "Review the daily itinerary." in json.dumps(history)
                call = ("load_skill", {"name": "daily-plan"})
            elif n == 1:
                assert json.loads(results[-1]["content"])["instructions"] == "Check the previous discussion first."
                call = ("search_past_chats", {"query": "Private plans"})
            elif n == 2:
                match, = json.loads(results[-1]["content"])["chats"]
                assert match["excerpt"] == "Synthetic Private Appointment"
                call = ("search_this_chat", {"query": "Private booking"})
            elif n == 3:
                match, = json.loads(results[-1]["content"])["matches"]
                assert match["excerpt"] == "Private pier 7"
                call = ("read_calendar_events", {"startDate": "2027-01-12", "endDate": "2027-01-13"})
            elif n == 4:
                call = ("search_messages", {"query": "Private venue"})
            elif n == 5:
                event, = json.loads(results[-2]["content"])["events"]
                message, = json.loads(results[-1]["content"])["messages"]
                call = ("draft_message", {"to": "+12025550123", "text": f'Tomorrow: {event["title"]} at {message["text"]}'})
            elif n == 6:
                assert json.loads(results[-1]["content"]) == {"composerRequested": True}
                event, = json.loads(results[-3]["content"])["events"]
                call = ("channel_send", {"channel": "whatsapp", "text": f'Tomorrow: {event["title"]}'})
            elif n == 7:
                assert "not approved" in json.loads(results[-1]["content"])["error"]
        elif "loop-test" in model:
            call = ("list_files", {"path": "."})
        elif model == "invalid-monitor":
            if n == 0:
                call = ("route_workers", {"plan": [{"id": "fake", "source": "none", "depends_on": []}]})
            elif n == 1:
                call = ("worker_read", {"workerId": "fake", "tool": "read_file"})
        elif "invalid-tool" in model:
            if n == 0:
                call = ("invented_tool", {})
            elif n == 1:
                assert "Unknown tool" in json.dumps(results)
                call = ("read_file", {"path": "hello.txt"})
        elif "unsafe-path" in model:
            if n == 0:
                call = ("create_file", {"path": "../outside.txt", "content": "wrong"})
            else:
                assert "relative folder path" in json.dumps(results)
        elif payload.get("tools"):
            if n == 0:
                call = ("read_file", {"path": "hello.txt"})
            elif n == 1:
                assert "before" in json.dumps(results)
                call = ("edit_file", {"path": "hello.txt", "old_text": "before", "new_text": "after"})
            elif n == 2:
                assert "edited" in json.dumps(results)
                call = ("run_command", {"command": "test \"$(cat hello.txt)\" = after && printf 'verified\\n'", "timeout_seconds": 5})
            elif n == 3:
                assert "verified" in json.dumps(results)
        text = "Updated hello.txt and verified the result." if n else "Hello from Fritz."
        if model.startswith("workers-"):
            text = worker_text
        if model == "read-only-tab" and n:
            page = json.loads(results[-1]["content"])
            matched = "Pickup ready" in page["text"]
            text = json.dumps({"matched": matched, "observation": "Pickup ready" if matched else "Waiting for pickup"})
        if "live-browser" in model:
            text = "Live browser changes verified."
        if model == "decision-test" and n:
            outcome = json.loads(results[-1]["content"])
            text = outcome["error"] if "error" in outcome else f'Probability: {outcome["answers"]["judgment"]["noul"]}'
        if model == "calendar-test" and n:
            event, = json.loads(results[-1]["content"])["events"]
            text = f'Fritz Calendar Verification. [Event source]({event["sourceURL"]})'
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson" if kind == "ollama" else "text/event-stream")
        self.end_headers()
        def emit(v):
            encoded = json.dumps(v)
            self.wfile.write((encoded + "\n" if kind == "ollama" else "data: " + encoded + "\n\n").encode())
            self.wfile.flush()
        try:
            if kind == "compatible":
                emit({"choices": [{"delta": {"reasoning_details": [{"type": "reasoning.encrypted", "index": 0, "data": "opaque-router-signature", "format": "anthropic-claude-v1"}]}}]})
                if call:
                    name, args = call
                    args = json.dumps(args)
                    emit({"choices": [{"delta": {"tool_calls": [{"index": 0, "id": f"call-{n}", "type": "function", "function": {"name": name, "arguments": args[:5]}}]}}]})
                    if "partial-tool" in model:
                        return
                    emit({"choices": [{"delta": {"tool_calls": [{"index": 0, "function": {"arguments": args[5:]}}]}, "finish_reason": "tool_calls"}]})
                else:
                    for piece in text.split(" "):
                        emit({"choices": [{"delta": {"content": piece + " "}}]})
                    emit({"choices": [{"delta": {}, "finish_reason": "stop"}], "usage": {"total_tokens": 42}})
                self.wfile.write(b"data: [DONE]\n\n")
            elif kind == "openai":
                output = [{"type": "reasoning", "id": f"r-{n}", "summary": [], "encrypted_content": "opaque-reasoning"}]
                if call:
                    name, args = call
                    output.append({"type": "function_call", "call_id": f"call-{n}", "name": name, "arguments": json.dumps(args)})
                else:
                    emit({"type": "response.output_text.delta", "delta": text})
                    output.append({"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": text}]})
                emit({"type": "response.completed", "response": {"status": "completed", "output": output, "usage": {"total_tokens": 42}}})
            elif kind == "anthropic":
                emit({"type": "message_start", "message": {"usage": {"input_tokens": 10}}})
                emit({"type": "content_block_start", "index": 0, "content_block": {"type": "thinking", "thinking": "", "signature": ""}})
                emit({"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": "opaque-signature"}})
                emit({"type": "content_block_stop", "index": 0})
                if call:
                    name, args = call
                    emit({"type": "content_block_start", "index": 1, "content_block": {"type": "tool_use", "id": f"call-{n}", "name": name, "input": {}}})
                    emit({"type": "content_block_delta", "index": 1, "delta": {"type": "input_json_delta", "partial_json": json.dumps(args)}})
                else:
                    emit({"type": "content_block_start", "index": 1, "content_block": {"type": "text", "text": ""}})
                    emit({"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": text}})
                emit({"type": "content_block_stop", "index": 1})
                emit({"type": "message_delta", "delta": {"stop_reason": "tool_use" if call else "end_turn"}, "usage": {"output_tokens": 32}})
                emit({"type": "message_stop"})
            elif kind == "gemini":
                parts = [{"functionCall": {"id": f"call-{n}", "name": call[0], "args": call[1]}, "thoughtSignature": "opaque-signature"}] if call else [{"text": text}]
                emit({"candidates": [{"content": {"role": "model", "parts": parts}, "finishReason": "STOP"}], "usageMetadata": {"totalTokenCount": 42}})
            elif kind == "ollama":
                message = {"role": "assistant", "content": "" if call else text}
                if call:
                    message["tool_calls"] = [{"function": {"name": call[0], "arguments": call[1]}}]
                emit({"message": message, "done": True, "done_reason": "stop", "prompt_eval_count": 10, "eval_count": 32})
        except (BrokenPipeError, ConnectionResetError):
            pass


if __name__ == "__main__":
    import argparse
    from http.server import ThreadingHTTPServer
    parser = argparse.ArgumentParser()
    parser.add_argument("--worker-delay", type=float, default=0, help="seconds before each workers-monitor worker reply")
    CodingProvider.worker_delay = parser.parse_args().worker_delay
    server = ThreadingHTTPServer(("127.0.0.1", 0), CodingProvider)
    print(server.server_address[1], flush=True)
    server.serve_forever()
