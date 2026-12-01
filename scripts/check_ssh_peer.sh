#!/usr/bin/env bash
# Run under run-job. The hostload slot covers both daemons and all test work.
set -euo pipefail

if [[ "${1:-}" == "--help" ]]; then
  cat <<'USAGE'
Usage: run-job --timeout 2400 OUTDIR -- scripts/check_ssh_peer.sh

Creates two loopback-only OpenSSH servers and disposable keys under TMPDIR,
runs the SSHCore client and SFTP peer checks, and removes the fixture. The
injected shared-transport timeout test is run as a separate lane.
USAGE
  exit 0
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1090
source "${TERMEX_BUILD_ENV:-$HOME/dev/machine/bin/build-env.sh}"
export BOLYKI_JOB_SIZE=medium
if [[ "${1:-}" != "--in-slot" ]]; then
  exec hostload run --pool xcode --size medium --label termex-disposable-openssh --wait 1800 --timeout 2100 -- "$0" --in-slot
fi

cd "$root"
python3 - <<'PY'
import getpass
import os
import pathlib
import re
import signal
import socket
import subprocess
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


def run_tests(command, expected, env, timeout):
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


signal.signal(signal.SIGTERM, interrupt)
signal.signal(signal.SIGINT, interrupt)
with tempfile.TemporaryDirectory(prefix='termex-openssh-', dir=os.environ['TMPDIR']) as temporary:
    root = pathlib.Path(temporary)
    os.chmod(root, 0o700)
    for name in ('client', 'agent', 'jump', 'target'):
        run('/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', str(root / name), stdout=subprocess.DEVNULL)
    user = getpass.getuser()
    ports = {'jump': choose_port(), 'target': choose_port()}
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
        for name in ('jump', 'target'):
            fingerprint = subprocess.check_output(['/usr/bin/ssh-keygen', '-lf', str(root / (name + '.pub'))], text=True).split()[1]
            print(f'{name} port={ports[name]} fingerprint={fingerprint}', flush=True)
        env = os.environ.copy()
        env.update({
            'TERMEX_PEER_REQUIRED': '1', 'TERMEX_PEER_DIRECTORY': str(root),
            'TERMEX_PEER_USER': user, 'TERMEX_PEER_JUMP_PORT': str(ports['jump']),
            'TERMEX_PEER_TARGET_PORT': str(ports['target']),
            'TERMEX_UI_TEST_LIVE_HOST': '127.0.0.1', 'TERMEX_UI_TEST_LIVE_PORT': str(ports['target']),
            'TERMEX_UI_TEST_LIVE_USERNAME': user, 'TERMEX_UI_TEST_KEY_TEXT': (root / 'client').read_text(),
        })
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
