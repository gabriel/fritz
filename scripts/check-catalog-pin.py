"""Check that all Fritz consumers resolve one reviewed model-catalog commit."""
import json
from pathlib import Path
import re
import tomllib

ROOT = Path(__file__).resolve().parents[1]
REPO = "https://github.com/gabriel/model-catalog.git"


def check(actual, expected, path):
    if actual != expected:
        raise SystemExit(f"{path} has {actual!r}, expected {expected!r}")


def read(path):
    return (ROOT / path).read_text()


def main():
    dependency = tomllib.loads(read("Cargo.toml"))["workspace"]["dependencies"]["model-catalog"]
    check(dependency["git"], REPO, "Cargo.toml")
    revision = dependency["rev"]
    if not re.fullmatch("[a-f0-9]{40}", revision):
        raise SystemExit("Pin model-catalog to a full commit in Cargo.toml")
    packages = tomllib.loads(read("Cargo.lock"))["package"]
    check([p.get("source") for p in packages if p["name"] == "model-catalog"],
          [f"git+{REPO}?rev={revision}#{revision}"], "Cargo.lock")
    if f'.package(url: "{REPO}", revision: "{revision}")' not in read("Package.swift"):
        raise SystemExit(f"Pin model-catalog to {revision} in Package.swift")
    for path in ("Package.resolved", "app/Package.resolved",
                 "app/Fritz.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"):
        pins = json.loads(read(path))["pins"]
        check([(p["location"], p["state"]["revision"]) for p in pins if p["identity"] == "model-catalog"],
              [(REPO, revision)], path)
    url = f"https://codeload.github.com/gabriel/model-catalog/tar.gz/{revision}"
    name = "@gabriel/model-catalog"
    check(json.loads(read("website/package.json"))["devDependencies"][name], url, "website/package.json")
    lock = json.loads(read("website/package-lock.json"))["packages"]
    check(lock["node_modules/" + name]["resolved"], url, "website/package-lock.json")
    print(f"Swift, Rust and the website agree on model-catalog {revision}")


if __name__ == "__main__":
    main()
