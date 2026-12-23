#!/usr/bin/env python3
"""Publish the prepared Fritz DMG to GitHub, preserving immutable assets on retry."""

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import time


REPOSITORY = "gabriel/fritz"
VERSION_PATTERN = r"[0-9]+\.[0-9]+\.[0-9]+(?:-beta\.[1-9][0-9]*)?"


class GitHubUnavailable(RuntimeError):
    """GitHub returned a transient server error, possibly after applying a write."""


def retry_github(action, *args):
    for delay in (1, 2, 4):
        try:
            return action(*args)
        except GitHubUnavailable as error:
            print(f"{error}\nRetrying in {delay}s.", file=sys.stderr)
            time.sleep(delay)
    return action(*args)


def gh(*args, missing=None):
    result = subprocess.run(["gh", *args], text=True, capture_output=True)
    if not result.returncode:
        return result.stdout
    message = result.stderr.strip()
    if missing and re.search(missing, message):
        return None
    operation = " ".join(args[:2])
    if re.search(r"\bHTTP (?:500|502|503|504)\b", message):
        raise GitHubUnavailable(f"gh {operation} failed: {message}")
    raise RuntimeError(f"gh {operation} failed: {message or result.returncode}")


def api(path):
    data = gh("api", f"repos/{REPOSITORY}/{path}".rstrip("/"), missing=r"\(HTTP 404\)")
    return json.loads(data) if data is not None else None


def check_access():
    repository = api("")
    if not repository or not repository.get("permissions", {}).get("push"):
        raise RuntimeError(f"GitHub publication requires write access to {REPOSITORY}; run gh auth login.")


def find_release(tag):
    data = gh("release", "view", tag, "--repo", REPOSITORY,
              "--json", "isDraft,isPrerelease,targetCommitish,assets", missing=r"^release not found$")
    return json.loads(data) if data is not None else None


