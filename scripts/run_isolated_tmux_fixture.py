#!/usr/bin/env python3
"""Run a command against two disposable local SSH/tmux peers.

Usage: scripts/run_isolated_tmux_fixture.py --port debian=PORT --port fedora=PORT -- COMMAND [ARG...]
The caller receives TERMEX_VM_ROOT and TERMEX_VM_LOGIN_JSON. An existing local Docker engine is required.
After an interrupted run, use --recover JOURNAL to remove verified job resources and credentials.
The default journal directory is ~/dev/records/Termex/isolated-fixture-journals.
"""
import argparse
import json
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

LABEL = "com.magrathean.termex.fixture"
REPO = Path(__file__).resolve().parents[1]
JOURNALS = Path.home() / "dev/records/Termex/isolated-fixture-journals"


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
    # Successful empty list establishes absence. An inspection error remains an error.
    list_args = ([docker, "container", "ls", "--all", "--no-trunc", "--filter", f"name=^{target}$",
                  "--format", "{{.ID}} {{.Names}}"] if kind == "container" else
                 [docker, "image", "ls", "--no-trunc", "--filter", f"reference={target}",
                  "--format", "{{.ID}} {{.Repository}}:{{.Tag}}"])
    lines = run(list_args, env=env, timeout=15, capture=True).splitlines()
    matches = [line.split()[0] for line in lines if len(line.split()) == 2 and line.split()[1] == target]
    if not matches:
        return None
    if len(matches) != 1:
        raise ValueError("ambiguous Docker resource listing")
    template = '{{.Id}} {{index .Config.Labels "' + LABEL + '"}}'
    value = run([docker, kind, "inspect", "--format", template, matches[0]], env=env, timeout=15, capture=True).strip()
    parts = value.split()
    if len(parts) != 2 or parts[0] != matches[0]:
        raise ValueError("invalid Docker inspect result")
    return parts


def cleanup(docker, root, runtime, env):
    try:
        run([docker, "info"], env=env, timeout=15, capture=True)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        return False
    ok = True
    namespace = runtime["namespace"]
    for vm, identity in runtime["vms"].items():
        try:
            info = inspected(docker, "container", identity["container"], env)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, ValueError):
            ok = False
            info = None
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
        try:
            image = inspected(docker, "image", identity["image"], env)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, ValueError):
            ok = False
            image = None
        if image and image[1] == namespace and (expected is None or image[0] == expected):
            try:
                run([docker, "image", "rm", "--no-prune", image[0]], env=env, timeout=30, capture=True)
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
            run(["ssh", "-F", "/dev/null", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=2",
                 "-o", "ProxyCommand=none", "-o", "ProxyJump=none", "-o", "IdentityAgent=none",
                 "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
                 "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "UpdateHostKeys=no",
                 "-o", "GlobalKnownHostsFile=/dev/null", "-o", "IdentitiesOnly=yes",
                 "-o", f"UserKnownHostsFile={known_hosts}", "-i", key, "-p", str(item["port"]),
                 f'certuser2@{item["host"]}', "tmux -V"], timeout=5, capture=True)
            fingerprint = run(["ssh-keygen", "-lf", str(known_hosts)], timeout=5, capture=True).split()[1]
            print(f'{item["name"]} port={item["port"]} fingerprint={fingerprint}', flush=True)
            return
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, IndexError):
            time.sleep(0.5)
    raise RuntimeError(f'{item["name"]} peer did not become SSH/tmux ready')


def save_journal(path, journal):
    temporary = path.with_suffix(".tmp")
    with temporary.open("x", encoding="utf-8") as output:
        json.dump(journal, output)
        output.flush()
        os.fsync(output.fileno())
    os.replace(temporary, path)
    directory = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def validate_journal(journal):
    if not journal["endpoint"].startswith("unix://") or not re.fullmatch(r"[0-9a-f]{32}", journal["marker"]):
        raise ValueError("invalid journal identity")
    root = Path(journal["root"])
    if not root.is_absolute() or not root.name.startswith("termex-tmux-fixture-") or root.is_symlink():
        raise ValueError("invalid fixture root")
    runtime = journal["runtime"]
    if runtime is not None:
        namespace = runtime["namespace"]
        if not re.fullmatch(r"job-[0-9a-f]{24}", namespace):
            raise ValueError("invalid job namespace")
        for vm in ("debian", "fedora"):
            name = f"termex-{namespace}-{vm}"
            if runtime["vms"].get(vm) != {"container": name, "image": f"{name}:local"}:
                raise ValueError("invalid job resource")
        if set(runtime["vms"]) != {"debian", "fedora"}:
            raise ValueError("invalid job resource set")
    return root


