#!/usr/bin/env python3
"""Export local evaluation receipts to CSV without prompts, generated text or local paths."""
import argparse
import csv
import json
from pathlib import Path
import sys


def error_category(request):
    if request["status"] != "error":
        return None
    message = request["events"][-1].get("message", "")
    # The original diagnostics may contain paths, arguments or generated text.
    for fragment, label in [
        ("fit available Metal memory", "metal_memory"),
        ("Unable to generate parser for this template", "template"),
        ("Invalid structured tool response", "invalid_action"),
        ("does not match the expected peg-native format", "format"),
        ("stopped before completing the turn (length)", "length"),
        ("reached its model-turn limit", "turn_limit"),
        ("exceeds the configured Harness context budget", "context"),
        ("Empty structured answer", "empty_answer"),
        ("std::exception", "exception"),
        ("failed to load model", "load"),
        ("incompatible with this version", "incompatible"),
    ]:
        if fragment in message:
            return label
    return "other"


def rows(directory):
    run = json.loads((directory / "run.json").read_text())
    for model in run["models"]:
        report = json.loads((directory / f"{model}.json").read_text())
        if report["model"] != model:
            raise ValueError(f"{directory}: mismatched model receipt")
        base = dict(run=run["run_id"], binary=run["sha256"]["fritz"][:12],
                    cache=run.get("kv_cache"), model=model, revision=report["revision"])
        for start in [*report.get("previous_starts", []), report.get("setup") or report["startup"]]:
            yield dict(base, case="startup", status=start["status"], error=error_category(start), seconds=start["seconds"],
                       context=next((e["contextTokens"] for e in start["events"] if e.get("contextTokens")), None))
        for attempt in report["attempts"]:
            for number, turn in enumerate(attempt["turns"], 1):
                row = dict(base, case=attempt["case"], turn=number, seconds=turn["seconds"],
                           status=turn["status"], error=error_category(turn), passed=turn["passed"])
                checks = turn.get("checks", {})
                if isinstance(checks, list):
                    # File check names may include a model-generated filename.
                    row["misses"] = " ".join(c["check"].split(":")[0] if c["check"].startswith("file:")
                                             else c["check"] for c in checks if not c["passed"])
                    row.update(calls=turn["model_calls"], tool_calls=len(turn["calls"]),
                               tool_errors=turn["tool_errors"])
                    usage = turn["usage"] if turn["usage_complete"] else []
                else:
                    row["misses"] = " ".join(k for k, ok in checks.items() if not ok)
                    row.update(choice=turn.get("choice"), probability=turn.get("probability"))
                    usage = [turn["usage"]] if turn.get("usage") else []
                for key in ("input_tokens", "output_tokens", "cached_input_tokens"):
                    if usage and all(isinstance(u.get(key), int) for u in usage):
                        row[key] = sum(u[key] for u in usage)
                yield row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directories", type=Path, nargs="+")
    args = parser.parse_args()
    writer = csv.DictWriter(sys.stdout, fieldnames=[
        "run", "binary", "cache", "model", "revision", "case", "turn", "status", "error", "seconds", "context", "passed",
        "misses", "calls", "tool_calls", "tool_errors", "input_tokens", "output_tokens",
        "cached_input_tokens", "choice", "probability",
    ], lineterminator="\n")
    writer.writeheader()
    for directory in args.directories:
        writer.writerows(rows(directory))


if __name__ == "__main__":
    main()
