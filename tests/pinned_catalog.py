"""Locate the exact data compiled into the local runtime without fetching anything."""
from contextlib import closing
from functools import cache
import json
import sqlite3
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


@cache
def pinned_catalog():
    # Cargo owns the checkout location, including on CI runners with a custom CARGO_HOME.
    host = subprocess.check_output(["rustc", "--print", "host-tuple"], cwd=ROOT, text=True).strip()
    metadata = subprocess.check_output([
        "cargo", "metadata", "--format-version", "1", "--offline", "--locked", "--filter-platform", host,
    ], cwd=ROOT)
    package, = (p for p in json.loads(metadata)["packages"] if p["name"] == "model-catalog")
    return Path(package["manifest_path"]).parent / "Sources/ModelCatalog/catalog-v2.sqlite"


def catalog_snapshot(data):
    """Read the exact artifact bytes through the pinned package's projection."""
    with closing(sqlite3.connect(":memory:")) as db:
        db.deserialize(data)
        db.executescript("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;")
        if (db.execute("PRAGMA application_id").fetchone() != (0x4D434154,)
                or db.execute("PRAGMA user_version").fetchone() != (2,)):
            raise ValueError("Expected a v2 model catalog")
        query = pinned_catalog().with_name("v1.sql").read_text()
        return json.loads(db.execute(query).fetchone()[0])
