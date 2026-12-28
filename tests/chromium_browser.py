"""Run the shared Browser Use fixtures using the CI build's Chromium distribution."""
from http.server import ThreadingHTTPServer
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import threading

from coding_provider import CodingProvider


def main():
    dist = Path(__file__).resolve().parents[1] / "dist"
    staged = dist / "FritzCrDebug.app" / "Contents"
    with tempfile.TemporaryDirectory(dir=dist) as directory, ThreadingHTTPServer(("127.0.0.1", 0), CodingProvider) as server:
        # CEF finds helpers relative to the main executable and by its basename.
        contents = Path(directory) / "FritzCrDebug.app" / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Frameworks").symlink_to(staged / "Frameworks")
        (contents / "Resources").symlink_to(staged / "Resources")
        info = plistlib.loads((staged / "Info.plist").read_bytes())
        info["CFBundleIdentifier"] += ".BrowserTests"
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        executable = contents / "MacOS" / info["CFBundleExecutable"]
        shutil.copy2(dist / "chromium-browser-tests", executable)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            subprocess.run([executable, directory, f"http://127.0.0.1:{server.server_port}/browser-fixture"],
                           check=True, timeout=90)
        finally:
            server.shutdown()


if __name__ == "__main__":
    main()
