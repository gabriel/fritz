"""Run the pushed checkout's CI on the Mac mini without touching the local GUI."""

import json
import os
import subprocess
from urllib.parse import quote

REPO = "gabriel/fritz"
WORKFLOW = "actions/workflows/public-ci.yml"
RUNNER_LABELS = {"runner-ci", "fritz-isolated-account"}


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def api(path, *args):
    return json.loads(output("gh", "api", f"repos/{REPO}/{path}", *args))


def find_or_dispatch(branch, head):
    # Join automatic PR or main checks before queueing another copy.
    runs = api(
        f"{WORKFLOW}/runs", "-X", "GET", "-f", f"head_sha={head}", "-f", f"branch={branch}"
    )
    for run in runs["workflow_runs"]:
        source = run["head_repository"]
        if run["status"] != "completed" and source and source["full_name"] == REPO:
            return run

    dispatch = api(
        f"{WORKFLOW}/dispatches", "-H", "X-GitHub-Api-Version: 2026-03-10", "-f", f"ref={branch}"
    )
    return api(f"actions/runs/{dispatch['workflow_run_id']}")


def main():
    if os.getenv("SWIFT_TEST_FLAGS") or os.getenv("FRITZ_SNAPSHOT_MODE", "compare") != "compare":
        raise SystemExit("Remote CI runs the full suite in comparison mode. Use mise test-local for custom settings.")
    if output("git", "status", "--porcelain", "--untracked-files=normal"):
        raise SystemExit("Commit and push your changes first. The Mac mini only tests pushed commits.")

    head = output("git", "rev-parse", "HEAD")
    branch = output("git", "branch", "--show-current") or "main"
    refs = api(f"git/matching-refs/heads/{quote(branch)}")
    if not any(ref["ref"] == f"refs/heads/{branch}" and ref["object"]["sha"] == head for ref in refs):
        raise SystemExit(f"Push HEAD to a matching branch first. {REPO}:{branch} does not point to {head}.")

    run = find_or_dispatch(branch, head)
    print(f"Mac mini CI for {branch} ({head[:12]}): {run['html_url']}", flush=True)
    if run["head_sha"] != head:
        raise SystemExit("The branch moved before CI started. Check the remote branch and try again.")

    run_id = str(run["id"])
    subprocess.run(
        ["gh", "run", "watch", run_id, "--repo", REPO, "--compact", "--interval", "15", "--exit-status"],
        check=True,
    )
    # GitHub can report success even when a PR's macOS job was skipped.
    jobs = api(f"actions/runs/{run_id}/jobs")["jobs"]
    if not any(
        job["conclusion"] == "success" and RUNNER_LABELS.issubset(job["labels"])
        for job in jobs
    ):
        raise SystemExit("CI did not complete the Mac mini tests under runner-ci.")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode)