def file_digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def publish(channel):
    with Path("dist/Fritz.app/Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    if not re.fullmatch(VERSION_PATTERN, version) or not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("The staged app needs a semantic version and a positive build number.")
    if channel == "release" and "-" in version:
        raise ValueError("Promote the Beta to a numeric Release version before publishing it as stable.")
    archive = Path(f"dist/updates/Fritz-{version}.dmg")
    source = json.loads(archive.with_suffix(".source.json").read_text())
    if source["version"] != version or source["build"] != build:
        raise ValueError("Release source metadata does not match the staged app; rebuild the archive.")
    commit = source["commit"]
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Release source metadata needs a full Git commit SHA.")
    tag = f"v{version}"
    # Missing Git refs return 404. Looking up a missing tag as a commit returns 422.
    tagged = api(f"git/ref/tags/{tag}")
    if tagged:
        resolved = api(f"commits/tags/{tag}")
        if not resolved:
            raise ValueError(f"Could not resolve GitHub tag {tag} to a commit.")
        if resolved["sha"] != commit:
            raise ValueError(f"GitHub tag {tag} points to a different source commit.")
    release = find_release(tag)
    if release and release["isDraft"] and not tagged and release["targetCommitish"] != commit:
        raise ValueError(f"GitHub draft {tag} targets a different source commit.")
    installers = [archive]
    if channel == "beta" and "-beta." in version:
        standalone = Path(f"dist/standalone/Fritz-Beta-{version}.dmg")
        if json.loads(standalone.with_suffix(".source.json").read_text()) != source:
            raise ValueError("The standalone Beta must match the update build and source commit.")
        subprocess.run(["codesign", "--verify", "--strict", str(standalone)], check=True)
        subprocess.run(["xcrun", "stapler", "validate", str(standalone)], check=True)
        installers.append(standalone)
    with tempfile.TemporaryDirectory(prefix="fritz-github-release-") as directory:
        checksum = Path(directory) / "SHA256SUMS.txt"
        checksum.write_text("".join(f"{file_digest(file)}  {file.name}\n" for file in installers))
        files = [*installers, checksum, archive.with_suffix(".source.json")]
        existing = {asset["name"]: asset for asset in release["assets"]} if release else {}
        for file in files:
            if file.name in existing:
                expected = "sha256:" + file_digest(file)
                if existing[file.name].get("digest") != expected:
                    raise ValueError(f"GitHub asset {file.name} differs from the prepared artifact; refusing to overwrite it.")
        if not release:
            notes = Path(directory) / "notes.md"
            beta_note = ("Choose `Fritz-Beta-` to install Fritz Beta alongside Fritz. "
                         "Download new standalone builds here. The regular installer updates Fritz in place.\n\n"
                         if len(installers) > 1 else "")
            notes.write_text(
                f"Fritz {version} (build {build}). Source: `{commit}`.\n\n"
                f"{beta_note}Download the Developer ID signed, notarized DMG and drag the app to Applications. "
                "Requires macOS 15 or later on Apple silicon. Model weights download separately on request.\n\n"
                "`SHA256SUMS.txt` contains the installer checksums.\n")
            gh("release", "create", tag, "--repo", REPOSITORY, "--draft", "--target", commit,
               "--title", f"Fritz {version}", "--notes-file", str(notes),
               f"--prerelease={'true' if channel == 'beta' else 'false'}")
        missing = [str(file) for file in files if file.name not in existing]
        if missing:
            gh("release", "upload", tag, *missing, "--repo", REPOSITORY)
        verified = find_release(tag)
        if not verified:
            raise ValueError(f"Could not find GitHub release {tag} after upload; retry publication.")
        uploaded = {asset['name']: asset for asset in verified['assets']}
        for file in files:
            if uploaded.get(file.name, {}).get('digest') != 'sha256:' + file_digest(file):
                raise ValueError(f"GitHub upload verification failed for {file.name}; retry publication.")
        # Only a draft or a Beta being promoted still needs an edit.
        if not verified["isDraft"] and (channel == "beta" or not verified["isPrerelease"]):
            print(f"GitHub {tag} is already published; verified its assets.")
            return
        gh("release", "edit", tag, "--repo", REPOSITORY, "--draft=false",
           f"--prerelease={'true' if channel == 'beta' else 'false'}",
           f"--latest={'false' if channel == 'beta' else 'true'}")
    print(f"Published GitHub {channel}: https://github.com/{REPOSITORY}/releases/tag/{tag}")


def inventory():
    pages = json.loads(retry_github(gh, "api", "--paginate", "--slurp",
                                    f"repos/{REPOSITORY}/releases?per_page=100"))
    records = []
    for page in pages:
        for release in page:
            tag = release['tag_name']
            if not re.fullmatch(f'v{VERSION_PATTERN}', tag):
                continue
            filename = f"Fritz-{tag[1:]}.source.json"
            if not any(asset['name'] == filename for asset in release['assets']):
                raise ValueError(f"GitHub {tag} has no {filename}; finish or reconcile that release before building another Beta.")
            source = json.loads(retry_github(gh, 'release', 'download', tag, '--repo', REPOSITORY,
                                             '--pattern', filename, '--output', '-'))
            if source['version'] != tag[1:]:
                raise ValueError(f"GitHub {tag} source metadata has a different version.")
            records.append(source)
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("channel", choices=["beta", "release"])
    parser.add_argument("--check", action="store_true", help="Check GitHub access before building or publishing.")
    parser.add_argument("--inventory", type=Path, help="Save published GitHub versions/builds for version selection.")
    args = parser.parse_args()
    try:
        retry_github(check_access)
        if args.inventory:
            args.inventory.write_text(json.dumps(inventory()) + '\n')
        elif not args.check:
            # A failed response can hide a successful write. Recheck the tag,
            # draft and asset digests before issuing any more writes.
            retry_github(publish, args.channel)
    except GitHubUnavailable as error:
        if args.inventory:
            raise
        raise RuntimeError(
            f"{error}\n"
            f"Keep dist/ intact. If no newer update has gone live, retry with mise publish-{args.channel} "
            "from this checkout when GitHub is available."
        ) from error


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"GitHub release publication failed: {error}")
