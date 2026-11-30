"""Opt-in native inference check using a model already installed in an isolated data directory."""
import argparse
import json
import os
from pathlib import Path
import queue
import subprocess
import tempfile
import threading
import uuid


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", type=Path, required=True)
    parser.add_argument("--executable", type=Path, default=Path("dist/Fritz.app/Contents/Resources/fritz"))
    parser.add_argument("--resident-cache", action="store_true",
                        help="Check follow-up prefix reuse with an instruction-following model.")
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

        try:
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
