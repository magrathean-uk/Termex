#!/usr/bin/env bash
# Run under run-job. The hostload slot covers both daemons and all test work.
set -euo pipefail

if [[ "${1:-}" == "--help" ]]; then
  cat <<'USAGE'
Usage: run-job --timeout 2400 OUTDIR -- scripts/check_ssh_peer.sh [--app]

Creates two loopback-only OpenSSH servers and disposable keys under TMPDIR,
runs the SSHCore client and SFTP peer checks, and removes the fixture. The
target accepts only the hybrid post-quantum key exchange, which needs OpenSSH
9.9 or later, and the jump host only the classical one. The injected
shared-transport timeout test is run as a separate lane. --app runs the
saved-profile resolver and known-host validation on a clean simulator.

The simulator is an iPhone 17 Pro on the newest installed iOS runtime. Set
TERMEX_PEER_SIM_RUNTIME or TERMEX_PEER_SIM_DEVICE_TYPE to a simctl identifier
to choose another one.
USAGE
  exit 0
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1090
source "${TERMEX_BUILD_ENV:-$HOME/dev/machine/bin/build-env.sh}"
export BOLYKI_JOB_SIZE=medium
if [[ "${1:-}" != "--in-slot" && "${1:-}" != "--app-in-slot" ]]; then
  case "${1:-}" in
    --app) mode=--app-in-slot ;;
    "") mode=--in-slot ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
  exec hostload run --pool xcode --size medium --label termex-disposable-openssh --wait 1800 --timeout 2100 -- "$0" "$mode"
fi

cd "$root"
python3 - "${1:-}" <<'PY'
import getpass
import json
import os
import pathlib
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def choose_port():
    with socket.socket() as listener:
        listener.bind(('127.0.0.1', 0))
        return listener.getsockname()[1]


def interrupt(signum, frame):
    raise KeyboardInterrupt


def newest_ios_runtime():
    listing = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'runtimes', '--json'], text=True))
    runtimes = [item for item in listing['runtimes']
                if item.get('isAvailable') and '.SimRuntime.iOS-' in item['identifier']]
    if not runtimes:
        raise RuntimeError('No iOS simulator runtime is installed')
    return max(runtimes, key=lambda item: [int(part) for part in item['version'].split('.')])['identifier']


def run_tests(command, expected, env, timeout, marker=None):
    result = subprocess.run(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=timeout)
    print(result.stdout, end='', flush=True)
    if result.returncode:
        raise subprocess.CalledProcessError(result.returncode, command)
    for name in expected:
        if not re.search(r'Test Case .*' + re.escape(name) + r'.* passed ', result.stdout):
            raise RuntimeError(f'Required test did not pass: {name}')
    if re.search(r'Test Case .* skipped ', result.stdout):
        raise RuntimeError('A required peer test was skipped')
    if marker and marker not in result.stdout:
        raise RuntimeError(f'Required fixture witness missing: {marker}')


