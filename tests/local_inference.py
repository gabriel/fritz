"""Opt-in native inference check using a model already installed in an isolated data directory."""
import argparse
import json
import os
from pathlib import Path
import queue
import subprocess
import tempfile
import threading
from urllib.error import HTTPError
from urllib.request import Request, urlopen
import uuid


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", type=Path, required=True)
    parser.add_argument("--executable", type=Path, default=Path("dist/Fritz.app/Contents/Resources/fritz"))
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--resident-cache", action="store_true",
                        help="Check follow-up prefix reuse with an instruction-following model.")
    modes.add_argument("--shared-api", action="store_true",
                       help="Check that a resident chat worker also serves the managed Local API.")
    args = parser.parse_args()
    env = dict(os.environ, FRITZ_DATA_DIR=str(args.data_dir.resolve()))
    registry = json.loads(subprocess.check_output([str(args.executable.resolve()), "providers"], env=env, text=True))
    connection = next(c for c in registry["connections"] if c["provider"] == "fritz" and c["modelId"])
    params = {"connectionId": connection["id"], "model": connection["modelId"]}
    with tempfile.TemporaryFile(mode="w+") as errors:
        agent = subprocess.Popen([str(args.executable.resolve()), "--agent"],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                 stderr=errors, text=True, env=env)
        events = queue.Queue()

        def read():
            for line in agent.stdout:
                events.put(json.loads(line))

        threading.Thread(target=read, daemon=True).start()

        def send(method, params=None):
            request_id = str(uuid.uuid4())
            agent.stdin.write(json.dumps({"id": request_id, "method": method, "params": params or {}}) + "\n")
            agent.stdin.flush()
            return request_id

        def chat(prompt, session=None):
            request = dict(params, messages=[{"role": "user", "content": prompt}])
            if session is not None:
                request["localSessionId"] = session
            return send("chat", request)

        def first_delta(request_id):
            while True:
                event = events.get(timeout=120)
                assert event["id"] == request_id, event
                assert event["type"] not in ("error", "result", "cancelled"), event
                if event["type"] == "delta":
                    assert event["text"]
                    return

        def finish(request_id):
            while True:
                event = events.get(timeout=120)
                assert event["id"] == request_id and event["type"] not in ("error", "cancelled"), event
                if event["type"] == "result":
                    return

        def check_resident_cache():
            context = {"contextTokens": 4096, "reserveTokens": 256, "automaticCompaction": False}
            session = send("chat.startLocal", dict(params, context=context))
            while True:
                event = events.get(timeout=180)
                assert event["id"] == session and event["type"] != "error", event
                if event.get("contextTokens"):
                    break

            def turn(history, expected):
                request_id = send("chat", dict(params, localSessionId=session, context=context,
                                               messages=history, historyVersion=2))
                text = ""
                usage = None
                while True:
                    event = events.get(timeout=180)
                    assert event["id"] == request_id and event["type"] not in ("error", "cancelled"), event
                    if event["type"] == "delta":
                        text += event["text"]
                    if event["type"] == "usage":
                        usage = event["usage"]
                    if event["type"] == "result":
                        break
                assert text.strip().rstrip(".").upper() == expected, text
                assert usage is not None
                return {"role": "assistant", "content": text}, usage

            facts = ("The primary code is COPPER. The secondary code is ORBIT.\n"
                     + "A field worker marked all equipment ready before noon.\n" * 18)
            question = "What is the primary code? Reply with only the code."
            history = [{"role": "user", "content": facts + question}]
            answer, fresh = turn(history, "COPPER")
            assert fresh.get("cached_input_tokens", 0) == 0, fresh
            _, follow = turn(history + [answer, {"role": "user", "content":
                "What is the secondary code in the same log? Reply with only the code."}], "ORBIT")
            assert 0 < follow.get("cached_input_tokens", 0) < follow["input_tokens"], follow
            _, edited = turn([{"role": "user", "content": facts.replace("COPPER", "MAPLE") + question}], "MAPLE")
            assert edited["cached_input_tokens"] == 0, edited
            agent.stdin.close()
            assert agent.wait(timeout=30) == 0
            print("PASS: resident prefix reuse on follow-up and invalidation after an edit")

        def check_shared_api():
            session = send("chat.startLocal", dict(params, shareLocalApi=True))
            while True:
                event = events.get(timeout=120)
                assert event["id"] == session and event["type"] not in ("error", "result", "cancelled"), event
                if event.get("contextTokens"):
                    socket = Path(event["localApiSocket"])
                    break
            assert socket.is_socket() and socket.parent.stat().st_mode & 0o777 == 0o700
            with subprocess.Popen([str(args.executable.resolve()), "local-models", "serve", "--port", "0", "--managed"],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors, text=True, env=env) as api:
                try:
                    ready = json.loads(api.stdout.readline())
                    assert ready["type"] == "service", ready
                    api.stdin.write(json.dumps({"action": "attach", "modelId": params["model"], "socket": str(socket)}) + "\n")
                    api.stdin.flush()
                    status = json.loads(api.stdout.readline())
                    assert status["status"] == "running", status
                    request = Request(ready["address"] + "/api/generate",
                                      json.dumps({"model": params["model"], "prompt": "Say hello.", "stream": False,
                                                  "options": {"num_predict": 32}}).encode(),
                                      {"Content-Type": "application/json"})
                    with urlopen(request, timeout=90) as response:
                        result = json.load(response)
                    assert result["done"] and result["eval_count"] > 0 and result["response"], result
                    request_id = chat("Say hello in one sentence.", session)
                    first_delta(request_id)
                    finish(request_id)
                    agent.stdin.close()
                    assert agent.wait(timeout=30) == 0
                    assert not socket.exists(), socket
                    try:
                        urlopen(request, timeout=10).close()
                    except HTTPError as error:
                        assert error.code == 503, error
                    else:
                        raise AssertionError("The API continued serving a stopped worker")
                    api.stdin.close()
                    assert api.wait(timeout=30) == 0
                finally:
                    if api.poll() is None:
                        api.terminate()
                        api.wait(timeout=10)
            print("PASS: Chat and the Local API used the same worker, and the API stopped serving it when Chat ended")

        try:
            if args.shared_api:
                check_shared_api()
                return
            if args.resident_cache:
                check_resident_cache()
                return
            request_id = chat("Reply with exactly: Fritz is ready.")
            first_delta(request_id)
            finish(request_id)

            session = send("chat.startLocal", params)
            while True:
                event = events.get(timeout=120)
                assert event["id"] == session and event["type"] not in ("error", "result", "cancelled"), event
                if event.get("contextTokens"):
                    break
            request_id = chat("List every integer from 1 to 500, separated by commas.", session)
            first_delta(request_id)
            cancel = send("cancel", {"requestId": request_id})
            cancelled = acknowledged = False
            while not (cancelled and acknowledged):
                event = events.get(timeout=15)
                cancelled |= event["id"] == request_id and event["type"] == "cancelled"
                acknowledged |= event["id"] == cancel and event["type"] == "result"
                assert event["type"] != "error", event
            health = send("health")
            event = events.get(timeout=15)
            assert event["id"] == health and event["type"] == "result", event
            request_id = chat("Reply with exactly: Fritz is still ready.", session)
            first_delta(request_id)
            finish(request_id)
            # EOF during a live request must stop the worker and release Metal weights.
            first_delta(chat("List every integer from 1 to 500, separated by commas.", session))
            agent.stdin.close()
            code = agent.wait(timeout=30)
            errors.seek(0)
            assert code == 0, errors.read()
            print("PASS: one-shot and resident native streaming, resident reuse after cancellation, and clean Metal shutdown on EOF")
        finally:
            if agent.poll() is None:
                agent.kill()
                agent.wait()


if __name__ == "__main__":
    main()
