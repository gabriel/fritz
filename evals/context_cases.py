"""Synthetic history and saved-memory probes for run_local.py --suite context."""
import uuid

from run_tools import grade

CONTEXT = dict(contextTokens=4096, reserveTokens=1024, keepRecentTokens=800, automaticCompaction=True)


def scores(cases, attempts):
    """Count whole cases, including failed setups. Keep unrun cases visible."""
    results = {attempt["case"]: attempt["passed"] for attempt in attempts}
    groups = {}
    for case in cases:
        if case["target"] == "chat":
            group = case.get("strategy", "profile")
        else:
            group = "skip" if case["add"] is None else "save"
        counts = groups.setdefault(group, dict(passed=0, attempted=0, total=0))
        counts["total"] += 1
        if case["id"] in results:
            counts["attempted"] += 1
            counts["passed"] += int(results[case["id"]])
    return groups


def messages(case):
    # The retained distractor pushes the whole request over budget while
    # leaving the older prefix small enough for just the model-summary case.
    history = []
    if "history" in case:
        filler = "The envelope is made of recycled paper. "
        archive = filler * (165 if case["strategy"] == "model" else 420)
        for i, text in enumerate(case["history"]):
            history.append(dict(role="assistant" if i % 2 else "user", content=text.replace("{archive}", archive)))
        history += [dict(role="user", content="Unrelated packaging notes. " + filler * 115),
                    dict(role="assistant", content="Noted.")]
    return history + [dict(role="user", content=case["message"])]


def grade_chat(case, project, run):
    verdict = grade(dict(case, files={}, required_tools=[], allowed_tools=[]), project, run)
    expected = [(case["strategy"], len(case["history"]))] if "history" in case else []
    actual = []
    # Summary calls don't emit model_wait. Record reported usage separately
    # so a missing summary usage block cannot look like a complete run.
    summary_calls = 0
    reported_summaries = 0
    for event in run["events"]:
        if event["type"] == "context_compacted":
            strategy = event.get("strategy")
            actual.append((strategy, event.get("prefixMessages") if event.get("summary") else None))
            if strategy == "model":
                summary_calls += 1
        elif event["type"] == "model_wait":
            actual.append("answer")
        elif event["type"] == "usage" and "answer" not in actual:
            # Failed summary attempts can still consume tokens before the
            # runtime selects excerpts.
            reported_summaries += 1
    expected.append("answer")
    ok = actual == expected
    verdict["checks"].append(dict(check="checkpoint", passed=ok, rationale=f"Expected {expected}, observed {actual}"))
    verdict["passed"] &= ok
    verdict["model_calls"] += max(summary_calls, reported_summaries)
    verdict["usage_complete"] = len(verdict["usage"]) == verdict["model_calls"] > 0 and all(verdict["usage"])
    return verdict


def evaluate(send, params, case, project):
    """One isolated profile per case. Keep each failed setup or judgment in the report."""
    turns = []

    def request(method, *, expected_entries=None, **options):
        run = send(method, options)
        turns.append(dict(run, method=method, passed=run["status"] == "result"))
        if run["status"] != "result":
            return None
        result = run["events"][-1]["result"]
        if expected_entries is not None and result["entries"] != expected_entries:
            turns[-1].update(checks=dict(profile_setup=False), passed=False)
            return None
        return result

    original = []
    if "memory" in case:
        entry = dict(id=str(uuid.uuid4()), text=case["memory"])
        original = [entry]
        if request("memory.save", expected_entries=original, **entry) is None:
            return turns
        if "edit" in case:
            changed = dict(entry, text=case["edit"])
            if request("memory.save", expected_entries=[changed], **changed) is None:
                return turns
        if case.get("delete") and request("memory.delete", expected_entries=[], id=entry["id"]) is None:
            return turns

    if case["target"] == "chat":
        run = send("chat", dict(params, messages=messages(case), maxTurns=1,
                                includePersonalMemory=case.get("share", True)))
        turns.append(dict(run, method="chat", **grade_chat(case, project, run)))
        return turns

    judgment = request("memory.generate", decisionModel="local:" + params["model"], candidates=case["candidates"])
    if judgment is None:
        return turns
    snapshot = request("memory.list")
    if snapshot is None:
        return turns
    saved = snapshot["entries"]
    expected = case["add"]
    checks = dict(added=judgment.get("added") is (expected is not None),
                  preserved=[e for e in saved if not e.get("automatic")] == original,
                  automatic=[e["text"] for e in saved if e.get("automatic")] == ([expected] if expected else []))
    turns[-1].update(checks=checks, passed=all(checks.values()))
    return turns