signal.signal(signal.SIGTERM, interrupt)
signal.signal(signal.SIGINT, interrupt)
with tempfile.TemporaryDirectory(prefix='termex-openssh-', dir=os.environ['TMPDIR']) as temporary:
    root = pathlib.Path(temporary)
    os.chmod(root, 0o700)
    for name in ('client', 'agent', 'jump', 'target'):
        run('/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', str(root / name), stdout=subprocess.DEVNULL)
    user = getpass.getuser()
    ports = {'jump': choose_port(), 'target': choose_port()}
    key_exchanges = {'jump': 'curve25519-sha256', 'target': 'mlkem768x25519-sha256'}
    while ports['jump'] == ports['target']:
        ports['target'] = choose_port()
    processes = []
    try:
        for name in ('jump', 'target'):
            config = root / (name + '.conf')
            config.write_text(
                f'ListenAddress 127.0.0.1\nPort {ports[name]}\n'
                f'HostKey {root / name}\nPidFile {root / (name + ".pid")}\n'
                f'AuthorizedKeysFile {root / "client.pub"}\n'
                f'StrictModes no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n'
                f'UsePAM no\nAllowUsers {user}\nAllowAgentForwarding yes\n'
                'AllowTcpForwarding yes\nSubsystem sftp internal-sftp\n'
                # Each daemon allows one key exchange, so the client has to be able to do both.
                f'KexAlgorithms {key_exchanges[name]}\n'
            )
            output = open(root / (name + '.log'), 'wb')
            process = subprocess.Popen(['/usr/sbin/sshd', '-D', '-e', '-f', str(config)],
                                       stdout=subprocess.DEVNULL, stderr=output, start_new_session=True)
            output.close()
            processes.append((name, process))
        for name, process in processes:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                if process.poll() is not None:
                    raise RuntimeError(f'{name} sshd exited {process.returncode}')
                with socket.socket() as connection:
                    if connection.connect_ex(('127.0.0.1', ports[name])) == 0:
                        break
                time.sleep(0.05)
            else:
                raise RuntimeError(f'{name} sshd did not listen')
            run('/usr/bin/ssh', '-q', '-F', '/dev/null', '-o', 'BatchMode=yes',
                '-o', 'IdentitiesOnly=yes', '-o', 'ConnectTimeout=5',
                '-o', 'StrictHostKeyChecking=accept-new', '-o', f'UserKnownHostsFile={root / "known_hosts"}',
                '-i', str(root / 'client'), '-p', str(ports[name]), f'{user}@127.0.0.1', 'true',
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=8)
        version = subprocess.run(['/usr/bin/ssh', '-V'], capture_output=True, text=True, check=True)
        print(version.stderr.strip(), flush=True)
        fingerprints = {}
        for name in ('jump', 'target'):
            fingerprint = subprocess.check_output(['/usr/bin/ssh-keygen', '-lf', str(root / (name + '.pub'))], text=True).split()[1]
            fingerprints[name] = fingerprint
            print(f'{name} port={ports[name]} fingerprint={fingerprint}', flush=True)
        env = os.environ.copy()
        env.update({
            'TERMEX_PEER_REQUIRED': '1', 'TERMEX_PEER_DIRECTORY': str(root),
            'TERMEX_PEER_USER': user, 'TERMEX_PEER_JUMP_PORT': str(ports['jump']),
            'TERMEX_PEER_TARGET_PORT': str(ports['target']),
            'TERMEX_UI_TEST_LIVE_HOST': '127.0.0.1', 'TERMEX_UI_TEST_LIVE_PORT': str(ports['target']),
            'TERMEX_UI_TEST_LIVE_USERNAME': user, 'TERMEX_UI_TEST_KEY_TEXT': (root / 'client').read_text(),
        })
        if sys.argv[1] == '--app-in-slot':
            # Only the installed simulator app needs the disposable key in this mode.
            env.pop('TERMEX_UI_TEST_KEY_TEXT', None)
            run('hostload', 'admit', '--pool', 'sim', '--wait', '1200', timeout=1250)
            runtime = env.get('TERMEX_PEER_SIM_RUNTIME') or newest_ios_runtime()
            device_type = (env.get('TERMEX_PEER_SIM_DEVICE_TYPE')
                           or 'com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro')
            print(f'Simulator: {device_type} on {runtime}', flush=True)
            sim = subprocess.check_output([
                'xcrun', 'simctl', 'create', 'termex-saved-route-peer', device_type, runtime
            ], text=True).strip()
            try:
                derived = env.get('TERMEX_XCODE_DERIVED_DATA_PATH') or str(
                    pathlib.Path(env['CLEAN_DEV_BUILDS']) / 'termex-saved-route-derived'
                )
                common = ['-project', 'Termex.xcodeproj', '-scheme', 'Termex (Dev)',
                          '-destination', f'platform=iOS Simulator,id={sim}', '-jobs', '4',
                          '-parallel-testing-enabled', 'NO', '-derivedDataPath', derived,
                          '-clonedSourcePackagesDirPath', env['SWIFTPM_SHARED_CACHE']]
                run('xcodebuild', *common, 'build-for-testing', env=env, timeout=1200)
                run('xcrun', 'simctl', 'boot', sim, timeout=30)
                run('xcrun', 'simctl', 'bootstatus', sim, '-b', timeout=180)
                app = pathlib.Path(derived) / 'Build/Products/Debug-iphonesimulator/Termex.app'
                run('xcrun', 'simctl', 'install', sim, str(app), timeout=60)
                container = pathlib.Path(subprocess.check_output(
                    ['xcrun', 'simctl', 'get_app_container', sim, 'com.magrathean.TermexApp', 'data'],
                    text=True, timeout=30).strip())
                fixture = container / 'tmp/termex-saved-route-peer.json'
                fixture.parent.mkdir(parents=True, exist_ok=True)
                fixture.unlink(missing_ok=True)
                fixture_fd = os.open(fixture, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                with os.fdopen(fixture_fd, 'w') as fixture_file:
                  fixture_file.write(json.dumps({
                    'username': user, 'jumpPort': ports['jump'], 'targetPort': ports['target'],
                    # KnownHostsStore persists SHA-256 in padded Base64.
                    'jumpFingerprint': fingerprints['jump'] + '=',
                    'targetFingerprint': fingerprints['target'] + '=',
                    'clientKey': (root / 'client').read_text()
                  }))
                try:
                    run_tests(['xcodebuild', *common,
                               '-only-testing:TermexTests/SavedSSHOpenSSHPeerTests',
                               '-only-testing:TermexTests/ConnectionResolverAgentForwardingTests',
                               '-only-testing:TermexTests/IntegrityVerifierTests', 'test-without-building'],
                              ['testSavedRoutesConnectToDisposableOpenSSHPeers',
                               'testWildcardHostnameDoesNotTurnDisplayNamesIntoSavedAliases',
                               'testFilenameEscapesDoNotChangeTheDigest',
                               'testFailedOrMalformedHashCommandHasNoDigest'], env, 900,
                              marker='TERMEX_SAVED_ROUTES_OPENSSH_PASSED')
                finally:
                    fixture.unlink(missing_ok=True)
            finally:
                subprocess.run(['xcrun', 'simctl', 'shutdown', sim], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                subprocess.run(['xcrun', 'simctl', 'delete', sim], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            sys.exit(0)

        scratch = str(pathlib.Path(env['CLEAN_DEV_BUILDS']) / 'termex-openssh-spm')
        base = ['/usr/bin/swift', 'test', '--package-path', 'Packages/SSHCore', '-j', '4', '--scratch-path', scratch]
        print('OpenSSH peer tests (direct, jump, changed key, agent and SFTP)', flush=True)
        run_tests(base + ['--filter', 'DisposableOpenSSHPeerTests|LiveSFTPIntegrationTests'],
                  ['testDirectAndJumpAuthenticationAndAgentForwarding', 'testChangedHostKeyIsRejected',
                   'testHeldOpenSSHShellSurvivesInjectedChildOpenTimeout',
                   'testUploadDownloadAgainstConfiguredLiveHost'], env, 1200)
        print('Separate injected shared-transport timeout test', flush=True)
        run_tests(base + ['--filter', 'SSHClientSharedTransportTimeoutTests/testChildOpenTimeoutKeepsSharedTransportAndOtherHolder'],
                  ['testChildOpenTimeoutKeepsSharedTransportAndOtherHolder'], env, 300)
    finally:
        for _, process in processes:
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        for _, process in processes:
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
PY
