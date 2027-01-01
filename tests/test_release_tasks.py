import base64
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
TOOL = Path(os.environ["MACOS_RELEASE_ROOT"])
sys.path.insert(0, str(TOOL))
import promotion as release


class PromotionTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        root = Path(self.directory.name)
        self.archive = root / "Fritz-1.2.3.dmg"
        self.archive.write_bytes(b"unchanged release archive")
        self.appcast = root / "appcast.xml"
        self.prefix = "https://example.com/updates"
        self.signature = base64.b64encode(bytes(range(64))).decode()
        self.write_appcast("beta")

    def write_appcast(self, channel):
        marker = f"<sparkle:channel>{channel}</sparkle:channel>" if channel else ""
        self.appcast.write_text(f"""<?xml version="1.0"?>
<rss xmlns:sparkle="{release.SPARKLE}"><channel>
<item><sparkle:version>9</sparkle:version><sparkle:shortVersionString>1.2.2</sparkle:shortVersionString></item>
<item>{marker}<sparkle:version>10</sparkle:version>
<sparkle:shortVersionString>1.2.3</sparkle:shortVersionString>
<enclosure url="{self.prefix}/Fritz-1.2.3.dmg" length="{self.archive.stat().st_size}"
 sparkle:edSignature="{self.signature}"/></item>
</channel></rss>""")

    def test_promotes_only_current_item_without_touching_archive(self):
        original_archive = self.archive.read_bytes()
        self.assertTrue(release.promote(self.appcast, self.archive, "1.2.3", "10", self.prefix, "Fritz"))
        self.assertEqual(self.archive.read_bytes(), original_archive)
        tree = ET.parse(self.appcast)
        items = tree.getroot().findall("./channel/item")
        self.assertEqual(len(items), 2)
        self.assertIsNone(items[1].find(f"{{{release.SPARKLE}}}channel"))
        self.assertEqual(items[1].find("enclosure").get(f"{{{release.SPARKLE}}}edSignature"),
                         self.signature)
        self.assertFalse(release.promote(self.appcast, self.archive, "1.2.3", "10", self.prefix, "Fritz"))

    def test_rejects_mismatched_archive_without_changing_feed(self):
        original_feed = self.appcast.read_bytes()
        self.archive.write_bytes(b"different length")
        with self.assertRaisesRegex(ValueError, "length"):
            release.promote(self.appcast, self.archive, "1.2.3", "10", self.prefix, "Fritz")
        self.assertEqual(self.appcast.read_bytes(), original_feed)

    def test_rejects_wrong_channel_without_changing_feed(self):
        self.write_appcast("staging")
        original_feed = self.appcast.read_bytes()
        with self.assertRaisesRegex(ValueError, "channel"):
            release.promote(self.appcast, self.archive, "1.2.3", "10", self.prefix, "Fritz")
        self.assertEqual(self.appcast.read_bytes(), original_feed)


class PrereleaseVersionTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="fritz prerelease ")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        scripts = self.root / "scripts"
        scripts.mkdir()
        shutil.copy2(ROOT / "scripts/build-cache.py", scripts)
        shutil.copy2(ROOT / "release.toml", self.root)
        # Use the real release tasks with mocked tools supplied on PATH.
        config = (ROOT / "mise.toml").read_text()
        (self.root / "mise.toml").write_text(
            f"[env]\nMACOS_RELEASE_ROOT = {json.dumps(str(self.root / 'bin'))}\n" + config[config.index("[vars]"):]
        )
        (self.root / "Cargo.toml").write_text('[package]\nversion = "0.1.1"\n')
        (self.root / "app").mkdir()
        (self.root / "app/project.yml").write_text('CURRENT_PROJECT_VERSION: 2\n')
        self.updates = self.root / "dist/updates"
        self.updates.mkdir(parents=True)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        (self.bin / "python3").symlink_to(sys.executable)
        self.environment = dict(os.environ, HOME=str(self.root), PATH=f"{self.bin}:{os.environ['PATH']}",
                                FRITZ_BUILD_ROOT=str(self.root / "cache"),
                                MISE_TRUSTED_CONFIG_PATHS=str(self.root),
                                FRITZ_SPARKLE_PUBLIC_ED_KEY="test-key",
                                MACOS_RELEASE_ROOT=str(self.bin))
        for key in ("FRITZ_VERSION", "FRITZ_BUILD_NUMBER", "FRITZ_DISTRIBUTION",
                    "FRITZ_BUILD_CACHE_ACTIVE", "FRITZ_RELEASE_CREDENTIALS_DIR", "FRITZ_CODE_SIGN_IDENTITY"):
            self.environment.pop(key, None)
        derived = subprocess.check_output(
            [sys.executable, str(scripts / "build-cache.py"), "--derived-data"],
            env=self.environment, text=True).strip()
        key_tool = Path(derived) / "SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys"
        self.key_tool = key_tool
        key_tool.parent.mkdir(parents=True)
        self.executable(key_tool, "import os\nprint(os.environ['FRITZ_SPARKLE_PUBLIC_ED_KEY'])\n")
        for name in ("generate_appcast", "sign_update"):
            self.executable(key_tool.with_name(name), "")
        self.executable(self.bin / "cargo", "")
        website = self.root / "website"
        (website / "node_modules").mkdir(parents=True)
        (website / "package-lock.json").write_text('{}')
        (website / "node_modules/.package-lock.json").write_text('{}')
        self.remote = self.root / "remote.xml"
        self.remote.write_text(self.feed(("0.1.2", "3", "beta")))
        self.executable(self.bin / "curl", """import os, pathlib, shutil, sys
if os.environ.get('CURL_FAILURE'):
    print('curl: timed out', file=sys.stderr)
    sys.exit(28)
if pathlib.Path('remote.xml').exists():
    shutil.copyfile('remote.xml', sys.argv[sys.argv.index('--output') + 1])
    print('200', end='')
else:
    print(os.environ.get('HTTP_STATUS', '404'), end='')
""")
        self.executable(self.bin / "codesign", "import sys\nprint('Authority=Developer ID Application: Test', file=sys.stderr)\n")
        self.executable(self.bin / "gh", """import json, os, sys
if sys.argv[1] == 'api':
    if sys.argv[-1] == 'repos/gabriel/fritz':
        print(json.dumps({'permissions': {'push': True}}))
    elif os.environ.get('GH_VERSION'):
        v = os.environ['GH_VERSION']
        print(json.dumps([[{'tag_name': 'v'+v, 'assets': [{'name': 'Fritz-'+v+'.source.json'}]}]]))
    else:
        print('[[]]')
else:
    print(json.dumps({'version': os.environ['GH_VERSION'], 'build': os.environ['GH_BUILD'], 'commit': 'a'*40}))
""")
        for name in ("xcrun", "npx"):
            self.executable(self.bin / name, "")
        self.executable(scripts / "build-app.sh", """import json, os, plistlib
from pathlib import Path
version, build = os.environ['FRITZ_VERSION'], os.environ['FRITZ_BUILD_NUMBER']
Path('built.json').write_text(json.dumps([version, build]))
app = 'Fritz Beta' if os.environ['CONFIGURATION'] == 'beta' else 'Fritz'
contents = Path('dist', app + '.app', 'Contents')
contents.mkdir(parents=True, exist_ok=True)
(contents / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString': version, 'CFBundleVersion': build}))
""")
        # Exercise the real mise task, CLI, preflight and selector, stopping at
        # the boundary where a distribution would need a signed app and network.
        self.executable(self.bin / "macos-release", f"""
import json, os, runpy, sys
from pathlib import Path
sys.path.insert(0, {str(TOOL)!r})
from rolling import RollingRelease
def archive(self, edition):
    version = json.loads(Path("built.json").read_text())[0]
    path = Path('dist/updates/Fritz-' + version + '.dmg')
    path.write_bytes(b'new archive')
    return path
def prepare(self, channel):
    feed = Path('dist/updates/appcast.xml')
    Path('prepared.json').write_text(json.dumps([channel, feed.read_text() if feed.exists() else None]))
RollingRelease.archive = archive
RollingRelease.notarize = lambda *args: None
RollingRelease.prepare = prepare
RollingRelease.publish = lambda self, channel, **_kwargs: Path('published').write_text(channel)
runpy.run_path({str(TOOL / "macos-release")!r}, run_name='__main__')
""")

    def executable(self, path, code):
        path.write_text(f"#!{sys.executable}\n" + code)
        path.chmod(0o755)

    def feed(self, *items):
        records = ''.join(f"<item><sparkle:version>{build}</sparkle:version>"
                          f"<sparkle:shortVersionString>{version}</sparkle:shortVersionString>"
                          + (f"<sparkle:channel>{channel}</sparkle:channel>" if channel else "") + "</item>"
                          for version, build, channel in items)
        return f'<rss xmlns:sparkle="{release.SPARKLE}"><channel>{records}</channel></rss>'

    def run_release(self, channel, **overrides):
        return subprocess.run(["mise", channel], cwd=self.root,
                              env=dict(self.environment, **overrides), capture_output=True, text=True,
                              timeout=30)

    def test_beta_runs_setup_only_when_required(self):
        setup_receipts = self.root / "setup-receipts"
        self.executable(self.root / "scripts/setup-worktree.sh", f"""from pathlib import Path
key_tool = Path({str(self.key_tool)!r})
key_tool.write_text({self.key_tool.read_text()!r})
key_tool.chmod(0o755)
with Path('setup-receipts').open('a') as receipts:
    receipts.write('setup\\n')
""")
        self.key_tool.unlink()
        for attempt in ("missing Sparkle", "Sparkle ready"):
            with self.subTest(attempt=attempt):
                result = self.run_release("beta")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((self.root / "published").read_text(), "beta")
                self.assertEqual(setup_receipts.read_text().splitlines(), ["setup"])

    def test_missing_sparkle_key_reports_recovery_before_building(self):
        self.executable(self.key_tool,
                        "print('ERROR: No existing signing key found!')\nraise SystemExit(1)\n")
        for channel in ("beta", "staging"):
            with self.subTest(channel=channel):
                result = self.run_release(channel)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("No existing signing key found!", result.stderr)
                self.assertIn("restore the existing Fritz signing key", result.stderr)
                self.assertIn("fritz", result.stderr)
                self.assertFalse((self.root / "built.json").exists())
                self.assertFalse((self.root / "published").exists())

    def test_credential_check_does_not_fetch_feed_build_or_publish(self):
        result = self.run_release("check-release-credentials", CURL_FAILURE="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.root / "built.json").exists())
        self.assertFalse((self.root / "published").exists())

    def test_next_version_across_local_and_published_channels(self):
        # A stale source version and mismatched appcast previously stopped staging.
        old = self.updates / "Fritz-0.1.1.dmg"
        old.write_bytes(b'immutable old archive')
        (self.updates / "appcast.xml").write_text(self.feed(("0.1.2", "3", "beta")))
        self.remote.write_text(self.feed(("0.1.4", "5", None), ("0.1.3", "4", "staging"),
                                         ("0.1.2", "3", None)))
        for channel, expected in (("staging", ["0.1.5-staging.1", "6"]),
                                  ("beta", ["0.1.5-beta.1", "7"]),
                                  ("beta", ["0.1.5-beta.2", "8"])):
            with self.subTest(channel=channel):
                result = self.run_release(channel)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads((self.root / "built.json").read_text()), expected)
                self.assertEqual((self.root / "published").read_text(), channel)
                prepared_channel, feed = json.loads((self.root / "prepared.json").read_text())
                self.assertEqual(prepared_channel, channel)
                items = ET.fromstring(feed).findall('./channel/item')
                self.assertEqual({i.findtext(f'{{{release.SPARKLE}}}version') for i in items}, {'3', '4', '5'})
                self.assertIsNone(next(i for i in items if i.findtext(
                    f'{{{release.SPARKLE}}}version') == '3').find(f'{{{release.SPARKLE}}}channel'))
                self.assertEqual(old.read_bytes(), b'immutable old archive')

        # GitHub-only releases also reserve their version and build number.
        result = self.run_release('beta', GH_VERSION='0.1.8-beta.9', GH_BUILD='9')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((self.root / 'built.json').read_text()), ['0.1.8-beta.10', '10'])

    def test_clean_checkout_and_first_publication(self):
        for remote, expected in ((True, ["0.1.3-beta.1", "4"]), (False, ["0.1.1-beta.1", "2"])):
            with self.subTest(remote=remote):
                if not remote:
                    self.remote.unlink()
                    shutil.rmtree(self.root / "dist")
                    self.updates.mkdir(parents=True)
                result = self.run_release("beta")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads((self.root / "built.json").read_text()), expected)

    def test_explicit_version_and_build_overrides(self):
        result = self.run_release("staging", FRITZ_VERSION="1.0.0", FRITZ_BUILD_NUMBER="20")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((self.root / "built.json").read_text()), ["1.0.0-staging.1", "20"])

    def test_higher_source_defaults_and_partial_overrides(self):
        (self.root / "Cargo.toml").write_text('[package]\nversion = "0.2.0"\n')
        (self.root / "app/project.yml").write_text('CURRENT_PROJECT_VERSION: 10\n')
        for overrides, expected in (({}, ["0.2.0-beta.1", "10"]),
                                    ({"FRITZ_VERSION": "0.3.0"}, ["0.3.0-beta.1", "11"]),
                                    ({"FRITZ_VERSION": "0.3.0", "FRITZ_BUILD_NUMBER": "20"}, ["0.3.0-beta.2", "20"])):
            with self.subTest(overrides=overrides):
                result = self.run_release("beta", **overrides)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads((self.root / "built.json").read_text()), expected)

    def test_promote_builds_the_latest_published_beta_base(self):
        self.remote.write_text(self.feed(("0.1.2-beta.3", "5", "beta"),
                                         ("0.1.2-staging.2", "6", "staging"),
                                         ("0.1.2-beta.2", "4", "beta"), ("0.1.1", "2", None)))
        for channel, expected, publication in (
            ("promote", ["0.1.2", "7"], "release"),
            ("beta", ["0.1.3-beta.1", "8"], "beta"),
        ):
            with self.subTest(channel=channel):
                result = self.run_release(channel)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads((self.root / "built.json").read_text()), expected)
                self.assertEqual((self.root / "published").read_text(), publication)
        result = self.run_release("promote")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("mise publish-release", result.stderr)
        self.assertEqual(json.loads((self.root / "built.json").read_text()), ["0.1.3-beta.1", "8"])

    def test_rejects_collisions_and_unreadable_feed_before_building(self):
        for overrides, error in (
            ({"FRITZ_VERSION": "0.1.2"}, "FRITZ_VERSION"),
            ({"FRITZ_BUILD_NUMBER": "3"}, "FRITZ_BUILD_NUMBER"),
            ({"CURL_FAILURE": "1"}, "curl"),
            ({"HTTP_STATUS": "503"}, "HTTP 503"),
            ({}, "appcast"),
        ):
            with self.subTest(overrides=overrides):
                if not overrides:
                    self.remote.write_text('invalid XML')
                elif "HTTP_STATUS" in overrides:
                    self.remote.unlink()
                result = self.run_release("staging", **overrides)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(error, result.stderr)
                self.assertFalse((self.root / "built.json").exists())
                self.assertFalse((self.root / "published").exists())


