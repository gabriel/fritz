"""Drive the native Inbox against the private Lantern demo. Remote reads verify UI actions."""
import argparse
import http.client
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import uuid

from mock_provider import Provider, ThreadingHTTPServer


BUNDLE = Path.cwd() / "dist/Fritz.app"
CLI = BUNDLE / "Contents/Resources/fritz"
REPO = "/repos/gabriel/lantern-fritz-demo"
TITLE = "[Lantern demo] Feature · Preview packing lists before export"
DESCRIPTION = "Show the checkbox count before sharing. For REL-11, two maps and a torch should preview as three items."
LINEAR = "Inbox QA · Preview follow-up requested. Count nonempty lines, including repeated maps, before export."
GITHUB = "Inbox review · REL-11 covers pasted lines. Keep the preview count in a separate change so this export stays focused."


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


class Proposal(Provider):
    """Only the model is simulated. Fritz must route the actual proposal to Inbox."""
    outcome = None

    def handle_chat(self, payload):
        results = [m for m in payload["messages"] if m["role"] == "tool"]
        if results:
            Proposal.outcome = json.loads(results[-1]["content"])
            Proposal.receipt.touch()
            return False
        if not any(t["function"]["name"] == "linear_create_issue" for t in payload.get("tools", [])):
            self.send_error(400, "Expected Linear tools")
            return True
        args = {"teamKey": "REL", "title": TITLE, "description": DESCRIPTION}
        call = {"index": 0, "id": "preview-issue", "type": "function",
                "function": {"name": "linear_create_issue", "arguments": json.dumps(args)}}
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        chunk = {"choices": [{"delta": {"tool_calls": [call]}, "finish_reason": "tool_calls"}]}
        self.wfile.write(f"data: {json.dumps(chunk)}\n\ndata: [DONE]\n\n".encode())
        return True


def github(path):
    token = (Path.home() / ".github").read_text().strip()
    conn = http.client.HTTPSConnection("api.github.com", timeout=20)
    try:
        conn.request("GET", REPO + path, headers={"Authorization": "Bearer " + token, "User-Agent": "Fritz-Inbox-Eval"})
        response = conn.getresponse()
        require(response.status == 200, f"GitHub verification returned {response.status}")
        require('rel="next"' not in response.getheader("Link", ""), "Review the expanded demo before running")
        return json.load(response)
    finally:
        conn.close()


def snapshot(env):
    """Use fresh agent reads, independent of the UI's cached data."""
    repo = github("")
    require(repo["private"] and repo["id"] == 1493309370, "Wrong demo repository")
    pr = github("/pulls/4")
    require(pr["state"] == "open" and "REL-11" in pr["title"], "Expected the open packing PR")
    comments = github("/issues/4/comments?per_page=100")
    with subprocess.Popen([CLI, "--agent"], env=env, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as agent:
        def read(method, **variables):
            args = {} if method == "status" else {"connection": connection, "variables": variables}
            request = {"id": str(uuid.uuid4()), "method": "linear." + method, "params": args}
            agent.stdin.write(json.dumps(request) + "\n")
            agent.stdin.flush()
            reply = json.loads(agent.stdout.readline())
            require(reply["id"] == request["id"] and reply["type"] == "result", f"Failed Linear {method}")
            return reply["result"] if method == "status" else reply["result"]["data"]

        status = read("status")
        connection = status.get("connection")
        require(connection and connection["name"] == "rel-me" and status.get("canWrite"),
                "The staged agent needs the rel-me Linear connection with writing enabled")
        issue = read("issue", id="REL-11")["item"]
        require(issue["name"] == "[Lantern demo] Bug · Pasted gear loses its checkboxes" and pr["html_url"] in issue["description"],
                "Unexpected Linear issue")
        activity = read("comments", id=issue["id"])["parent"]["page"]
        matches = read("issues", filter={"title": {"eq": TITLE}, "team": {"key": {"eq": "REL"}}})["page"]
        require(not activity["pageInfo"]["hasNextPage"] and not matches["pageInfo"]["hasNextPage"],
                "Cannot verify uniqueness in a partial page")
        if matches["nodes"]:
            item = read("issue", id=matches["nodes"][0]["id"])["item"]
            require(item["name"] == TITLE and item["description"] == DESCRIPTION, "Preview ticket contents differ")
            if Proposal.outcome and Proposal.outcome.get("success"):
                require(item["identifier"] == Proposal.outcome["identifier"], "Wrong ticket in tool receipt")
        return {"github": sum(c["body"] == GITHUB for c in comments),
                "linear": sum(c["body"] == LINEAR for c in activity["nodes"]), "issue": len(matches["nodes"])}


def run(write):
    require(not BUNDLE.is_symlink() and CLI.is_file(), "Stage the signed release first. See docs/agents/app-use-evals.md")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", BUNDLE], check=True)
    with tempfile.TemporaryDirectory(prefix="lantern-inbox-") as root, ThreadingHTTPServer(("127.0.0.1", 0), Proposal) as server:
        env = {k: os.environ[k] for k in ("HOME", "PATH", "TMPDIR") if k in os.environ}
        env.update(FRITZ_DATA_DIR=root, FRITZ_MODELS_DIR=root + "/models")
        before = snapshot(env)
        Proposal.receipt = Path(root) / "receipt"
        require(max(before.values()) <= 1, "Duplicate demo data. Inspect before continuing.")
        actions = [key for key, count in before.items() if write and count == 0]
        print("Requested UI writes:", actions, flush=True)
        config = dict(actions=actions, title=TITLE, description=DESCRIPTION, github=GITHUB, linear=LINEAR)
        (Path(root) / "scenario.json").write_text(json.dumps(config))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            subprocess.run([CLI, "add-provider", "--name", "Lantern", "--provider", "openai-compatible",
                            "--base-url", f"http://127.0.0.1:{server.server_port}/v1", "--model", "fritz-test", "--default"],
                           env=dict(env, FRITZ_KEYCHAIN_SERVICE="dev.fritz.lantern." + str(uuid.uuid4())),
                           check=True, stdout=subprocess.DEVNULL, timeout=25)
            subprocess.run(["swift", "test", "--package-path", "app", "--scratch-path", os.environ["FRITZ_APP_SWIFT_BUILD"],
                            "--cache-path", os.environ["FRITZ_SWIFT_CACHE"], "--filter", "LanternInboxUI"],
                           env=dict(os.environ, FRITZ_INBOX_UI_DIR=root), check=True)
            require(Proposal.outcome, "No tool result returned to the mock provider")
            if "issue" in actions:
                require(Proposal.outcome.get("success") and Proposal.outcome.get("identifier", "").startswith("REL-"),
                        "Missing Linear creation receipt")
                print("Created", Proposal.outcome["identifier"])
            else:
                require("not approved" in Proposal.outcome.get("error", ""), "Decline did not reach the model")
        finally:
            server.shutdown()
        after = snapshot(env)
        require(after == {k: v + int(k in actions) for k, v in before.items()}, "Unexpected remote changes")
        print("Verified the PR comment, issue discussion and preview ticket counts", after)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", action="store_true", help="Publish missing demo comments and approve one preview ticket")
    try:
        run(parser.parse_args().write)
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode) from None
