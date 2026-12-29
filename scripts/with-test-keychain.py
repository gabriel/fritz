#!/usr/bin/env python3
"""Run CI tests with a disposable Keychain on the dedicated macOS runner.

This temporarily changes the runner user's default Keychain and search list.
Requires the dedicated runner-ci account; never use a desktop login account.
The empty password is for synthetic test fixtures only, never user credentials.
"""
from contextlib import suppress
import os
from pathlib import Path
import pwd
import shlex
import signal
import subprocess
import sys
import tempfile


def security(*args):
    return subprocess.check_output(["/usr/bin/security", *args], text=True).strip()


def interrupted(signum, _frame):
    raise SystemExit(128 + signum)


def run_tests(command):
    # Start the deadline after acquiring the shared desktop. Keep this
    # wrapper alive to stop the test group and restore both preferences.
    process = subprocess.Popen(command, start_new_session=True)
    try:
        return process.wait(timeout=15 * 60)
    except subprocess.TimeoutExpired:
        raise SystemExit("Fritz tests exceeded 15 minutes in the shared GUI session.") from None
    finally:
        if process.poll() is None:
            with suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                with suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGKILL)
                process.wait()


def main():
    if not sys.argv[1:]:
        raise SystemExit("Usage: with-test-keychain.py COMMAND [ARG ...]")
    # These preferences belong to the entire macOS account, not this process.
    # A lock or a finally block cannot protect desktop apps while tests run,
    # and forced termination can bypass restoration entirely.
    if pwd.getpwuid(os.getuid()).pw_name != "runner-ci":
        raise SystemExit(
            "Refusing to change account-wide Keychain preferences. "
            "Run CI under the dedicated runner-ci macOS account; "
            "ordinary local tests use mise test-local without this wrapper."
        )
    original_default = shlex.split(security("default-keychain", "-d", "user"))
    original_search = shlex.split(security("list-keychains", "-d", "user"))
    if len(original_default) != 1:
        raise SystemExit("Expected one default Keychain to restore after testing.")
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGINT, interrupted)
    with tempfile.TemporaryDirectory(prefix="fritz-test-keychain-", dir=os.environ.get("RUNNER_TEMP")) as directory:
        keychain = str(Path(directory) / "fixtures.keychain-db")
        try:
            security("create-keychain", "-p", "", keychain)
            security("set-keychain-settings", keychain)
            security("unlock-keychain", "-p", "", keychain)
            security("list-keychains", "-d", "user", "-s", keychain)
            security("default-keychain", "-d", "user", "-s", keychain)
            return run_tests(sys.argv[1:])
        finally:
            # Restore both preferences even if one restoration command fails.
            try:
                security("default-keychain", "-d", "user", "-s", *original_default)
            finally:
                try:
                    security("list-keychains", "-d", "user", "-s", *original_search)
                finally:
                    if Path(keychain).exists():
                        security("delete-keychain", keychain)


if __name__ == "__main__":
    sys.exit(main())
