"""Exercise decision transports and provider boundaries without remote credentials."""
import json
import os
import shutil
import runpy
import sys
from http.server import ThreadingHTTPServer
from pathlib import Path
import subprocess
import tempfile
from threading import Event, Thread
from uuid import uuid4

from coding_integration import Process, assert_gone
from coding_provider import CodingProvider


BIN = Path(os.environ.get("FRITZ_TEST_BIN_DIR", "target/debug")) / "fritz-decision-harness"


class DecisionEndpoint(CodingProvider):
    requests = []
    decision_paths = []
    memory_started = Event()
    memory_continue = Event()

    def log_message(self, *_):
        pass

    def worker_reply(self, model, payload, history, results):
        tools = {tool["function"]["name"] for tool in payload.get("tools", [])}
        prompt = next(m["content"] for m in history if m["role"] == "user")
        if prompt == "direct":
            assert "run_workers" not in tools
            return None, "No workers needed."
        if "run_workers" in tools:
            assert model == "workers-route-chat" and "route_workers" not in tools
            assert "evaluate_decision" not in tools
            if not results and prompt == "fixed":
                return ("run_workers", {"tasks": [
                    dict(id="fixed", task="Fixed task", source="none", depends_on=[]),
                ]}), ""
            if not results:
                task = dict(id="lookup", task="Extract dates", source="none", depends_on=[])
                return ("run_workers", {"tasks": [
                    task, dict(task, id="compare", task="Compare dates", depends_on=["lookup"]),
                    dict(task, id="unsure", task="Ambiguous"),
                    dict(task, id="weak", task="Uncertain"),
                ]}), ""
            result = json.loads(results[-1]["content"])
            if "error" in result:
                return None, result["error"]
            if prompt == "hybrid":
                workers = result["workers"]
                assert workers["compare"]["status"] == "blocked"
                for task in ("lookup", "unsure", "weak"):
                    assert workers[task]["status"] == "failed" and "not installed" in workers[task]["error"], workers
                return None, "Local weights missing."
            if prompt == "fixed":
                assert result["workers"]["fixed"]["report"].strip() == "workers-route-default"
                return None, "Fixed selection."
            assert {key: worker["report"].strip() for key, worker in result["workers"].items()} == {
                "lookup": "workers-route-fast",
                "compare": "workers-route-chat" if prompt in ("quality", "cost") else "workers-route-deep",
                "unsure": "workers-route-chat" if prompt == "quality" else "workers-route-default",
                "weak": "workers-route-fast" if prompt == "cost" else "workers-route-default",
            }
            return None, "Original chat synthesis."
        assert not tools and "private chat" not in json.dumps(payload)
        task = json.loads(prompt)
        if task["assignment"] == "Compare dates":
            assert task["reports"]["lookup"]["report"].strip() == "workers-route-fast"
        else:
            assert not task["reports"]
        endpoint = {"workers-route-fast": "fast", "workers-route-deep": "deep",
                    "workers-route-default": "default", "workers-route-chat": "v1"}[model]
        assert self.path == f"/{endpoint}/chat/completions"
        return None, model

    def do_POST(self):
        if self.path in ("/v1/chat/completions", "/default/chat/completions", "/fast/chat/completions", "/deep/chat/completions"):
            return super().do_POST()
        if self.path in ("/v1/decisions", "/second/decisions"):
            return self.openai_decision()
        assert self.path == "/v1/systemone"
        assert self.headers["Authorization"] == "Bearer test-key"
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        type(self).requests.append(request)
        answers = {
            "intent": {
                "type": "choice",
                "choice": "reminder",
                "probabilities": {"reminder": 0.9, "other": 0.1},
                "confidence": 0.8,
            },
            "time_sensitive": {"type": "noul", "noul": 0.3},
            "priority": {"type": "score", "score": 0.3, "legend": {"0": {"urgency": "low"}, "1": {"urgency": "high"}}, "probabilities": {"0": 0.7, "1": 0.3}, "confidence": 0.4},
        }
        if request["state"].get("invalid"):
            answers["intent"]["probabilities"] = {"reminder": 0.2, "other": 0.2}
        body = json.dumps({"model": "jev-1.13.0", "answers": answers,
                           "usage": {"input_tokens": 24, "output_tokens": 8}}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def openai_decision(self):
        assert self.headers["Authorization"] == "Bearer test-key"
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        type(self).requests.append(request)
        assert request["model"] == "gpt-6-luna"
        if request["questions"][0]["name"] == "task0":
            assert self.path == "/second/decisions"
            assert json.loads(request["input"]) == {
                f"task{i}": dict(assignment=task, source="none", dependencyCount=int(i == 1))
                for i, task in enumerate(["Extract dates", "Compare dates", "Ambiguous", "Uncertain"])
            }
            answers = []
            for i, question in enumerate(request["questions"]):
                assert question["name"] == f"task{i}" and question["type"] == "choice"
                labels = ["default", "fast", "reasoning"]
                assert [item["value"] for item in question["choices"]] == labels
                choice = "reasoning" if i in (1, 2) else "fast"
                probability = 0.6 if i == 2 else 0.9
                answers.append(dict(type="choice", name=question["name"], choice=choice,
                                    confidence=0.6 if i == 3 else 0.9,
                                    probabilities=[dict(value=key, probability=probability if key == choice
                                                        else (1 - probability) / 2) for key in labels]))
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(dict(model="gpt-6-luna", answers=answers,
                                             usage=dict(input_tokens=80, output_tokens=8))).encode())
            return
        if request["questions"][0]["name"] == "memory":
            question, = request["questions"]
            assert question["type"] == "choice" and self.path == "/second/decisions"
            evidence = json.loads(request["input"])
            candidate = evidence["candidates"]["candidate0"]
            choice, probability = "candidate0", 0.98
            if candidate == "I favor metric measurements.":
                assert evidence["saved"] == ["I prefer metric units."]
                choice = "skip"
            elif candidate == "I might like tea.":
                probability = 0.5
            elif candidate == "I live in Oslo.":
                self.memory_started.set()
                assert self.memory_continue.wait(10)
            else:
                assert evidence == {"candidates": {"candidate0": "I prefer metric units."}, "saved": []}
            assert {item["value"] for item in question["choices"]} == {"candidate0", "skip"}
            body = json.dumps({"model": "gpt-6-luna", "answers": [
                {"type": "choice", "name": "memory", "choice": choice, "confidence": probability,
                 "probabilities": [{"value": key, "probability": probability if key == choice else 1 - probability}
                                   for key in ("candidate0", "skip")]}
            ], "usage": {"input_tokens": 24, "output_tokens": 0}}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if request["questions"][0]["name"] == "judgment":
            assert request["questions"] == [{
                "type": "predicate", "name": "judgment",
                "instructions": "Does the meeting last one hour?",
            }], request
            assert request["input"] == "The meeting starts at 9 and ends at 10.", request
            self.decision_paths.append(self.path)
            body = json.dumps({"model": "gpt-6-luna", "answers": [
                {"type": "predicate", "name": "judgment", "probability": 0.9},
            ], "usage": {"input_tokens": 24, "output_tokens": 0}}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body)
            return
        assert [q["name"] for q in request["questions"]] == ["intent", "priority", "time_sensitive"]
        assert request["questions"][0] == {
            "type": "choice", "name": "intent", "instructions": "What is requested?",
            "choices": [{"value": "other", "description": "Something else"},
                        {"value": "reminder", "description": "A reminder"}],
        }
        assert request["questions"][1]["levels"] == [
            {"label": "0", "description": '{"urgency":"low"}'},
            {"label": "1", "description": '{"urgency":"high"}'},
        ]
        assert request["questions"][2]["type"] == "predicate"
        state = json.loads(request["input"])
        answers = [
            {"type": "choice", "name": "intent", "choice": "reminder", "confidence": 0.8,
             "probabilities": [{"value": "reminder", "probability": 0.9}, {"value": "other", "probability": 0.1}]},
            {"type": "score", "name": "priority", "score": 0.3, "confidence": 0.4,
             "probabilities": [{"value": 0, "label": "0", "probability": 0.7}, {"value": 1, "label": "1", "probability": 0.3}]},
            {"type": "predicate", "name": "time_sensitive", "probability": 0.3},
        ]
        failure = state.get("failure")
        if failure == "refusal": answers[0] = {"type": "refusal", "name": "intent"}
        if failure == "name": answers[0]["name"] = "wrong"
        if failure == "order": answers.reverse()
        if failure == "duplicate": answers[0]["probabilities"][1]["value"] = "reminder"
        if failure == "score_label": answers[1]["probabilities"][1]["label"] = "wrong"
        if failure == "score_value": answers[1]["probabilities"][1]["value"] = 8
        if failure == "distribution": answers[0]["probabilities"][1]["probability"] = 0.8
        if failure == "missing": answers.pop()
        body = json.dumps({"model": "gpt-6-luna", "answers": answers,
                           "usage": {"input_tokens": 24, "output_tokens": 0, "total_tokens": 24}}).encode()
        self.send_response(429 if failure == "http" else 200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try: self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError): pass


def openai_transport(endpoint):
    def run(state=None, key="test-key", cancel=False, model="gpt-6-luna"):
        payload = decision_input(endpoint, state, key)
        payload["backend"]["kind"] = "openai"
        payload["request"]["model"] = model
        child = subprocess.Popen([str(BIN), "evaluate"], stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        child.stdin.write(json.dumps(payload) + "\n")
        child.stdin.flush()
        if cancel: child.stdin.close()
        result = json.loads(child.stdout.readline())
        if not cancel: child.stdin.close()
        child.wait(timeout=15)
        assert child.stdout.readline() == "", "Expected one terminal event"
        return result
    agent_result = evaluate_via_agent(endpoint, openai=True)
    assert agent_result["type"] == "result", agent_result
    assert agent_result["result"]["model"] == "gpt-6-luna"
    result = run()
    assert result["type"] == "result", result
    answers = result["result"]["answers"]
    assert answers["intent"]["choice"] == "reminder"
    assert answers["time_sensitive"] == {"type": "noul", "noul": 0.3}
    assert answers["priority"]["legend"] == {"0": {"urgency": "low"}, "1": {"urgency": "high"}}
    assert answers["priority"]["score"] == 0.3
    assert result["result"]["usage"] == {"input_tokens": 24, "output_tokens": 0}
    for failure in ["refusal", "name", "order", "duplicate", "score_label", "score_value", "distribution", "missing", "http"]:
        assert run({"failure": failure})["type"] == "error", failure
    assert "requires an API key" in run(key=None)["message"]
    assert "gpt-6-luna" in run(model="chat-model")["message"]
    assert run(cancel=True)["type"] == "cancelled"
    with tempfile.TemporaryDirectory(prefix="fritz-openai-decisions-") as data:
        env = dict(os.environ, FRITZ_DATA_DIR=data)
        def cli(*args, ok=True, input=None):
            result = subprocess.run([str(BIN.with_name("fritz")), *args], env=env, input=input,
                                    capture_output=True, text=True, timeout=20)
            assert (result.returncode == 0) == ok, result.stderr
            return result
        registry = json.loads(cli("add-provider", "--name", "OpenAI Decisions", "--provider", "openai-decisions",
                                  "--model", "gpt-6-luna", "--base-url", endpoint.removesuffix("/decisions"),
                                  "--api-key-stdin", input="test-key").stdout)
        connection = registry["connections"][0]["id"]
        try:
            assert registry["defaultConnectionId"] is None
            assert json.loads(cli("models", "--connection", connection).stdout) == [{
                "id": "gpt-6-luna", "displayName": "GPT-6 Luna", "context": {"source": "unknown"},
            }]
            request = decision_input(endpoint)["request"]
            request["model"] = "gpt-6-luna"
            saved_result = json.loads(cli("decide", "--connection", connection, input=json.dumps(request)).stdout)
            assert saved_result["answers"]["intent"]["choice"] == "reminder"
            assert "LLM" in cli("default-provider", connection, ok=False).stderr
            assert "LLM" in cli("chat", "Hello", "--connection", connection, ok=False).stderr
            cli("add-provider", "--name", "Invalid model", "--provider", "openai-decisions", "--model", "chat-model", ok=False)
        finally:
            cli("remove-provider", connection)
    print("PASS: OpenAI Decisions wire translation, refusals, invalid answers, usage, cancellation, and chat/default exclusion")


def chat_decision_tool(url):
    with tempfile.TemporaryDirectory(prefix="fritz-chat-decision-") as data:
        env = dict(os.environ, FRITZ_DATA_DIR=data, FRITZ_MODELS_DIR=str(Path(data) / "Models"),
                   FRITZ_KEYCHAIN_SERVICE=f"dev.fritz.provider-credentials.test-{uuid4()}")
        agent = Process(["fritz", "--agent"], env)
        decision_ids = []

        def request(method, params=None, client=agent):
            request_id = str(uuid4())
            client.send({"id": request_id, "method": method, "params": params or {}})
            events = []
            while True:
                event = client.receive()
                assert event["id"] == request_id, event
                events.append(event)
                if event["type"] in ("result", "error", "cancelled"):
                    assert event["type"] == "result", events
                    return events

        def save(name, provider, base_url, model, api_key=None):
            connection_id = str(uuid4())
            params = {"connection": {
                "id": connection_id, "name": name, "provider": provider,
                "baseUrl": base_url, "modelId": model,
            }}
            if api_key is not None:
                params["apiKey"] = api_key
            request("providers.save", params)
            return connection_id

        try:
            chat_id = save("Chat", "openai-compatible", f"{url}/v1", "decision-test")

            def chat(selection, available=True):
                events = request("chat", {
                    "connectionId": chat_id, "model": "decision-test", "decisionToolModel": selection,
                    "messages": [{"role": "user", "content": "Use the decision model about this meeting."}],
                })
                if not available:
                    assert not any(event["type"].startswith("tool_") for event in events), events
                    assert not any(tool["function"]["name"] == "evaluate_decision"
                                   for tool in DecisionEndpoint.requests[-1].get("tools", []))
                    return
                finished, = (event for event in events if event["type"] == "tool_end")
                assert finished["name"] == "evaluate_decision", events
                assert not any(event["type"] == "host_tool_call" for event in events), events
                return finished, "".join(event.get("text", "") for event in events)

            assert request("decisions.models")[-1]["result"]["models"] == []
            chat("automatic", available=False)

            # A chat credential can be explicitly selected for Decisions only at OpenAI.
            # Neither connection authorizes Automatic judgments.
            try:
                shared = save("OpenAI", "openai", "https://api.openai.com/v1/", "gpt-6.2-sol", "test-key")
                decision_ids.append(shared)
                decision_ids.append(save("Custom", "openai", f"{url}/custom", "gpt-6.2-sol", "test-key"))
                option, = request("decisions.models")[-1]["result"]["models"]
                assert option == dict(id=f"remote:{shared}", modelId="gpt-6-luna", name="OpenAI")
                chat("automatic", available=False)
            finally:
                while decision_ids:
                    request("providers.remove", {"id": decision_ids.pop()})

            request("providers.import", {"providers": [{"connection": {
                "id": str(uuid4()), "name": "Needs a Key", "provider": "openai-decisions",
                "baseUrl": f"{url}/missing-key", "modelId": "gpt-6-luna",
            }}]})
            chat("automatic", available=False)
            for name, path in [("First Decision", "/v1"), ("Second Decision", "/second")]:
                decision_ids.append(save(name, "openai-decisions", f"{url}{path}", "gpt-6-luna", "test-key"))
            options = request("decisions.models")[-1]["result"]["models"]
            assert [option["id"] for option in options] == [f"remote:{id}" for id in decision_ids]
            for selection in ("automatic", options[1]["id"]):
                finished, text = chat(selection)
                assert finished["success"] and "Probability: 0.9" in text, (finished, text)
            assert DecisionEndpoint.decision_paths[-2:] == ["/v1/decisions", "/second/decisions"]

            fast = save("Fast", "openai-compatible", f"{url}/fast", "workers-route-fast")
            deep = save("Reasoning", "openai-compatible", f"{url}/deep", "workers-route-deep")
            general = save("General", "openai-compatible", f"{url}/default", "workers-route-default")
            default = dict(connectionId=general, model="workers-route-default")
            routing = dict(defaultModel=default, decisionModel=options[1]["id"],
                           fast=dict(connectionId=fast, model="workers-route-fast"),
                           reasoning=dict(connectionId=deep, model="workers-route-deep"))
            params = dict(connectionId=chat_id, model="workers-route-chat", workerAgents=True,
                          workerRouting=routing, messages=[dict(role="user", content="private chat")])
            first = len(DecisionEndpoint.requests)
            for policy in (None, {"fast": routing["fast"], "decisionModel": options[1]["id"]}):
                request("chat", dict(params, workerRouting=policy, messages=[dict(role="user", content="direct")]))
            assert len(DecisionEndpoint.requests) == first + 2
            first = len(DecisionEndpoint.requests)
            events = request("chat", dict(params, workerRouting=dict(defaultModel=default),
                                          messages=[dict(role="user", content="fixed")]))
            assert [call["model"] for call in DecisionEndpoint.requests[first:]] == [
                "workers-route-chat", "workers-route-default", "workers-route-chat",
            ]
            assert "Fixed selection." in "".join(e.get("text", "") for e in events)
            first = len(DecisionEndpoint.requests)
            events = request("chat", params)
            calls = DecisionEndpoint.requests[first:]
            assert len(calls) == 7 and calls[1]["model"] == "gpt-6-luna", calls
            assert calls[0]["model"] == calls[-1]["model"] == "workers-route-chat"
            assert "Original chat synthesis." in "".join(e.get("text", "") for e in events), events
            assert "test-key" not in json.dumps(events) and "Extract dates" not in json.dumps(events)
            assert not any(e["type"] == "host_tool_call" for e in events)
            usage = [e for e in events if e["type"] == "usage"]
            assert sorted(e["model_call"] for e in usage) == list(range(1, 8)), usage
            assert usage[1]["provider"] == "openai-decisions" and usage[1]["usage"]["input_tokens"] == 80
            assert {e["workerId"]: e.get("modelId") for e in usage if "workerId" in e} == {
                "lookup": "workers-route-fast", "compare": "workers-route-deep", "unsure": "workers-route-default", "weak": "workers-route-default",
            }
            assert any("reasoning · workers-route-deep" in e.get("summary", "") for e in events)
            starts = [e for e in events if e["type"] == "tool_start"]
            route = next(json.loads(e["details"]) for e in starts if e["name"] == "route_workers")
            assert [t["id"] for t in route["plan"]] == ["lookup", "compare", "unsure", "weak"]
            workers = [json.loads(e["details"]) for e in starts if e["name"] == "run_workers"]
            assert all("plan" not in w for w in workers)
            assert all(w["inputBudget"] > 0 and w["inputRate"] is None for w in workers)
            assert {w["workerId"]: w["reason"] for w in workers} == {
                "lookup": "Workload match", "compare": "Workload match",
                "unsure": "Below routing threshold", "weak": "Below routing threshold",
            }
            routed = next(w for w in workers if w["workerId"] == "compare")
            assert (routed["role"], routed["modelId"], routed["provider"]) == ("reasoning", "workers-route-deep", "openai-compatible")
            # Reuse the coordinator as the isolated Plan worker. The two borderline
            # tasks distinguish probability from confidence and Quality from Cost.
            for optimization, borderline in [("quality", ("plan", "default")), ("cost", ("default", "fast"))]:
                policy = dict(routing, optimization=optimization,
                              reasoning=dict(connectionId=chat_id, model="workers-route-chat"))
                events = request("chat", dict(params, workerRouting=policy,
                                              messages=[dict(role="user", content=optimization)]))
                assert "Original chat synthesis." in "".join(e.get("text", "") for e in events), events
                workers = [json.loads(e["details"]) for e in events
                           if e["type"] == "tool_start" and e["name"] == "run_workers"]
                assert {worker["workerId"]: worker["role"] for worker in workers} == {
                    "lookup": "fast", "compare": "plan", "unsure": borderline[0], "weak": borderline[1],
                }
            local_id = save("Local", "fritz", "", "inkling-2-mini-iq4_nl")
            local_worker_routing(request, params, env, local_id)
            memory_generation(agent, request, options[1]["id"])
            request("providers.remove", {"id": decision_ids.pop()})
            first = len(DecisionEndpoint.requests)
            events = request("chat", params)
            assert len(DecisionEndpoint.requests) == first + 2  # No alternate decision or worker calls.
            assert any(e["type"] == "tool_end" and e["name"] == "route_workers" and not e["success"]
                       and "Project Settings" in e["details"] for e in events), events
            request("providers.remove", {"id": fast})
            first = len(DecisionEndpoint.requests)
            events = request("chat", dict(params, messages=[dict(role="user", content="direct")]))
            assert "No workers needed." in "".join(e.get("text", "") for e in events)
            assert len(DecisionEndpoint.requests) == first + 1
            assert any(e["type"] == "activity" and "new fast model" in e["message"] for e in events), events
            request("providers.remove", {"id": general})
            events = request("chat", dict(params, workerRouting=dict(defaultModel=default),
                                          messages=[dict(role="user", content="direct")]))
            assert any(e["type"] == "activity" and "new default model" in e["message"] for e in events), events
            print("PASS: worker routing, confidence policy, provider isolation, usage and unavailable router")
            finished, text = chat(options[1]["id"])
            assert not finished["success"] and "Settings → Tools" in text, text
            assert DecisionEndpoint.decision_paths[-2:] == ["/v1/decisions", "/second/decisions"]
            request("providers.remove", {"id": decision_ids.pop()})
            chat("automatic", available=False)
        finally:
            for connection_id in decision_ids:
                request("providers.remove", {"id": connection_id})
            agent.finish()
    print("PASS: decision tool availability, automatic and explicit selection, and removal")


def local_worker_routing(request, params, env, local_id):
    # Keep the real agent, chat harness and mock chat endpoints. Only stand in for native weights.
    model = "pplx-decider-flash-v1.2-q8_0"
    params = dict(params, workerRouting=dict(params["workerRouting"], decisionModel=f"local:{model}"))
    first = len(DecisionEndpoint.requests)
    events = request("chat", params)
    assert len(DecisionEndpoint.requests) == first + 2  # No fallback to the configured remote router.
    assert any(e["type"] == "tool_end" and e["name"] == "route_workers" and not e["success"]
               and "Project Settings" in e["details"] for e in events), events

    with tempfile.TemporaryDirectory(prefix="fritz-local-router-") as directory:
        root = Path(directory)
        for binary in ("fritz", "fritz-harness"):
            shutil.copy2(BIN.with_name(binary), root / binary)
        stub = root / "fritz-decision-harness"
        stub.write_text(f"""#!{sys.executable}
import json, sys
assert sys.argv[1:] == ["evaluate"]
data = json.loads(sys.stdin.readline())
assert data["backend"] == dict(kind="ollaya") and not data.get("apiKey") and data["modelStore"]
request = data["request"]
assert request["model"] == "{model}" and "private chat" not in json.dumps(request)
assert request["state"]["task1"]["dependencyCount"] == 1
answers = dict()
for key, choice in zip(request["questions"], ("fast", "reasoning", "default", "default")):
    criteria = request["questions"][key]["criteria"]
    answers[key] = dict(type="choice", choice=choice, confidence=1,
                        probabilities=dict((label, int(label == choice)) for label in criteria))
print(json.dumps(dict(type="result", result=dict(model=request["model"], answers=answers))))
""")
        stub.chmod(0o755)
        models = root / "Models"
        models.mkdir()
        (models / "decider-flash-v1.2-q8_0.gguf").touch()
        client = Process([root / "fritz", "--agent"], dict(env, FRITZ_MODELS_DIR=str(models)))
        try:
            first = len(DecisionEndpoint.requests)
            events = request("chat", params, client=client)
            assert len(DecisionEndpoint.requests) == first + 6  # Only coordinator and workers.
            assert any(e["type"] == "usage" and e.get("provider") == "ollaya"
                       and e.get("modelId") == model for e in events), events
            assert "Original chat synthesis." in "".join(e.get("text", "") for e in events)

            # A remote Plan can classify locally and dispatch both native targets.
            # With no chat weights installed, no assignment may retry remotely.
            policy = dict(defaultModel=dict(connectionId=local_id, model="inkling-2-mini-iq4_nl"),
                          fast=dict(connectionId=local_id, model="qwen2.5-1.5b-instruct-q4_k_m"),
                          decisionModel=f"local:{model}")
            first = len(DecisionEndpoint.requests)
            events = request("chat", dict(params, workerRouting=policy,
                                          messages=[dict(role="user", content="hybrid")]), client=client)
            calls = DecisionEndpoint.requests[first:]
            assert [call["model"] for call in calls] == ["workers-route-chat", "workers-route-chat"], calls
            assert "Local weights missing." in "".join(e.get("text", "") for e in events), events
            workers = [json.loads(e["details"]) for e in events
                       if e["type"] == "tool_start" and e["name"] == "run_workers"]
            assert {w["workerId"]: w["modelId"] for w in workers} == {
                "lookup": "qwen2.5-1.5b-instruct-q4_k_m", "compare": "inkling-2-mini-iq4_nl",
                "unsure": "inkling-2-mini-iq4_nl", "weak": "inkling-2-mini-iq4_nl",
            }, workers
        finally:
            client.finish()


def memory_generation(agent, request, model):
    def generate(*candidates):
        return request("memory.generate", {"decisionModel": model, "candidates": candidates})[-1]["result"]["added"]

    assert generate("I prefer metric units.", "i PREFER   metric units")
    entry, = request("memory.list")[-1]["result"]["entries"]
    assert entry["automatic"] and entry["text"] == "I prefer metric units."
    calls = len(DecisionEndpoint.requests)
    assert not generate("I prefer METRIC units!")
    assert len(DecisionEndpoint.requests) == calls
    assert not generate("I favor metric measurements.")
    assert not generate("I might like tea.")
    assert request("memory.list")[-1]["result"]["entries"] == [entry]
    edited = {"id": entry["id"], "text": "Use metric units."}
    assert request("memory.save", edited)[-1]["result"]["entries"] == [edited]

    # A slow judgment must neither block a deletion nor write against stale evidence.
    agent.send({"id": "slow", "method": "memory.generate",
                "params": {"decisionModel": model, "candidates": ["I live in Oslo."]}})
    try:
        assert DecisionEndpoint.memory_started.wait(10)
        assert request("memory.delete", {"id": entry["id"]})[-1]["result"]["entries"] == []
    finally:
        DecisionEndpoint.memory_continue.set()
    event = agent.receive()
    assert event["id"] == "slow" and not event["result"]["added"], event
    assert request("memory.list")[-1]["result"]["entries"] == []
    print("PASS: automatic memory generation, deduplication, editing and deletion during inference")


def resident_slot_lifecycle():
    with tempfile.TemporaryDirectory(prefix="fritz-resident-slot-") as data:
        root = Path(data)
        shutil.copy2(BIN.with_name("fritz"), root / "fritz")
        # Stand-in native engines exercise the real agent process controls without model weights.
        (root / "fritz-decision-harness").write_text(f"""#!{sys.executable}
import json, sys
if sys.argv[1:] == ["evaluate"]:
    # Keep the one-shot worker alive until the agent cancels its private pipe.
    sys.stdin.read()
    sys.exit(0)
assert sys.argv[1:] == ["resident", "--managed"]
opened = json.loads(sys.stdin.readline())
session = opened["id"]
print(json.dumps(dict(type="opened", version=1, id=session, sessionId=session,
                      generation=0, loaded=True)), flush=True)
for line in sys.stdin:
    turn = json.loads(line)
    result = dict(model=opened["model"], answers={{
        "judgment": dict(type="noul", noul=turn["request"]["state"]["probability"]),
    }})
    print(json.dumps(dict(type="result", version=1, id=turn["id"], sessionId=session,
                          generation=turn["generation"], result=result)), flush=True)
""")
        (root / "fritz-harness").write_text(f"""#!{sys.executable}
import json, sys
assert sys.argv[1:] == ["local-session"]
json.loads(sys.stdin.readline())
print(json.dumps(dict(type="activity", contextTokens=2048)), flush=True)
if sys.stdin.readline():
    print(json.dumps(dict(type="delta", text="Partial reply")), flush=True)
    sys.exit(23)
""")
        for binary in ("fritz-harness", "fritz-decision-harness"):
            (root / binary).chmod(0o755)

        env = dict(os.environ, FRITZ_DATA_DIR=str(root / "data"), FRITZ_MODELS_DIR=str(root / "Models"))
        agent = Process([root / "fritz", "--agent"], env)

        def send(id, method, **params):
            agent.send(dict(id=id, method=method, params=params))

        def receive(id, kind):
            event = agent.receive()
            assert (event["id"], event["type"]) == (id, kind), event
            return event

        def setup(id, provider, model):
            connection_id = str(uuid4())
            send(id, "providers.save", connection=dict(id=connection_id, name=id, provider=provider, modelId=model))
            receive(id, "result")
            return connection_id

        def stop(id):
            cancel = f"stop-{id}"
            send(cancel, "cancel", requestId=id)
            received = {event["id"]: event["type"] for event in (agent.receive(), agent.receive())}
            assert received == {cancel: "result", id: "cancelled"}, received

        try:
            chat = setup("chat", "fritz", "qwen3-0.6b-q4_k_m")
            decision = setup("decision", "ollaya", "laya-en")
            send("llm", "chat.startLocal", model="qwen3-0.6b-q4_k_m", connectionId=chat)
            receive("llm", "activity")
            send("watch", "decisions.watchLocal")
            assert receive("watch", "decision_activity")["modelId"] is None
            send("temporary", "decisions.evaluate", connectionId=decision, request={
                "model": "laya-en", "state": {"probability": 0.8},
                "questions": {"judgment": {"type": "noul", "instructions": "Is this likely?"}},
            })
            assert receive("watch", "decision_activity")["modelId"] == "laya-en"
            send("interrupt", "cancel", requestId="temporary")
            events = {event["id"]: event for event in (agent.receive(), agent.receive(), agent.receive())}
            assert events["temporary"]["type"] == "cancelled" and events["interrupt"]["type"] == "result"
            assert events["watch"]["type"] == "decision_activity" and events["watch"]["modelId"] is None
            stop("watch")
            send("first", "decisions.startLocal", modelId="laya-en")
            first = receive("first", "decision_ready")["processId"]
            send("blocked", "decisions.startLocal", modelId="kev-4b")
            assert "Another local decision model" in receive("blocked", "error")["message"]
            for index, probability in enumerate((0.8, 0.2)):
                id = f"turn-{index}"
                send(id, "decisions.evaluate", connectionId=decision, request={
                    "model": "laya-en", "state": {"probability": probability},
                    "questions": {"judgment": {"type": "noul", "instructions": "Is this likely?"}},
                })
                assert receive(id, "result")["result"]["answers"]["judgment"]["noul"] == probability
            stop("first")
            assert_gone(first)
            send("second", "decisions.startLocal", modelId="kev-4b")
            second = receive("second", "decision_ready")["processId"]
            assert second != first
            stop("llm")
            # The decision worker remains resident after local chat exits.
            os.kill(second, 0)

            send("interrupted", "chat.startLocal", model="qwen3-0.6b-q4_k_m", connectionId=chat)
            receive("interrupted", "activity")
            send("partial", "chat", model="qwen3-0.6b-q4_k_m", connectionId=chat,
                 localSessionId="interrupted", messages=[dict(role="user", content="Keep writing")])
            assert receive("partial", "delta")["text"] == "Partial reply"
            failures = {}
            for _ in range(2):
                event = agent.receive()
                assert event["type"] == "error", event
                failures[event["id"]] = event["message"]
            assert set(failures) == {"interrupted", "partial"}, failures
            assert "exit code 23" in failures["partial"], failures
            assert failures["partial"] == failures["interrupted"], failures
            send("still-running", "health")
            receive("still-running", "result")
        finally:
            agent.finish()
        assert_gone(second)
    print("PASS: independent local chat and resident decision slots, evaluation reuse, process cleanup, and local chat exit diagnostics")


def decision_input(endpoint, state=None, key="test-key"):
    return {
        "request": {
            "model": "jev-latest",
            "state": state or {"message": "Remind me tomorrow"},
            "questions": {
                "intent": {"type": "choice", "instructions": "What is requested?",
                           "criteria": {"reminder": "A reminder", "other": "Something else"}},
                "time_sensitive": {"type": "noul", "instructions": "Is this urgent?"},
                "priority": {"type": "score", "instructions": "How urgent?", "criteria": [{"urgency": "low"}, {"urgency": "high"}]},
            },
        },
        "backend": {"kind": "jev", "endpoint": endpoint},
        "apiKey": key,
    }


def evaluate(endpoint, state=None, key="test-key", cancel=False):
    child = subprocess.Popen([str(BIN), "evaluate"], stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    child.stdin.write(json.dumps(decision_input(endpoint, state, key)) + "\n")
    child.stdin.flush()
    if cancel:
        child.stdin.close()
    line = child.stdout.readline()
    result = json.loads(line)
    child.wait(timeout=15)
    assert child.stdout.readline() == "", "Expected one terminal event"
    return result


def evaluate_via_agent(endpoint, openai=False):
    with tempfile.TemporaryDirectory(prefix="fritz-decision-test-") as data:
        env = os.environ.copy()
        env["FRITZ_DATA_DIR"] = data
        env["FRITZ_MODELS_DIR"] = str(Path(data) / "Models")
        child = subprocess.Popen([str(BIN.with_name("fritz")), "--agent"],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE, text=True, env=env)
        jev_connection = {
            "id": "e2aa77fb-18e9-42c8-9e47-45798368ab35",
            "name": "Jev", "provider": "jev", "modelId": "jev-latest",
        }
        payload = decision_input(endpoint)
        if openai:
            jev_connection.update(name="OpenAI Decisions", provider="openai-decisions", modelId="gpt-6-luna")
            payload["backend"]["kind"] = "openai"
            payload["request"]["model"] = "gpt-6-luna"
        child.stdin.write(json.dumps({"id": "catalog-1", "method": "models.list",
                                      "params": {"connection": jev_connection,
                                                 "apiKey": "test-key"}}) + "\n")
        child.stdin.write(json.dumps({"id": "decision-1", "method": "decisions.evaluate",
                                      "params": payload}) + "\n")
        child.stdin.flush()
        events = [json.loads(child.stdout.readline()) for _ in range(2)]
        child.stdin.close()
        child.wait(timeout=15)
        assert child.returncode == 0, child.stderr.read()
        catalog = next(event for event in events if event["id"] == "catalog-1")
        assert catalog["result"]["models"][0]["id"] == ("gpt-6-luna" if openai else "jev-latest"), catalog
        return next(event for event in events if event["id"] == "decision-1")


def local_provider_boundaries():
    with tempfile.TemporaryDirectory(prefix="fritz-local-decision-") as data:
        env = dict(os.environ, FRITZ_DATA_DIR=data, FRITZ_MODELS_DIR=str(Path(data) / "Models"))
        def cli(*args, ok=True, input=None):
            result = subprocess.run([str(BIN.with_name("fritz")), *args], env=env,
                                    input=input, capture_output=True, text=True, timeout=20)
            assert (result.returncode == 0) == ok, (args, result.stdout, result.stderr)
            return result
        catalog = json.loads(cli("decision-models", "list").stdout)["models"]
        model = catalog[0]["id"]
        assert catalog and not any(item["installed"] for item in catalog)
        assert any(item["id"] == "kev-4b" for item in catalog)
        registry = json.loads(cli("add-provider", "--name", "Local decision", "--provider", "ollaya", "--model", model).stdout)
        connection = registry["connections"][0]["id"]
        assert registry["defaultConnectionId"] is None
        assert json.loads(cli("models", "--connection", connection).stdout) == []
        assert "LLM" in cli("default-provider", connection, ok=False).stderr
        assert "LLM" in cli("chat", "Hello", "--connection", connection, ok=False).stderr
        request = decision_input("unused")["request"]
        request["model"] = model
        assert "not installed" in cli("decide", "--connection", connection, input=json.dumps(request), ok=False).stderr
        for item in catalog:
            request["model"] = item["id"]
            assert "not installed" in cli("decide", "--connection", connection, input=json.dumps(request), ok=False).stderr
        request["model"] = "../../outside"
        assert "Unknown local decision model" in cli("decide", "--connection", connection, input=json.dumps(request), ok=False).stderr
        cli("add-provider", "--name", "Invalid endpoint", "--provider", "ollaya", "--base-url", "https://example.com", ok=False)
        cli("add-provider", "--name", "Invalid key", "--provider", "ollaya", "--api-key-stdin", input="synthetic-key", ok=False)
        assert not (Path(data) / "Models").exists(), "Listing/evaluation must never download weights"
        print("PASS: local decision discovery, explicit-install requirement, missing model, native provider validation, chat/default exclusion")


def local_private_input():
    with tempfile.TemporaryDirectory(prefix="fritz-host-decision-") as data:
        payload = decision_input("unused")
        payload["request"]["model"] = "kev-4b"
        payload["backend"] = {"kind": "ollaya"}
        payload["apiKey"] = None
        cases = [(None, None, "explicit modelStore"),
                 ({"directory": "relative"}, None, "absolute"),
                 ({"directory": data}, "forbidden-local-key", "API key"),
                 ({"directory": data}, None, "not installed")]
        for store, key, message in cases:
            payload["modelStore"] = store
            payload["apiKey"] = key
            child = subprocess.Popen([str(BIN), "evaluate"], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            child.stdin.write(json.dumps(payload) + "\n")
            child.stdin.flush()
            terminal = json.loads(child.stdout.readline())
            child.stdin.close()
            child.wait(timeout=15)
            assert terminal["type"] == "error" and message in terminal["message"], terminal
            assert child.stdout.readline() == "", "Expected one terminal event"
        assert not any(Path(data).iterdir()), "Local inference must not create or download model artifacts"
        print("PASS: private local decisions require explicit absolute paths, reject credentials, and never download")


def routing_benchmark_fixture():
    benchmark = runpy.run_path(str(Path(__file__).resolve().parents[1] / "evals/run_worker_routing.py"))
    corpus = json.loads(benchmark["CORPUS"].read_text())
    request = benchmark["request_for"](corpus, "fixture")
    assert "expected" not in json.dumps(request)
    answers = {}
    for case in corpus["assignments"]:
        expected = case["expected"]
        probabilities = {label: float(label == expected) for label in corpus["criteria"]}
        answers[case["id"]] = dict(choice=expected, probabilities=probabilities,
                                   confidence=0.74 if case["id"] == "task0" else 0.75)
    scores = benchmark["score"](corpus, dict(answers=answers))
    assert scores["correct"] == 4 and scores["policy_correct"] == 3
    assert scores["mean_brier"] == 0 and scores["deferrals"] == 1


def main():
    routing_benchmark_fixture()
    local_provider_boundaries()
    resident_slot_lifecycle()
    local_private_input()
    server = ThreadingHTTPServer(("127.0.0.1", 0), DecisionEndpoint)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    endpoint = f"http://127.0.0.1:{server.server_port}/v1/systemone"
    try:
        openai_transport(endpoint.replace("systemone", "decisions"))
        chat_decision_tool(endpoint.removesuffix("/v1/systemone"))
        result = evaluate(endpoint)
        assert result["type"] == "result", result
        assert result["result"]["answers"]["intent"]["choice"] == "reminder"
        assert result["result"]["model"] == "jev-1.13.0"
        assert result["result"]["answers"]["priority"]["legend"]["1"] == {"urgency": "high"}
        assert DecisionEndpoint.requests[-1]["questions"]["time_sensitive"]["type"] == "noul"
        agent_result = evaluate_via_agent(endpoint)
        assert agent_result["id"] == "decision-1" and agent_result["type"] == "result", agent_result
        assert agent_result["result"]["answers"]["intent"]["choice"] == "reminder"
        assert evaluate(endpoint, {"invalid": True})["type"] == "error"
        assert evaluate(endpoint, key=None)["type"] == "error"
        assert evaluate(endpoint, cancel=True)["type"] == "cancelled"
        print("PASS: Jev decision catalog, typed request/response, agent supervision, invalid answer rejection, missing key, pipe cancellation")
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)


if __name__ == "__main__":
    main()
