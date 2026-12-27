"""Print the developer directory that passed the pinned SwiftPM Metal probe."""

import glob
import os
import subprocess
import sys
import tempfile
from pathlib import Path


def log(message):
    print(message, file=sys.stderr)


def run(args, env):
    return subprocess.run(args, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


candidates = []
found = []
required_version = os.environ['FRITZ_CI_XCODE_VERSION']
required_build = os.environ['FRITZ_CI_XCODE_BUILD']
required = {f'Xcode {required_version}', f'Build version {required_build}'}
for xcode in sorted(glob.glob('/Applications/Xcode*.app')):
    developer = xcode + '/Contents/Developer'
    if not Path(developer).is_dir():
        continue
    env = dict(os.environ, DEVELOPER_DIR=developer)
    version = run(['xcodebuild', '-version'], env)
    found.append(f'{xcode}: {" ".join(version.stdout.splitlines())}')
    if version.returncode == 0 and required.issubset(version.stdout.splitlines()):
        candidates.append(developer)
if not candidates:
    raise SystemExit(
        f'CI requires Xcode {required_version} ({required_build}) from mise.toml. '
        f'Installed candidates: {", ".join(found) or "none"}.'
    )

# SwiftPM needs to build a package that processes Metal resources (Inferno).
# Resolving metal through xcrun also activates Xcode's optional Metal Toolchain.
with tempfile.TemporaryDirectory(prefix='fritz-xcode-probe-') as probe:
    package = Path(probe)
    target = package / 'Sources' / 'MetalProbe'
    target.mkdir(parents=True)
    (package / 'Package.swift').write_text(
        '// swift-tools-version: 6.3\n'
        'import PackageDescription\n'
        'let package = Package(name: "MetalProbe", targets: ['
        '.target(name: "MetalProbe", resources: [.process("Probe.metal")])])\n'
    )
    (target / 'Probe.swift').write_text('enum Probe {}\n')
    shader = target / 'Probe.metal'
    shader.write_text(
        '#include <metal_stdlib>\n'
        'using namespace metal;\n'
        'kernel void probe(device uint *value [[buffer(0)]]) { *value += 1; }\n'
    )
    for index, developer in enumerate(candidates):
        env = dict(os.environ, DEVELOPER_DIR=developer)
        sdk = run(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], env)
        if sdk.returncode:
            log(f'Skipping {developer}: {sdk.stdout.strip()}')
            continue
        metal_version = run(['xcrun', 'metal', '--version'], env)
        if metal_version.returncode:
            component = run(['xcodebuild', '-downloadComponent', 'MetalToolchain'], env)
            if component.returncode:
                log(f'Skipping {developer}: {component.stdout.strip()}')
                continue
        env['SDKROOT'] = sdk.stdout.strip()
        metal = run(['xcrun', '--sdk', 'macosx', 'metal', '-c', str(shader), '-o', str(package / 'Probe.air')], env)
        if metal.returncode:
            log(f'Skipping {developer}: {metal.stdout.strip()}')
            continue
        build = run(['swift', 'build', '--build-tests', '--package-path', probe,
                     '--scratch-path', str(package / f'build-{index}')], env)
        if build.returncode:
            log(f'Skipping {developer}: the SwiftPM Metal probe failed.\n'
                + '\n'.join(build.stdout.splitlines()[-12:]))
            continue
        log(f'Using Xcode {required_version} ({required_build}) at {developer} with {env["SDKROOT"]}')
        print(developer)
        break
    else:
        raise SystemExit(f'Xcode {required_version} ({required_build}) could not build the SwiftPM Metal probe.')