class PublicationTests(unittest.TestCase):
    def test_publishes_staged_version_and_retries_promotion_without_build_overrides(self):
        with tempfile.TemporaryDirectory(prefix="fritz publication ") as directory:
            root = Path(directory)
            scripts = root / "scripts"
            scripts.mkdir()
            shutil.copy2(ROOT / "scripts/build-cache.py", scripts)
            shutil.copy2(ROOT / "release.toml", root)
            (root / "Cargo.toml").write_text('[package]\nversion = "0.1.1"\n')
            (root / "app").mkdir()
            (root / "app/project.yml").write_text('CURRENT_PROJECT_VERSION: 2\n')
            contents = root / "dist/Fritz.app/Contents"
            contents.mkdir(parents=True)
            (contents / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleShortVersionString": "0.1.2", "CFBundleVersion": "3",
            }))
            updates = root / "dist/updates"
            updates.mkdir()
            archive = updates / "Fritz-0.1.2.dmg"
            archive.write_bytes(b"immutable notarized archive")
            archive.with_suffix('.source.json').write_text(json.dumps({
                'version': '0.1.2', 'build': '3', 'commit': 'a' * 40,
            }))
            (updates / "Fritz-0.1.1.dmg").write_bytes(b"previous release")
            signature = base64.b64encode(bytes(range(64))).decode()
            appcast = updates / "appcast.xml"
            appcast.write_text(f"""<rss xmlns:sparkle="{release.SPARKLE}"><channel><item>
<sparkle:channel>beta</sparkle:channel><sparkle:version>3</sparkle:version>
<sparkle:shortVersionString>0.1.2</sparkle:shortVersionString>
<enclosure url="https://getfritz.app/updates/Fritz-0.1.2.dmg"
 length="{archive.stat().st_size}" sparkle:edSignature="{signature}"/>
</item></channel></rss>""")
            website = root / "website"
            (website / "node_modules").mkdir(parents=True)
            (website / "wrangler.jsonc").write_text(json.dumps({
                "routes": [{"pattern": "getfritz.app"}],
            }))
            (website / "package-lock.json").write_text('{}')
            (website / "node_modules/.package-lock.json").write_text('{}')
            bin_dir = root / "bin"
            bin_dir.mkdir()
            environment = dict(os.environ, HOME=str(root), PATH=f"{bin_dir}:{os.environ['PATH']}",
                               FRITZ_BUILD_ROOT=str(root / "cache"),
                               FRITZ_RELEASE_BASE_URL="https://getfritz.app",
                               FRITZ_UPDATE_DOWNLOAD_URL_PREFIX="https://getfritz.app/updates",
                               FRITZ_SPARKLE_FEED_URL="https://getfritz.app/appcast.xml")
            for name in ("FRITZ_VERSION", "FRITZ_BUILD_NUMBER", "FRITZ_RELEASE_CREDENTIALS_DIR", "FRITZ_CODE_SIGN_IDENTITY"):
                environment.pop(name, None)
            derived = subprocess.check_output(
                [sys.executable, str(scripts / "build-cache.py"), "--derived-data"],
                env=environment, text=True).strip()
            environment.update(FRITZ_DERIVED_DATA=derived, FRITZ_SPARKLE_PUBLIC_ED_KEY="test-key")
            sign_update = Path(derived) / "SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
            sign_update.parent.mkdir(parents=True)

            def executable(path, code):
                path.write_text(f"#!{sys.executable}\n" + code)
                path.chmod(0o755)

            executable(sign_update.with_name("generate_keys"), "print('test-key')\n")
            executable(sign_update, f"import sys\nif '--verify' not in sys.argv: print({signature!r})\n")
            for name in ("xcrun", "codesign", "hdiutil"):
                executable(bin_dir / name, "")
            uploaded = root / "uploaded.xml"
            commands = root / "uploads.jsonl"
            executable(bin_dir / "npx", f"""import json, pathlib, shutil, sys
with open({str(commands)!r}, 'a') as output:
    output.write(json.dumps(sys.argv[1:]) + '\\n')
if 'get' in sys.argv:
    target = next(arg.removeprefix('--file=') for arg in sys.argv if arg.startswith('--file='))
    image = pathlib.Path(next(arg for arg in sys.argv if arg.endswith('.dmg') and not arg.startswith('--'))).name
    shutil.copyfile(pathlib.Path('../dist/updates') / image, target)
if 'fritz-updates/appcast.xml' in sys.argv:
    source = next(arg.removeprefix('--file=') for arg in sys.argv if arg.startswith('--file='))
    shutil.copyfile(source, {str(uploaded)!r})
""")
            executable(bin_dir / "curl", f"""import pathlib, shutil, sys
if '--output' in sys.argv:
    source = pathlib.Path({str(uploaded)!r})
    if source.exists():
        shutil.copyfile(source, sys.argv[sys.argv.index('--output') + 1])
        print('200')
    else:
        print('404')
else:
    image = pathlib.Path(sys.argv[-1]).name
    shutil.copyfile(pathlib.Path('dist/updates') / image, sys.argv[sys.argv.index('-o') + 1])
    print(sys.argv[-1])
""")
            cli = [sys.executable, str(TOOL / "macos-release")]
            # Exercise individual recovery operations without repeating R2 uploads.
            def operation(code):
                return [sys.executable, "-c", f"""
import sys
sys.path.insert(0, {str(TOOL)!r})
from rolling import RollingRelease, staged, UPDATES
from project import Project
workflow = RollingRelease(Project.load())
{code}
"""]
            helper = operation("""
channel = sys.argv[1]
version, build = staged(workflow.project.app, channel)
image = UPDATES / f'Fritz-{version}.dmg'
workflow.publish_github(channel, version, build, image, *workflow.github_assets(channel, version, build, image))
""")
            github_state = root / 'github.json'
            executable(bin_dir / "gh", r'''import hashlib, json, os, pathlib, sys
args = sys.argv[1:]
path = pathlib.Path('github.json')
state = json.loads(path.read_text()) if path.exists() else None
failure = pathlib.Path('gh-failure')
if failure.exists():
    message, _, remaining = failure.read_text().partition('\n')
    if remaining:
        failure.write_text(remaining)
    else:
        failure.unlink()
    raise SystemExit(message)
if args[0] == 'api':
    if args[1] == 'repos/gabriel/fritz':
        print(json.dumps({'permissions': {'push': True}}))
    elif args[1].startswith(('repos/gabriel/fritz/git/ref/tags/', 'repos/gabriel/fritz/commits/')):
        if state and not state['isDraft']:
            print(json.dumps({'sha': state['targetCommitish']}))
        else:
            if '/commits/' in args[1]:
                print(f'No commit found for SHA: {args[1].split("/")[-1]} (HTTP 422)', file=sys.stderr)
            else:
                print('Not Found (HTTP 404)', file=sys.stderr)
            sys.exit(1)
    else:
        raise SystemExit(f'unexpected GitHub API request: {args}')
elif args[:2] == ['release', 'view']:
    if state:
        print(json.dumps(state))
    else:
        print('release not found', file=sys.stderr)
        sys.exit(1)
elif args[:2] == ['release', 'create']:
    state = {'tagName': args[2], 'targetCommitish': args[args.index('--target') + 1],
             'isDraft': True, 'isPrerelease': '--prerelease=true' in args, 'assets': []}
elif args[:2] == ['release', 'upload']:
    if os.environ.get('GH_UPLOAD_FAILURE') == 'before':
        raise SystemExit('upload interrupted')
    for filename in args[3:args.index('--repo')]:
        file = pathlib.Path(filename)
        state['assets'].append({'name': file.name,
            'digest': 'sha256:' + hashlib.sha256(file.read_bytes()).hexdigest()})
    state['uploadCount'] = state.get('uploadCount', 0) + 1
elif args[:2] == ['release', 'edit']:
    state.update(isDraft=False, isPrerelease='--prerelease=true' in args,
                 latest='--latest=true' in args)
else:
    raise SystemExit(f'unexpected gh command: {args}')
if state:
    path.write_text(json.dumps(state))
if args[:2] == ['release', 'upload'] and os.environ.get('GH_UPLOAD_FAILURE') == 'after':
    raise SystemExit('HTTP 502: Bad Gateway')
''')
            failure = root / 'gh-failure'
            original_archive = archive.read_bytes()
            for invocation in ("publish-staging", "publish-beta", "promote", "retry-promote"):
                with self.subTest(invocation=invocation):
                    commands.unlink(missing_ok=True)
                    uploaded.unlink(missing_ok=True)
                    if invocation.startswith("publish-"):
                        channel = invocation.removeprefix("publish-")
                        tree = ET.parse(appcast)
                        tree.getroot().find(f'./channel/item/{{{release.SPARKLE}}}channel').text = channel
                        tree.write(appcast)
                        args = [*cli, "publish", channel]
                    else:
                        args = operation('workflow.promote_legacy("0.1.2", 3)')
                    env = environment
                    if invocation == 'publish-beta':
                        # An interrupted first upload leaves a draft; the real retry resumes it.
                        result = subprocess.run([*helper, 'beta'],
                            cwd=root, env=dict(environment, GH_UPLOAD_FAILURE='before'), capture_output=True, text=True)
                        self.assertIn('upload interrupted', result.stderr)
                        self.assertTrue(json.loads(github_state.read_text())['isDraft'])
                        # The access check fails once, then GitHub accepts the upload but loses the reply.
                        failure.write_text('gh: No server is currently available (HTTP 503)')
                        env = dict(environment, GH_UPLOAD_FAILURE='after')
                    result = subprocess.run(args, cwd=root, env=env,
                                            capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    channel = invocation.removeprefix("publish-") if invocation.startswith("publish-") else "release"
                    self.assertIn(f"Published Fritz 0.1.2 (3) {channel} update.", result.stdout)
                    item = ET.parse(uploaded).getroot().find('./channel/item')
                    self.assertEqual(item.findtext(f'{{{release.SPARKLE}}}channel') or 'release', channel)
                    self.assertEqual(item.find('enclosure').get(f'{{{release.SPARKLE}}}edSignature'), signature)
                    operations = [json.loads(line) for line in commands.read_text().splitlines()]
                    dmgs = [args for args in operations if "put" in args and "fritz-updates/updates/Fritz-0.1.2.dmg" in args]
                    self.assertEqual(len(dmgs), 1 if channel != "release" else 0)
                    self.assertEqual(archive.read_bytes(), original_archive)
                    if channel == 'staging':
                        self.assertFalse(github_state.exists())
                    else:
                        self.assertTrue(github_state.exists(), 'Beta/Release must create a GitHub Release')
                        github = json.loads(github_state.read_text())
                        self.assertEqual(github['tagName'], 'v0.1.2')
                        self.assertEqual(github['targetCommitish'], 'a' * 40)
                        self.assertFalse(github['isDraft'])
                        self.assertEqual(github['isPrerelease'], channel == 'beta')
                        self.assertEqual(github['latest'], channel == 'release')
                        self.assertEqual(github['uploadCount'], 1)
                        self.assertEqual({a['name'] for a in github['assets']},
                                         {'Fritz-0.1.2.dmg', 'SHA256SUMS.txt', 'Fritz-0.1.2.source.json'})
            # Retrying Beta cannot demote the same artifact after promotion.
            result = subprocess.run([*helper, 'beta'], cwd=root, env=environment,
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(json.loads(github_state.read_text())['isPrerelease'])
            immutable_release = github_state.read_bytes()
            archive.write_bytes(b'different notarized bytes')
            result = subprocess.run([*helper, 'release'], cwd=root, env=environment,
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('refusing to overwrite', result.stderr)
            self.assertEqual(github_state.read_bytes(), immutable_release)
            archive.write_bytes(original_archive)
            # A persistent outage and a single auth failure must both stop before feed publication.
            commands.unlink()
            for message, attempts, diagnostic in (
                ('authentication failed (HTTP 403)', 1, 'HTTP 403'),
                ('service unavailable (HTTP 503)', 4, 'mise publish-release'),
            ):
                with self.subTest(message=message):
                    failure.write_text((message + '\n') * attempts)
                    result = subprocess.run([*cli, 'publish', 'release'], cwd=root,
                                            env=environment, capture_output=True, text=True, timeout=30)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(diagnostic, result.stderr)
                    self.assertFalse(failure.exists())
                    self.assertFalse(commands.exists())

            # Replacing the staged app must not let an unrelated artifact publish.
            (contents / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleShortVersionString": "0.1.2", "CFBundleVersion": "4",
            }))
            commands.unlink(missing_ok=True)
            result = subprocess.run([*cli, "publish", "release"], cwd=root,
                                    env=environment, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("appcast build number is '3', expected '4'", result.stderr)
            self.assertFalse(commands.exists())

            # A suffixed Beta and its stable successor use distinct archives and tags.
            for version, build, channel in (("0.1.3-beta.2", "5", "beta"), ("0.1.3", "6", "release")):
                with self.subTest(version=version):
                    github_state.unlink()
                    commands.unlink(missing_ok=True)
                    (contents / "Info.plist").write_bytes(plistlib.dumps({
                        "CFBundleShortVersionString": version, "CFBundleVersion": build,
                    }))
                    fresh_archive = updates / f"Fritz-{version}.dmg"
                    fresh_archive.write_bytes(original_archive)
                    fresh_archive.with_suffix(".source.json").write_text(json.dumps({
                        "version": version, "build": build, "commit": "a" * 40,
                    }))
                    if channel == "beta":
                        standalone = root / "dist/standalone" / f"Fritz-Beta-{version}.dmg"
                        standalone.parent.mkdir()
                        standalone.write_bytes(b"standalone beta")
                        shutil.copyfile(fresh_archive.with_suffix(".source.json"), standalone.with_suffix(".source.json"))
                    appcast.write_text(f"""<rss xmlns:sparkle="{release.SPARKLE}"><channel><item>
<sparkle:channel>{channel}</sparkle:channel><sparkle:version>{build}</sparkle:version>
<sparkle:shortVersionString>{version}</sparkle:shortVersionString>
<enclosure url="https://getfritz.app/updates/{fresh_archive.name}"
 length="{fresh_archive.stat().st_size}" sparkle:edSignature="{signature}"/>
</item></channel></rss>""")
                    result = subprocess.run([*cli, "publish", channel], cwd=root,
                                            env=environment, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    operations = [json.loads(line) for line in commands.read_text().splitlines()]
                    self.assertTrue(any(f"fritz-updates/updates/{fresh_archive.name}" in args
                                        for args in operations))
                    github = json.loads(github_state.read_text())
                    self.assertEqual(github["tagName"], f"v{version}")
                    self.assertEqual(github["isPrerelease"], channel == "beta")
                    self.assertEqual(github["latest"], channel == "release")
                    installers = {asset["name"] for asset in github["assets"] if asset["name"].endswith(".dmg")}
                    expected = {fresh_archive.name}
                    if channel == "beta":
                        expected.add(standalone.name)
                    self.assertEqual(installers, expected)


if __name__ == "__main__":
    unittest.main()
