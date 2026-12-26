"""Locate the exact data compiled into the local runtime without fetching anything."""
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def pinned_catalog():
    # Cargo owns the checkout location, including on CI runners with a custom CARGO_HOME.
    host = subprocess.check_output(["rustc", "--print", "host-tuple"], cwd=ROOT, text=True).strip()
    metadata = subprocess.check_output([
        "cargo", "metadata", "--format-version", "1", "--offline", "--locked", "--filter-platform", host,
    ], cwd=ROOT)
    package, = (p for p in json.loads(metadata)["packages"] if p["name"] == "model-catalog")
    return Path(package["manifest_path"]).parent / "Sources/ModelCatalog/ModelCatalog.json"
