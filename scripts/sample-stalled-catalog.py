"""Capture only our own XCTest main thread if the pinned gallery hangs on CI."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import threading
import time


def gallery_pid(root_pid):
    # Scope to descendants of this exact invocation and its checkout's bundle.
    processes = subprocess.check_output(["ps", "-axww", "-o", "pid=,ppid=,comm="], text=True)
    tree = {}
    for line in processes.splitlines():
        fields = line.split(None, 2)
        if len(fields) == 3:
            tree[int(fields[0])] = int(fields[1]), fields[2]
    for pid, (parent, command) in tree.items():
        if Path(command).name != "xctest":
            continue
        while parent in tree and parent > 1:
            if parent == root_pid:
                args = subprocess.run(["ps", "-ww", "-p", str(pid), "-o", "command="],
                                      capture_output=True, text=True).stdout
                if os.environ["FRITZ_COMPONENT_SWIFT_BUILD"] + "/" in args and "/CatalogTests.xctest" in args:
                    return pid
                break
            parent = tree[parent][0]
    return None


def diagnose(process):
    while process.poll() is None:
        pid = gallery_pid(process.pid)
        if pid is None:
            time.sleep(1)
            continue
        print(f"Tracking this run's gallery XCTest ({pid})", flush=True)
        time.sleep(19)
        if process.poll() is not None or gallery_pid(process.pid) != pid:
            return
        with tempfile.TemporaryDirectory() as work:
            out = Path(work) / "own-test-sample.txt"
            result = subprocess.run(["/usr/bin/sample", str(pid), "1", "10", "-file", str(out)],
                                    capture_output=True, text=True, timeout=12)
            if not out.exists():
                print(f"Could not sample the gallery process ({result.returncode})", result.stderr[:240], flush=True)
                return
            lines = out.read_text(errors="replace").partition("Call graph:")[2].splitlines()
            # Exclude other threads, binary images and paths. We need only the blocking frames.
            for index, line in enumerate(lines[:175]):
                if index > 2 and ("Thread_" in line or "Binary Images:" in line):
                    break
                print("Gallery main thread", line[:410], flush=True)
        return


with subprocess.Popen(sys.argv[1:]) as tests:
    probe = threading.Thread(target=diagnose, args=(tests,), daemon=True)
    probe.start()
    sys.exit(tests.wait())
