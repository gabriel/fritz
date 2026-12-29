"""Verify stable macos-release launch paths and per-checkout Debug data."""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
EDITIONS = {
    "webkit": ("FritzDebug", "Fritz.app"),
    "chromium": ("FritzCrDebug", "Fritz Chromium.app"),
}


class DevRuntimeTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="fritz debug launch ")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "scripts").mkdir()
        for source in ("scripts/dev-runtime.sh", "release.toml"):
            shutil.copy2(ROOT / source, self.root / source)
        self.git("init", "-b", "main")
        self.git("add", "scripts/dev-runtime.sh", "release.toml")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.com",
                 "commit", "-m", "Initial")
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.environment = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}")

    def git(self, *args):
        subprocess.run(["git", "-C", str(self.root), *args], check=True, capture_output=True)

    def runtime(self, engine):
        result = subprocess.run(["/bin/bash", self.root / "scripts/dev-runtime.sh", "--print"],
                                env=dict(self.environment, BROWSER_ENGINE=engine),
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return dict(line.split("=", 1) for line in result.stdout.splitlines())

    def test_branch_pr_and_detached_head_keep_the_same_launch_and_data(self):
        main = {engine: self.runtime(engine) for engine in EDITIONS}
        self.git("switch", "-c", "feature")
        gh = self.bin / "gh"
        gh.write_text('#!/bin/sh\ntouch "$0.called"\necho 51\n')
        gh.chmod(0o755)
        for engine in EDITIONS:
            self.assertEqual(self.runtime(engine), main[engine])
        self.assertFalse((self.bin / "gh.called").exists())
        self.git("checkout", "--detach")
        for engine in EDITIONS:
            self.assertEqual(self.runtime(engine), main[engine])

    def test_worktrees_share_launch_path_but_keep_separate_ownership_and_sessions(self):
        primary = self.root
        linked = self.root / "linked checkout"
        self.git("worktree", "add", "-b", "feature", str(linked))
        for checkout in (primary, linked):
            self.root = checkout
            suffix = hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:8]
            for engine, (name, filename) in EDITIONS.items():
                with self.subTest(checkout=checkout, engine=engine):
                    values = self.runtime(engine)
                    self.assertEqual(values["app_name"], name)
                    self.assertEqual(values["bundle_id"], f"dev.fritz.{name}")
                    self.assertEqual(Path(values["debug_bundle"]),
                                     Path.home() / "Library/Developer/Fritz/Debug" / filename)
                    self.assertEqual(values["data_id"], f"dev.fritz.{name}.{suffix}")
                    workspace = f"FritzDebug-{suffix}" + ("-Chromium" if engine == "chromium" else "")
                    self.assertEqual(Path(values["data_directory"]),
                                     Path.home() / "Library/Application Support" / workspace / "Data")
                    session = f"dev.fritz.provider-credentials.{suffix}"
                    self.assertEqual(values["session_service"],
                                     session + (".chromium" if engine == "chromium" else ""))
                    self.assertEqual(values["keychain_service"], "dev.fritz.provider-credentials.debug")
                    self.assertEqual(Path(values["configuration_directory"]).expanduser(),
                                     Path.home() / "Library/Application Support/FritzDebug/Data")
                    self.assertEqual(values["models_directory"], str(Path.home() / "Models"))


if __name__ == "__main__":
    unittest.main()
