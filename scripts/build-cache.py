#!/usr/bin/env python3
"""Configure Fritz build storage and lock the state each command uses."""

import fcntl
import hashlib
import os
from pathlib import Path
import sys


ROOT = Path(__file__).resolve().parent.parent
BUILDS_ROOT = Path(os.environ.get("BUILDS_ROOT") or Path.home() / "Builds").expanduser().resolve()
BUILD_ROOT = Path(os.environ.get("FRITZ_BUILD_ROOT", BUILDS_ROOT / "Machine/Fritz")).expanduser().resolve()
CACHE_ROOT = Path(os.environ.get("FRITZ_CACHE_ROOT", str(BUILD_ROOT))).expanduser().resolve()
CHECKOUT = BUILD_ROOT / "worktrees" / hashlib.sha256(os.fsencode(ROOT)).hexdigest()[:16]


def acquire_lock(path, description):
    lock = open(path, "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print(f"Waiting for the Fritz {description}", file=sys.stderr, flush=True)
        fcntl.flock(lock, fcntl.LOCK_EX)
    os.set_inheritable(lock.fileno(), True)
    return lock


def main():
    if sys.argv[1:] == ["--derived-data"]:
        print(CHECKOUT / "DerivedData")
        return
    command = sys.argv[1:]
    setup = bool(command and command[0] == "--setup")
    if setup:
        command = command[1:]
    if not command:
        raise SystemExit("usage: python3 scripts/build-cache.py [--setup] COMMAND [ARG ...]")

    # Composite mise tasks share their parent's paths and locks.
    if os.environ.get("FRITZ_BUILD_CACHE_ACTIVE") == str(ROOT):
        if os.environ.get("FRITZ_BUILD_CACHE_MODE") == "setup" and not setup:
            raise SystemExit("A Fritz build cannot run under the setup-only lock.")
        os.chdir(ROOT)
        os.execvp(command[0], command)

    CHECKOUT.mkdir(parents=True, exist_ok=True)
    # Setup mutates this checkout's SwiftPM/Xcode state. Package managers
    # protect their download caches; setup does not consume compiled outputs.
    # Take the checkout lock first so waiting on setup never holds up other
    # worktrees' builds. Keep descriptors alive through exec and cancellation.
    locks = [acquire_lock(CHECKOUT / ".lock", f"checkout: {ROOT}")]
    # SwiftPM and Xcode both need a stable local path to Freefall's nested
    # package. Only update our symlink while holding this checkout's lock.
    if freefall := os.environ.get("FRITZ_FREEFALL_SOURCE"):
        source = Path(freefall) / "app"
        if not (source / "Package.swift").is_file():
            raise SystemExit("Freefall sources are missing. Run mise install and mise setup.")
        package = ROOT / "vendor/freefall"
        if not package.is_symlink() or package.readlink() != source:
            if package.exists() and not package.is_symlink():
                raise SystemExit(f"Move the existing {package} before setting up Freefall.")
            package.parent.mkdir(exist_ok=True)
            if package.is_symlink():
                package.unlink()
            package.symlink_to(source, target_is_directory=True)
    if not setup:
        # Lock only writable outputs, not the independently shared package and
        # compiler caches. Cargo's own lock ends before tests/staging consume outputs.
        locks.append(acquire_lock(BUILD_ROOT / ".lock", f"build outputs: {BUILD_ROOT}"))

    # SwiftPM records the absolute path of the optionally mounted Metal compiler
    # in the app's build state. CI can remount it without changing Xcode versions.
    app_scratch = CHECKOUT / "swift-app"
    if metal := os.environ.get("FRITZ_CI_METAL_COMPILER"):
        app_scratch = CHECKOUT / ("swift-app-" + hashlib.sha256(os.fsencode(metal)).hexdigest()[:16])

    paths = {
        "CARGO_TARGET_DIR": BUILD_ROOT / "cargo",
        "FRITZ_SWIFT_BUILD": CHECKOUT / "swift",
        "FRITZ_COMPONENT_SWIFT_BUILD": CHECKOUT / "swift-components",
        "FRITZ_APP_SWIFT_BUILD": app_scratch,
        "FRITZ_DERIVED_DATA": CHECKOUT / "DerivedData",
        "FRITZ_SWIFT_CACHE": CACHE_ROOT / "swift-packages",
        "FRITZ_XCODE_CACHE": CACHE_ROOT / "xcode-packages",
    }
    for path in paths.values():
        path.mkdir(parents=True, exist_ok=True)
    if not setup and (ROOT / ".git").is_file() and CHECKOUT.is_relative_to(
        (BUILDS_ROOT / "Machine").resolve()
    ):
        (CHECKOUT / ".active").touch()
    environment = dict(os.environ, **{key: str(path) for key, path in paths.items()})
    environment.update(FRITZ_BUILD_ROOT=str(BUILD_ROOT), FRITZ_CACHE_ROOT=str(CACHE_ROOT),
                       FRITZ_BUILD_CACHE_ACTIVE=str(ROOT),
                       FRITZ_BUILD_CACHE_MODE="setup" if setup else "build")
    environment.setdefault("FRITZ_TEST_BIN_DIR", str(paths["CARGO_TARGET_DIR"] / "debug"))
    # exec passes the lock descriptors to the task and its subprocesses.
    os.chdir(ROOT)
    os.execvpe(command[0], command, environment)


if __name__ == "__main__":
    main()
