"""Exercise Debug app naming with real Git branches and no GitHub setup."""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/dev-runtime.sh"


class DevRuntimeTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="fritz debug name ")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.script = self.root / "scripts/dev-runtime.sh"
        self.script.parent.mkdir()
        shutil.copyfile(SCRIPT, self.script)
        self.git("init", "-b", "main")
        self.git("add", "scripts/dev-runtime.sh")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.com",
                 "commit", "--allow-empty", "-m", "Initial")
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.environment = dict(os.environ, PATH=f"{self.bin}:/usr/bin:/bin")

    def git(self, *args):
        subprocess.run(["git", "-C", str(self.root), *args], check=True, capture_output=True)

    def resolve(self):
        return subprocess.run(["/bin/bash", str(self.script), "--print"],
                              env=self.environment, capture_output=True, text=True)

    def use_linked_worktree(self, branch):
        linked = self.root / "linked checkout"
        self.git("worktree", "add", str(linked), branch)
        self.root = linked
        self.script = self.root / "scripts/dev-runtime.sh"

    def test_primary_checkout_uses_plain_name_without_github_setup(self):
        for branch in ["main", "feature"]:
            with self.subTest(branch=branch):
                self.git("checkout", "-B", branch)
                result = self.resolve()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("app_name=FritzDebug\n", result.stdout)

        gh = self.bin / "gh"
        gh.write_text("#!/bin/sh\necho 51\n")
        gh.chmod(0o755)
        self.assertIn("app_name=FritzDebug51\n", self.resolve().stdout)

        self.git("checkout", "--detach")
        detached = self.resolve()
        self.assertEqual(detached.returncode, 0, detached.stderr)
        self.assertRegex(detached.stdout, r"(?m)^app_name=FritzDebug[0-9a-f]{8}$")

    def test_linked_main_shares_configuration_but_owns_its_sessions(self):
        def runtime(engine):
            self.environment["BROWSER_ENGINE"] = engine
            result = self.resolve()
            self.assertEqual(result.returncode, 0, result.stderr)
            values = dict(line.split("=", 1) for line in result.stdout.splitlines())
            checkout = hashlib.sha256(os.fsencode(self.root.resolve())).hexdigest()[:8]
            suffix = ".chromium" if engine == "chromium" else ""
            self.assertEqual(values["session_service"], f"dev.fritz.provider-credentials.{checkout}{suffix}")
            return values

        primary = {engine: runtime(engine) for engine in ("webkit", "chromium")}
        self.git("switch", "-c", "feature")
        self.use_linked_worktree("main")
        for engine, name in (("webkit", "FritzDebug"), ("chromium", "FritzCrDebug")):
            with self.subTest(engine=engine):
                linked = runtime(engine)
                self.assertEqual(linked["app_name"], name)
                for build in (primary[engine], linked):
                    self.assertEqual(build["bundle_id"], f"dev.fritz.{name}")
                    self.assertEqual(build["keychain_service"], "dev.fritz.provider-credentials.debug")
                    self.assertEqual(Path(build["configuration_directory"]).expanduser(),
                                     Path.home() / "Library/Application Support/FritzDebug/Data")
                    self.assertEqual(build["models_directory"], str(Path.home() / "Models"))
                for key in ("session_service", "data_directory"):
                    self.assertNotEqual(primary[engine][key], linked[key])
                    self.assertNotEqual(primary["webkit"][key], primary["chromium"][key])

    def test_feature_and_detached_head_share_checkout_name_without_pr(self):
        self.git("branch", "feature")
        self.use_linked_worktree("feature")
        feature = self.resolve()
        self.assertEqual(feature.returncode, 0, feature.stderr)
        self.assertRegex(feature.stdout, r"(?m)^app_name=FritzDebug[0-9a-f]{8}$")

        self.git("checkout", "--detach")
        detached = self.resolve()
        self.assertEqual(detached.returncode, 0, detached.stderr)
        self.assertEqual(detached.stdout, feature.stdout)

    def test_feature_with_pr_uses_number_for_name_and_keeps_checkout_isolation(self):
        self.git("branch", "feature")
        self.use_linked_worktree("feature")
        gh = self.bin / "gh"

        for engine, name in (("webkit", "FritzDebug51"), ("chromium", "FritzCrDebug51")):
            with self.subTest(engine=engine):
                self.environment["BROWSER_ENGINE"] = engine
                gh.write_text("#!/bin/sh\nexit 1\n")
                gh.chmod(0o755)
                without_pr = self.resolve()
                gh.write_text("#!/bin/sh\necho 51\n")
                with_pr = self.resolve()
                self.assertEqual(with_pr.returncode, 0, with_pr.stderr)
                self.assertIn(f"app_name={name}\n", with_pr.stdout)
                for prefix in ("bundle_id=", "data_directory=", "keychain_service="):
                    self.assertEqual(next(line for line in with_pr.stdout.splitlines() if line.startswith(prefix)),
                                     next(line for line in without_pr.stdout.splitlines() if line.startswith(prefix)))


if __name__ == "__main__":
    unittest.main()