def remove_credentials(root, marker):
    if not root.exists():
        return
    if root.is_symlink() or not root.is_dir() or (root / ".owner").read_text() != marker:
        raise ValueError("fixture root ownership cannot be verified")
    shutil.rmtree(root)


def recover(journal_path, docker, env):
    journal = json.loads(journal_path.read_text(encoding="utf-8"))
    root = validate_journal(journal)
    env.pop("DOCKER_CONTEXT", None)
    env["DOCKER_HOST"] = journal["endpoint"]
    ok = True
    try:
        if journal["runtime"] is not None:
            ok = cleanup(docker, root / "fixture", journal["runtime"], env)
    finally:
        remove_credentials(root, journal["marker"])
    if ok:
        journal_path.unlink()
    return ok


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", action="append", default=[], metavar="VM=PORT")
    parser.add_argument("--ready-timeout", type=int, default=60)
    parser.add_argument("--recover", type=Path, metavar="JOURNAL")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not args.recover and (not command or args.ready_timeout < 1):
        parser.error("supply a command and a positive readiness timeout")
    docker = os.environ.get("TERMEX_DOCKER_CMD", "docker")
    env = dict(os.environ)
    if args.recover:
        try:
            if recover(args.recover, docker, env):
                return 0
        except (OSError, ValueError, KeyError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
            print(f"fixture recovery failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        print(f"fixture recovery remains pending: {args.recover}", file=sys.stderr)
        return 1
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
        env.pop("DOCKER_CONTEXT", None)
        env["DOCKER_HOST"] = endpoint
        run([docker, "info"], env=env, timeout=15, capture=True)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        print("a running Docker engine is required", file=sys.stderr)
        return 1

    os.umask(0o077)
    root = Path(tempfile.mkdtemp(prefix="termex-tmux-fixture-"))
    marker = secrets.token_hex(16)
    (root / ".owner").write_text(marker, encoding="utf-8")
    journal_dir = Path(os.environ.get("TERMEX_FIXTURE_JOURNAL_DIR", str(JOURNALS)))
    journal_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    journal_path = journal_dir / f"{marker}.json"
    journal = {"endpoint": endpoint, "root": str(root), "marker": marker, "runtime": None}
    save_journal(journal_path, journal)
    print(f"fixture recovery journal: {journal_path}", file=sys.stderr, flush=True)
    runtime = None
    result = 1
    try:
        fixture = root / "fixture"
        generator = [str(REPO / "scripts" / "create_colima_vm_fixtures.py"), "--root", str(fixture),
                     "--vm-list", "debian fedora", "--isolated", "--generate-only"]
        for mapping in args.port:
            generator.extend(["--port", mapping])
        run(generator, env=env, timeout=60, capture=True)
        journal["runtime"] = json.loads((fixture / "runtime.json").read_text())
        validate_journal(journal)
        save_journal(journal_path, journal)
        runtime = journal["runtime"]
        matrix = json.loads((fixture / "login.json").read_text())
        for vm in ("debian", "fedora"):
            run([str(fixture / "bin" / "start_vm.sh"), vm], env=env, timeout=600, capture=True)
            wait_for_peer(matrix[vm], fixture, args.ready_timeout)
        env.update(TERMEX_VM_ROOT=str(fixture), TERMEX_VM_LOGIN_JSON=str(fixture / "login.json"))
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
            if not recover(journal_path, docker, env):
                print("fixture cleanup failed", file=sys.stderr)
                print(f"recover with: {Path(__file__).resolve()} --recover {journal_path}", file=sys.stderr)
                result = 1
        except (OSError, ValueError, KeyError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
            print(f"fixture cleanup failed: {type(exc).__name__}; recover with --recover {journal_path}", file=sys.stderr)
            result = 1
    return result


if __name__ == "__main__":
    def interrupt(signum, frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, interrupt)
    sys.exit(main())
