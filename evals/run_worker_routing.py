"""Opt-in cold-start routing benchmark. Sends only the checked-in synthetic assignments."""
import argparse
import json
from pathlib import Path
import subprocess
import time

CORPUS = Path(__file__).with_name("worker_routing_cases.json")


def request_for(corpus, model):
    state, questions = {}, {}
    for case in corpus["assignments"]:
        key = case["id"]
        state[key] = dict(assignment=case["text"], source="none", dependencyCount=0)
        questions[key] = dict(type="choice", criteria=corpus["criteria"],
                              instructions=corpus["instructions"].format(key=key))
    return dict(model=model, state=state, questions=questions)


def score(corpus, result):
    rows = []
    for case in corpus["assignments"]:
        answer = result["answers"][case["id"]]
        choice, expected = answer["choice"], case["expected"]
        probabilities = answer["probabilities"]
        probability = probabilities[choice]
        defer = choice != "default" and min(answer["confidence"], probability) < 0.75
        role = "default" if defer else choice
        brier = sum((probabilities[label] - int(label == expected)) ** 2 for label in corpus["criteria"])
        rows.append(dict(id=case["id"], expected=expected, choice=choice, assigned=role,
                         confidence=answer["confidence"], probability=probability,
                         deferred=defer, brier=brier))
    return dict(cases=rows, correct=sum(r["choice"] == r["expected"] for r in rows),
                policy_correct=sum(r["assigned"] == r["expected"] for r in rows),
                deferrals=sum(r["deferred"] for r in rows),
                mean_brier=sum(r["brier"] for r in rows) / len(rows),
                usage=result.get("usage"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fritz", default="fritz")
    parser.add_argument("--target", action="append", nargs=2, required=True, metavar=("CONNECTION", "MODEL"))
    args = parser.parse_args()
    corpus = json.loads(CORPUS.read_text())
    failed = False
    for index, (connection, model) in enumerate(args.target, 1):
        payload = json.dumps(request_for(corpus, model))
        started = time.monotonic()
        row = dict(target=index, model=model, version=corpus["version"])
        try:
            run = subprocess.run([args.fritz, "decide", "--connection", connection],
                                 input=payload, text=True, capture_output=True, timeout=150, check=True)
            result = json.loads(run.stdout)
            if result["model"] != model:
                raise ValueError("Unexpected model")
            row.update(score(corpus, result))
        except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError) as error:
            # Provider error bodies and command arguments do not belong in benchmark logs.
            row["failure"] = type(error).__name__
            failed = True
        row["elapsed_seconds"] = round(time.monotonic() - started, 3)
        print(json.dumps(row, sort_keys=True), flush=True)
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
