#!/usr/bin/env python3
"""Run a command against two disposable local SSH/tmux peers.

Usage: scripts/run_isolated_tmux_fixture.py --port debian=PORT --port fedora=PORT -- COMMAND [ARG...]
The caller receives TERMEX_VM_ROOT and TERMEX_VM_LOGIN_JSON. An existing local Docker engine is required.
"""
import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

LABEL = "com.magrathean.termex.fixture"
REPO = Path(__file__).resolve().parents[1]


def run(command, *, env=None, timeout=120, capture=False):
    process = subprocess.Popen(command, env=env, start_new_session=True,
                               stdout=subprocess.PIPE if capture else None,
                               stderr=subprocess.PIPE if capture else None, text=True)
    try:
        output, error = process.communicate(timeout=timeout)
    except BaseException:
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            process.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
        raise
    if process.returncode:
        raise subprocess.CalledProcessError(process.returncode, command, output=output, stderr=error)
    return output or ""


def inspected(docker, kind, target, env):
    template = '{{.Id}} {{index .Config.Labels "' + LABEL + '"}}'
    try:
        value = run([docker, kind, "inspect", "--format", template, target], env=env, timeout=15, capture=True).strip()
    except subprocess.CalledProcessError:
        return None
    parts = value.split()
    return parts if len(parts) == 2 else None


def cleanup(docker, root, runtime, env):
    try:
        run([docker, "info"], env=env, timeout=15, capture=True)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        return False
    ok = True
    namespace = runtime["namespace"]
    for vm, identity in runtime["vms"].items():
        info = inspected(docker, "container", identity["container"], env)
        cid = root / "images" / f"{vm}.cid"
        expected_container = cid.read_text().strip() if cid.is_file() else None
        if info and info[1] == namespace and (expected_container is None or info[0] == expected_container):
            try:
                run([docker, "rm", "-f", info[0]], env=env, timeout=30, capture=True)
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                ok = False
        elif info and expected_container:
            ok = False
        iid = root / "images" / f"{vm}.iid"
        expected = iid.read_text().strip() if iid.is_file() else None
        image = inspected(docker, "image", identity["image"], env)
        if image and image[1] == namespace and (expected is None or image[0] == expected):
            try:
                run([docker, "image", "rm", identity["image"]], env=env, timeout=30, capture=True)
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                ok = False
        elif image and expected:
            ok = False
    return ok


def wait_for_peer(item, root, timeout):
    deadline = time.monotonic() + timeout
    known_hosts = root / f'{item["name"]}.known_hosts'
    key = item["cert_logins"][1]["key"]
    while time.monotonic() < deadline:
        try:
            host_keys = run(["ssh-keyscan", "-T", "2", "-t", "ed25519", "-p", str(item["port"]), item["host"]],
                            timeout=4, capture=True)
            if not host_keys.strip():
                continue
            known_hosts.write_text(host_keys, encoding="utf-8")
            run(["ssh", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=2",
                 "-o", "IdentitiesOnly=yes", "-o", f"UserKnownHostsFile={known_hosts}", "-i", key, "-p", str(item["port"]),
                 f'certuser2@{item["host"]}', "tmux -V"], timeout=5, capture=True)
            fingerprint = run(["ssh-keygen", "-lf", str(known_hosts)], timeout=5, capture=True).split()[1]
            print(f'{item["name"]} port={item["port"]} fingerprint={fingerprint}', flush=True)
            return
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, IndexError):
            time.sleep(0.5)
    raise RuntimeError(f'{item["name"]} peer did not become SSH/tmux ready')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", action="append", required=True, metavar="VM=PORT")
    parser.add_argument("--ready-timeout", type=int, default=60)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command or args.ready_timeout < 1:
        parser.error("supply a command and a positive readiness timeout")
    docker = os.environ.get("TERMEX_DOCKER_CMD", "docker")
    env = dict(os.environ)
    try:
        context = env.get("DOCKER_CONTEXT")
        endpoint = None if context else env.get("DOCKER_HOST")
        if not endpoint:
            inspect_context = [docker, "context", "inspect"]
            if context:
                inspect_context.append(context)
            endpoint = run([*inspect_context, "--format", "{{.Endpoints.docker.Host}}"],
                           env=env, timeout=15, capture=True).strip()
        if not endpoint.startswith("unix://"):
            print("isolated fixtures require a local Unix socket Docker engine", file=sys.stderr)
            return 1
        run([docker, "info"], env=env, timeout=15, capture=True)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        print("a running Docker engine is required", file=sys.stderr)
        return 1

    os.umask(0o077)
    root = Path(tempfile.mkdtemp(prefix="termex-tmux-fixture-"))
    runtime = None
    result = 1
    try:
        generator = [str(REPO / "scripts" / "create_colima_vm_fixtures.py"), "--root", str(root),
                     "--vm-list", "debian fedora", "--isolated", "--generate-only"]
        for mapping in args.port:
            generator.extend(["--port", mapping])
        run(generator, env=env, timeout=60, capture=True)
        runtime = json.loads((root / "runtime.json").read_text())
        matrix = json.loads((root / "login.json").read_text())
        for vm in ("debian", "fedora"):
            run([str(root / "bin" / "start_vm.sh"), vm], env=env, timeout=600, capture=True)
            wait_for_peer(matrix[vm], root, args.ready_timeout)
        env.update(TERMEX_VM_ROOT=str(root), TERMEX_VM_LOGIN_JSON=str(root / "login.json"))
        try:
            run(command, env=env, timeout=None)
            result = 0
        except subprocess.CalledProcessError as exc:
            result = exc.returncode
    except (RuntimeError, subprocess.CalledProcessError, subprocess.TimeoutExpired, OSError, ValueError) as exc:
        print(f"fixture failed: {type(exc).__name__}: {exc}", file=sys.stderr)
    except KeyboardInterrupt:
        result = 130
    finally:
        try:
            if runtime is not None and not cleanup(docker, root, runtime, env):
                print("fixture cleanup failed", file=sys.stderr)
                result = 1
        finally:
            shutil.rmtree(root)
    return result


if __name__ == "__main__":
    def interrupt(signum, frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, interrupt)
    sys.exit(main())
