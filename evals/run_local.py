#!/usr/bin/env python3
"""Run offline scenarios through the staged app's resident agent, one pin at a time."""
import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import platform
import tempfile
import threading
import time
import uuid

import context_cases
from run_tools import ROOT, digest, grade, load_cases

sys.path.insert(0, str(ROOT / "tests"))
from evaluation_model_catalog import inspect_model
from pinned_catalog import catalog_snapshot, pinned_catalog
from local_browser_pairing import ConfigurationError
from local_decision_inference import request as decision_request

CASES = Path(__file__).with_name("local_cases.json")
BIN = ROOT / "dist/Fritz.app/Contents/Resources"
CATALOG = BIN / "ModelCatalog_ModelCatalog.bundle/Contents/Resources/catalog-v2.sqlite"
CONTEXT = {"contextTokens": 4096, "reserveTokens": 1024, "automaticCompaction": False}
MAX_TURNS = 6
DEADLINE = 180


@contextmanager
def agent(directory, models):
    env = {key: os.environ[key] for key in ("HOME", "PATH", "TMPDIR", "LANG") if key in os.environ}
    env.update(FRITZ_DATA_DIR=str(directory), FRITZ_MODELS_DIR=str(models),
               FRITZ_KEYCHAIN_SERVICE=f"dev.fritz.provider-credentials.eval.{uuid.uuid4()}")
    child = subprocess.Popen([BIN / "fritz", "--agent"], env=env, text=True,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    inbox = queue.Queue()

    def read():
        try:
            for line in child.stdout:
                inbox.put(json.loads(line))
        finally:
            inbox.put(None)

    threading.Thread(target=read, daemon=True).start()

    def send(method, params):
        key = str(uuid.uuid4())
        events = []
        start = time.monotonic()
        limit = start + DEADLINE
        status = "timeout"
        try:
            child.stdin.write(json.dumps(dict(id=key, method=method, params=params)) + "\n")
            child.stdin.flush()
            while time.monotonic() < limit:
                event = inbox.get(timeout=max(0, limit - time.monotonic()))
                if event is None:
                    status = "eof"
                    break
                events.append(event)
                if event["id"] != key:
                    status = "session_exit"
                    break
                if event["type"] in ("error", "result", "cancelled"):
                    status = event["type"]
                    break
                if ((method == "chat.startLocal" and event.get("contextTokens"))
                        or (method == "decisions.startLocal" and event["type"] == "decision_ready")):
                    status = "ready"
                    break
        except queue.Empty:
            pass
        except KeyboardInterrupt:
            status = "cancelled"
        except BrokenPipeError:
            status = "eof"
        return dict(id=key, status=status, events=events, seconds=round(time.monotonic() - start, 3))

    try:
        yield send
    finally:
        try:
            child.stdin.close()
        except BrokenPipeError:
            pass
        try:
            child.wait(timeout=15)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait()
            raise


def chat(send, params, case, project):
    messages = []
    for name, content in case["files"].items():
        (project / name).write_text(content)
    if case["files"]:
        params = dict(params, folderPath=str(project), folderAccess=case["folder_access"])
    turns = []
    prompts = []
    if "setup" in case:
        prompts.append((case["setup"], case["setup_json"]))
    prompts.append((case["message"] + "\n" + case["prompt"], case["answer_json"]))
    for prompt, expected in prompts:
        messages.append(dict(role="user", content=prompt))
        run = send("chat", dict(params, messages=messages, historyVersion=2, maxTurns=MAX_TURNS))
        verdict = grade(dict(case, answer_json=expected), project, run)
        turns.append(dict(run, **verdict))
        if run["status"] != "result":
            break
        messages.append(dict(role="assistant", content=verdict["answer"]))
    return turns


def decide(send, connection, case):
    request = decision_request(case["message"], model=connection["modelId"])
    run = send("decisions.evaluate", dict(connectionId=connection["id"], request=request))
    if run["status"] != "result":
        return [dict(run, passed=False)]
    result = run["events"][-1]["result"]
    answers = result["answers"]
    probability = answers["reminder"]["noul"]
    choice = answers["intent"]["choice"]
    expected = case["new_reminder"]
    checks = dict(model=result["model"].startswith(request["model"] + "@"),
                  intent=choice == ("reminder" if expected else "other"),
                  probability=0 <= probability <= 1,
                  score=0 <= answers["urgency"]["score"] <= 1,
                  legend=answers["urgency"]["legend"] == {"0": {"urgency": "not urgent"}, "1": {"urgency": "urgent"}})
    return [dict(run, checks=checks, passed=all(checks.values()), choice=choice, probability=probability,
                 squared_error=(probability - int(expected)) ** 2, usage=result["usage"])]


def evaluate(model, models, cases, output, *, context_suite):
    decision = any(m["id"] == model for m in catalog_snapshot(CATALOG.read_bytes())["local_decision"]["models"])
    if context_suite:
        target = "decision" if decision else "chat"
        cases = [case for case in cases if case["target"] == target]
        if not cases:
            raise ValueError(f"No context cases for {target}")
    pin = inspect_model(CATALOG, model, models, decision=decision)
    report = dict(model=model, revision=pin["manifest"]["revision"], hashes={
        f["file"]: f["actual_sha256"] for f in pin["artifacts"]}, attempts=[])
    path = output / (model + ".json")

    def save():
        if context_suite:
            report["scores"] = context_cases.scores(cases, report["attempts"])
        temporary = path.with_suffix(".tmp")
        temporary.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        temporary.replace(path)

    connection = dict(id=str(uuid.uuid4()), name="Local", provider="ollaya" if decision else "fritz", modelId=model)
    remaining = iter(cases)
    while len(report["attempts"]) < len(cases):
        with tempfile.TemporaryDirectory() as tmp, agent(Path(tmp) / "data", models) as send:
            session(send, Path(tmp), remaining, connection, report, save, decision, context_suite=context_suite)
        if report.get("setup") or report["startup"]["status"] != "ready":
            return False
    if context_suite:
        print(model, "scores", json.dumps(report["scores"]), flush=True)
    return all(a["passed"] for a in report["attempts"])


def session(send, root, cases, connection, report, save, decision, *, context_suite):
    model = connection["modelId"]
    setup = send("providers.save", dict(connection=connection))
    if setup["status"] != "result":
        report["setup"] = setup
        save()
        return
    params = dict(connectionId=connection["id"], model=model,
                  context=context_cases.CONTEXT if context_suite else CONTEXT)
    start = send("decisions.startLocal", dict(modelId=model)) if decision else send("chat.startLocal", params)
    if "startup" in report:
        report.setdefault("previous_starts", []).append(report["startup"])
    report["startup"] = start
    save()
    print(model, start["status"], start["seconds"], flush=True)
    if start["status"] == "cancelled":
        raise KeyboardInterrupt
    if start["status"] != "ready":
        return
    params["localSessionId"] = start["id"]
    for case in cases:
        with tempfile.TemporaryDirectory(dir=root) as project:
            if context_suite:
                turns = context_cases.evaluate(send, params, case, Path(project))
            else:
                turns = decide(send, connection, case) if decision else chat(send, params, case, Path(project))
        passed = all(turn["passed"] for turn in turns)
        report["attempts"].append(dict(case=case["id"], passed=passed, turns=turns))
        save()
        print(model, case["id"], passed, [(t["status"], t["seconds"]) for t in turns], flush=True)
        if turns[-1]["status"] == "cancelled":
            raise KeyboardInterrupt
        # Memory probes need a fresh profile, even after a successful write.
        if context_suite or turns[-1]["status"] not in ("result", "error"):
            return


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("models", nargs="+")
    parser.add_argument("--models-dir", type=Path, default=Path.home() / "Models")
    parser.add_argument("--suite", choices=("local", "context"), default="local")
    args = parser.parse_args()
    if len(set(args.models)) != len(args.models):
        parser.error("Give each model once. Start a new run for repetitions.")
    if not CATALOG.is_file() or digest(CATALOG) != digest(pinned_catalog()):
        parser.error("Stage this catalog first with CONFIGURATION=release mise build")
    context_suite = args.suite == "context"
    corpus = CASES.with_name("context_cases.json") if context_suite else CASES
    cases = load_cases(corpus)["cases"]
    run_id = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ") + "-" + uuid.uuid4().hex[:8]
    output = ROOT / "dist/evals" / run_id
    output.mkdir(parents=True)
    print(output, flush=True)
    meta = dict(run_id=run_id, models=args.models, suite=args.suite,
                context=context_cases.CONTEXT if context_suite else CONTEXT,
                max_turns=1 if context_suite else MAX_TURNS, deadline=DEADLINE,
                macos=platform.mac_ver()[0], provider="fritz/ollaya", repetitions=1, max_tool_calls=0 if context_suite else 64,
                sampling="bundled defaults", kv_cache="standard",
                commit=subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                dirty=bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT)),
                sha256={p.name: digest(p) for p in (corpus, Path(__file__), Path(__file__).with_name("run_tools.py"),
                                                   Path(context_cases.__file__), BIN / "fritz", CATALOG)})
    (output / "run.json").write_text(json.dumps(meta, indent=2) + "\n")
    passed = True
    for model in args.models:
        try:
            if not evaluate(model, args.models_dir.resolve(), cases, output, context_suite=context_suite):
                passed = False
        except ConfigurationError as error:
            print(f"{model}: {error}", file=sys.stderr)
            passed = False
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
