#!/usr/bin/env python3
import argparse
import fcntl
import hashlib
import json
import os
import re
import secrets
import shlex
import shutil
import stat
import string
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import List, Optional


DEFAULT_ROOT = Path(os.environ.get("DEVDRIVE") or "/Volumes/4TB/dev") / "lab" / "termex-vms"
DEFAULT_VM_LIST = "debian fedora alma opensuse"
ISOLATED_IMAGES = {
    "debian": "debian:13@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c",
    "fedora": "fedora:latest@sha256:a7d72ba2745b100a3351087472e5ee7b2450af7cf331e7673007e3817612839c",
}


@dataclass(frozen=True)
class VMSpec:
    name: str
    image: str
    port: int
    install_command: str


VM_SPECS = {
    "debian": VMSpec(
        name="debian",
        image="debian:13",
        port=2222,
        install_command=(
            "apt-get update && "
            "DEBIAN_FRONTEND=noninteractive apt-get install -y "
            "bash openssh-server sudo tmux passwd ca-certificates && "
            "rm -rf /var/lib/apt/lists/*"
        ),
    ),
    "fedora": VMSpec(
        name="fedora",
        image="fedora:latest",
        port=2223,
        install_command=(
            "dnf install -y bash openssh-server sudo tmux passwd shadow-utils "
            "ca-certificates && dnf clean all"
        ),
    ),
    "alma": VMSpec(
        name="alma",
        image="almalinux:10",
        port=2224,
        install_command=(
            "dnf install -y bash openssh-server sudo tmux shadow-utils "
            "ca-certificates && dnf clean all"
        ),
    ),
    "opensuse": VMSpec(
        name="opensuse",
        image="opensuse/leap:16.1",
        port=2225,
        install_command=(
            "zypper --non-interactive refresh && "
            "zypper --non-interactive install bash openssh sudo tmux shadow "
            "ca-certificates && zypper clean --all"
        ),
    ),
}


ENTRYPOINT = """#!/usr/bin/env bash
set -euo pipefail

: "${TERMEX_VM_NAME:?}"
: "${TERMEX_ROOT_PASSWORD:?}"
: "${TERMEX_PASSWORD_USER_PASSWORD:?}"

ensure_user() {
  local user="$1"
  if ! id -u "$user" >/dev/null 2>&1; then
    useradd -m -s /bin/bash "$user"
  fi
}

install_authorized_key() {
  local user="$1"
  local key_path="$2"
  local home
  home="$(getent passwd "$user" | cut -d: -f6)"
  install -d -m 700 -o "$user" -g "$user" "$home/.ssh"
  if [[ -f "$key_path" ]]; then
    install -m 600 -o "$user" -g "$user" "$key_path" "$home/.ssh/authorized_keys"
  else
    touch "$home/.ssh/authorized_keys"
    chown "$user:$user" "$home/.ssh/authorized_keys"
    chmod 600 "$home/.ssh/authorized_keys"
  fi
}

mkdir -p /run/sshd /var/run/sshd /etc/ssh
install -d -m 1777 /run/tmux
ssh-keygen -A >/dev/null

ensure_user pwuser
ensure_user certuser1
ensure_user certuser2

printf 'root:%s\\n' "$TERMEX_ROOT_PASSWORD" | chpasswd
printf 'pwuser:%s\\n' "$TERMEX_PASSWORD_USER_PASSWORD" | chpasswd
printf 'certuser1:%s\\n' "$TERMEX_PASSWORD_USER_PASSWORD" | chpasswd
printf 'certuser2:%s\\n' "$TERMEX_PASSWORD_USER_PASSWORD" | chpasswd

if [[ -f /termex-keys/termex_ca.pub ]]; then
  install -m 644 /termex-keys/termex_ca.pub /etc/ssh/termex_ca.pub
fi
install_authorized_key certuser2 "/termex-keys/${TERMEX_VM_NAME}_certuser2.pub"

cat > /etc/ssh/sshd_config <<'CONF'
Port 22
PermitRootLogin yes
PasswordAuthentication yes
KbdInteractiveAuthentication yes
ChallengeResponseAuthentication yes
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
TrustedUserCAKeys /etc/ssh/termex_ca.pub
AllowTcpForwarding yes
PermitOpen any
Subsystem sftp internal-sftp
CONF

exec /usr/sbin/sshd -D -e
"""


START_VM = """#!/usr/bin/env bash
set -euo pipefail

# Colima and Docker keep their state under the routed COLIMA_HOME and DOCKER_CONFIG, never ~/.colima or ~/.docker.
# Reload the machine routing when a scrubbed environment dropped them, then export both explicitly for every child process.
if [[ -z "${COLIMA_HOME:-}" || -z "${DOCKER_CONFIG:-}" ]] && [[ -r "$HOME/dev/machine/env.zsh" ]]; then
  # shellcheck disable=SC1091
  source "$HOME/dev/machine/env.zsh"
fi
: "${COLIMA_HOME:?COLIMA_HOME is not set: load ~/dev/machine/env.zsh (refusing to fall back to ~/.colima)}"
: "${DOCKER_CONFIG:?DOCKER_CONFIG is not set: load ~/dev/machine/env.zsh (refusing to fall back to ~/.docker)}"
export COLIMA_HOME DOCKER_CONFIG

VM="${1:-debian}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOGIN_JSON="$ROOT/login.json"

docker_cmd="${TERMEX_DOCKER_CMD:-docker}"
colima_cmd="${TERMEX_COLIMA_CMD:-colima}"

ensure_docker() {
  if "$docker_cmd" info >/dev/null 2>&1; then
    return 0
  fi
  if [[ "$ISOLATED" == "1" ]]; then
    echo "isolated fixtures require a running Docker engine" >&2
    return 1
  fi
  if command -v "$colima_cmd" >/dev/null 2>&1; then
    "$colima_cmd" start
  fi
  "$docker_cmd" info >/dev/null
}

IMAGE="termex-vm-$VM:local"
CONTAINER="termex-vm-$VM"
ISOLATED=__ISOLATED_MODE__
EXPECTED_NAMESPACE="__EXPECTED_NAMESPACE__"
assignments=$(
  python3 - "$LOGIN_JSON" "$VM" "$ISOLATED" "$EXPECTED_NAMESPACE" <<'PY'
import hashlib
import json
import re
import shlex
import sys
from pathlib import Path

login_json, vm, isolated, expected_namespace = sys.argv[1:]
with open(login_json, encoding="utf-8") as f:
    matrix = json.load(f)
item = matrix[vm]
values = {
    "PORT": str(item["port"]),
    "ROOT_PASSWORD": item["password_logins"][0]["password"],
    "PASSWORD_USER_PASSWORD": item["password_logins"][1]["password"],
}
runtime_path = Path(login_json).parent / "runtime.json"
if isolated == "1":
    if not re.fullmatch(r"[a-z][a-z0-9-]*", vm):
        raise ValueError("invalid isolated fixture VM name")
    with runtime_path.open(encoding="utf-8") as runtime_file:
        runtime = json.load(runtime_file)
    if runtime["namespace"] != expected_namespace or not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,64}", expected_namespace):
        raise ValueError("invalid isolated fixture namespace")
    container = f"termex-{expected_namespace}-{vm}"
    image = f"{container}:local"
    if runtime["vms"][vm] != {"container": container, "image": image}:
        raise ValueError("invalid isolated fixture resources")
    port = item["port"]
    if type(port) is not int or not 1 <= port <= 65535 or item["host"] != "127.0.0.1":
        raise ValueError("invalid isolated fixture endpoint")
    values.update({"IMAGE": image, "CONTAINER": container})
else:
    generation = item.get("image_generation")
    context = Path(login_json).parent / "docker" / vm
    try:
        dockerfile = (context / "Dockerfile").read_bytes()
        entrypoint = (context / "entrypoint.sh").read_bytes()
    except OSError as exc:
        raise SystemExit(f"{vm} fixture files are incomplete; regenerate its assets: {exc}") from exc
    if generation != hashlib.sha256(dockerfile + b"\\x00" + entrypoint).hexdigest():
        raise SystemExit(f"{vm} fixture assets are outdated; regenerate its assets")
    values["FIXTURE_GENERATION"] = generation
for key, value in values.items():
    print(f"export {key}={shlex.quote(value)}")
PY
) || exit 1
eval "$assignments"

if [[ "$ISOLATED" == "1" ]]; then
  if [[ -n "${DOCKER_CONTEXT:-}" ]]; then
    docker_endpoint=$("$docker_cmd" context inspect "$DOCKER_CONTEXT" --format '{{.Endpoints.docker.Host}}')
  elif [[ -n "${DOCKER_HOST:-}" ]]; then
    docker_endpoint="$DOCKER_HOST"
  else
    docker_endpoint=$("$docker_cmd" context inspect --format '{{.Endpoints.docker.Host}}')
  fi
  if [[ "$docker_endpoint" != unix://* ]]; then
    echo "isolated fixtures require a local Unix socket Docker engine" >&2
    exit 1
  fi
  export DOCKER_HOST="$docker_endpoint"
  unset DOCKER_CONTEXT
fi
ensure_docker

if [[ "$ISOLATED" == "1" ]]; then
  # A collision is not ownership. Leave the existing resource untouched.
  if "$docker_cmd" container inspect "$CONTAINER" >/dev/null 2>&1; then
    echo "fixture container already exists: $CONTAINER" >&2
    exit 1
  fi
  if "$docker_cmd" image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "fixture image already exists: $IMAGE" >&2
    exit 1
  fi
fi

if [[ "$ISOLATED" == "1" ]]; then
  image_id_file="$ROOT/images/$VM.iid"
  if [[ -e "$image_id_file" || -L "$image_id_file" ]]; then
    echo "fixture image ID already exists: $image_id_file" >&2
    exit 1
  fi
  "$docker_cmd" build --iidfile "$image_id_file" --label "com.magrathean.termex.fixture=$EXPECTED_NAMESPACE" -t "$IMAGE" "$ROOT/docker/$VM"
  IMAGE=$(cat "$image_id_file")
  if [[ ! "$IMAGE" =~ ^sha256:[[:xdigit:]]{64}$ ]]; then
    echo "fixture build returned an invalid image ID" >&2
    exit 1
  fi
else
  generation_label="com.magrathean.termex.fixture-generation"
  printf -v generation_format '{{ with .Config.Labels }}{{ index . "%s" }}{{ end }}' "$generation_label"
  container_id=""
  if container_info=$("$docker_cmd" container inspect "$CONTAINER" \\
      --format "{{ .Id }} {{ .State.Running }} $generation_format" 2>/dev/null); then
    read -r container_id container_running container_generation <<< "$container_info"
    if [[ "$container_generation" != "$FIXTURE_GENERATION" ]]; then
      echo "$VM fixture container is outdated: $CONTAINER. Refresh it before reuse." >&2
      exit 1
    fi
    if [[ "$container_running" == "true" ]]; then
      echo "$VM already running (ssh 127.0.0.1:$PORT)"
      exit 0
    fi
  fi
  if image_generation=$("$docker_cmd" image inspect "$IMAGE" --format "$generation_format" 2>/dev/null); then
    if [[ "$image_generation" != "$FIXTURE_GENERATION" ]]; then
      echo "$VM fixture image is outdated: $IMAGE. Refresh it before reuse." >&2
      exit 1
    fi
  else
    "$docker_cmd" build --label "$generation_label=$FIXTURE_GENERATION" -t "$IMAGE" "$ROOT/docker/$VM"
  fi
  if [[ -n "$container_id" ]]; then
    "$docker_cmd" rm "$container_id" >/dev/null
  fi
fi

export TERMEX_ROOT_PASSWORD="$ROOT_PASSWORD" TERMEX_PASSWORD_USER_PASSWORD="$PASSWORD_USER_PASSWORD"
run_options=()
if [[ "$ISOLATED" == "1" ]]; then
  run_options+=(--label "com.magrathean.termex.fixture=$EXPECTED_NAMESPACE" --cidfile "$ROOT/images/$VM.cid")
fi
"$docker_cmd" run -d \
  "${run_options[@]}" \\
  --name "$CONTAINER" \
  --hostname "termex-$VM" \
  -p "127.0.0.1:$PORT:22" \
  -e "TERMEX_VM_NAME=$VM" \
  -e TERMEX_ROOT_PASSWORD \
  -e TERMEX_PASSWORD_USER_PASSWORD \
  -v "$ROOT/keys:/termex-keys:ro" \
  "$IMAGE" >/dev/null

echo "started $VM (ssh 127.0.0.1:$PORT)"
"""


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Create local Termex Colima/Docker SSH fixture matrix.")
    parser.add_argument("--root", default=str(DEFAULT_ROOT), help="Fixture root directory.")
    parser.add_argument("--vm-list", default=DEFAULT_VM_LIST, help="Space or comma separated VM names.")
    parser.add_argument("--generate-only", action="store_true", help="Only create local files; do not build or start containers.")
    parser.add_argument("--start", action="store_true", help="Start VMs after generating assets.")
    parser.add_argument("--isolated", action="store_true", help="Create a fresh, job-owned fixture root and Docker namespace.")
    parser.add_argument("--namespace", help="Optional isolated Docker namespace; a random one is generated by default.")
    parser.add_argument("--port", action="append", default=[], metavar="VM=PORT", help="Loopback port for each isolated VM.")
    return parser.parse_args()


def selected_specs(raw: str) -> List[VMSpec]:
    names = [name for name in raw.replace(",", " ").split() if name]
    specs: List[VMSpec] = []
    for name in names:
        try:
            specs.append(VM_SPECS[name])
        except KeyError as exc:
            raise SystemExit(f"unknown VM fixture '{name}'. Known: {', '.join(sorted(VM_SPECS))}") from exc
    return specs


def random_password() -> str:
    alphabet = string.ascii_letters + string.digits + "-_"
    return "Termex-" + "".join(secrets.choice(alphabet) for _ in range(24))


def load_existing_login(path: Path) -> dict:
    if not path.exists():
        return {}
    with path.open(encoding="utf-8") as f:
        return json.load(f)


def existing_password(existing: dict, vm: str, username: str) -> Optional[str]:
    item = existing.get(vm)
    if not isinstance(item, dict):
        return None
    for login in item.get("password_logins", []):
        if login.get("username") == username and login.get("password"):
            return login["password"]
    return None


def run(command: list[str]) -> None:
    subprocess.run(command, check=True)


def ensure_key(path: Path, comment: str) -> None:
    if path.exists():
        return
    run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", comment, "-f", str(path)])


def ensure_cert(ca_path: Path, key_path: Path, principal: str, identity: str) -> None:
    cert_path = key_path.with_name(key_path.name + "-cert.pub")
    if cert_path.exists():
        return
    run([
        "ssh-keygen",
        "-q",
        "-s",
        str(ca_path),
        "-I",
        identity,
        "-n",
        principal,
        "-V",
        "+52w",
        str(key_path.with_suffix(".pub")),
    ])


def write_executable(path: Path, content: str) -> None:
    path.write_text(content, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR)


def dockerfile_for(spec: VMSpec, isolated: bool = False) -> str:
    image = ISOLATED_IMAGES.get(spec.name, spec.image) if isolated else spec.image
    remove_host_keys = "; rm -f /etc/ssh/ssh_host_*" if isolated else ""
    return f"""FROM {image}

RUN set -eux; {spec.install_command}{remove_host_keys}; mkdir -p /run/sshd /var/run/sshd

COPY entrypoint.sh /usr/local/bin/termex-fixture-entrypoint
RUN chmod 755 /usr/local/bin/termex-fixture-entrypoint

EXPOSE 22
CMD ["/usr/local/bin/termex-fixture-entrypoint"]
"""


def image_generation(dockerfile: bytes, entrypoint: bytes) -> str:
    return hashlib.sha256(dockerfile + b"\0" + entrypoint).hexdigest()


def create_assets(root: Path, specs: list[VMSpec], ports: dict[str, int] | None = None,
                  namespace: str | None = None) -> None:
    for directory in ["bin", "keys", "docker", "disks", "images"]:
        (root / directory).mkdir(parents=True, exist_ok=True)

    login_path = root / "login.json"
    existing = load_existing_login(login_path) if namespace is None else {}
    ca_path = root / "keys" / "termex_ca"
    ensure_key(ca_path, "termex-ca")

    matrix = existing.copy()
    for spec in specs:
        root_password = existing_password(existing, spec.name, "root") or random_password()
        user_password = existing_password(existing, spec.name, "pwuser") or random_password()

        cert_logins = []
        for username in ["certuser1", "certuser2"]:
            key_path = root / "keys" / f"{spec.name}_{username}"
            ensure_key(key_path, username)
            ensure_cert(ca_path, key_path, username, f"{spec.name}-{username}")
            cert_logins.append({
                "username": username,
                "key": str(key_path),
                "cert": str(key_path) + "-cert.pub",
            })

        dockerfile = dockerfile_for(spec, isolated=namespace is not None)
        matrix[spec.name] = {
            "name": spec.name,
            "host": "127.0.0.1",
            "port": ports[spec.name] if ports is not None else spec.port,
            "guest_ssh_port": 22,
            "image_generation": image_generation(dockerfile.encode("utf-8"), ENTRYPOINT.encode("utf-8")),
            "password_logins": [
                {"username": "root", "password": root_password},
                {"username": "pwuser", "password": user_password},
            ],
            "cert_logins": cert_logins,
        }

        context = root / "docker" / spec.name
        context.mkdir(parents=True, exist_ok=True)
        (context / "Dockerfile").write_text(dockerfile, encoding="utf-8")
        write_executable(context / "entrypoint.sh", ENTRYPOINT)

    start_script = START_VM.replace("__ISOLATED_MODE__", "1" if namespace else "0")
    start_script = start_script.replace("__EXPECTED_NAMESPACE__", namespace or "")
    write_executable(root / "bin" / "start_vm.sh", start_script)
    tmp_login = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=root, prefix=".login.", delete=False) as f:
            tmp_login = Path(f.name)
            json.dump(matrix, f, indent=2, sort_keys=True)
            f.write("\n")
        tmp_login.replace(login_path)
    finally:
        if tmp_login is not None:
            tmp_login.unlink(missing_ok=True)

def start_vms(root: Path, specs: list[VMSpec]) -> None:
    start_script = root / "bin" / "start_vm.sh"
    for spec in specs:
        run([str(start_script), spec.name])


def main() -> None:
    args = parse_args()
    root = Path(args.root).expanduser()
    specs = selected_specs(args.vm_list)

    if not args.isolated and (args.namespace or args.port):
        raise SystemExit("--namespace and --port require --isolated")
    ports = None
    runtime = None
    if args.isolated:
        prefix = args.namespace or "job"
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,39}", prefix):
            raise SystemExit("namespace must contain lowercase letters, digits or hyphens")
        namespace = f"{prefix}-{secrets.token_hex(12)}"
        ports = {}
        for mapping in args.port:
            name, separator, raw_port = mapping.partition("=")
            if not separator or name in ports or not raw_port.isdecimal() or not 1 <= int(raw_port) <= 65535:
                raise SystemExit(f"invalid port mapping: {mapping}")
            ports[name] = int(raw_port)
        if set(ports) != {spec.name for spec in specs} or len(set(ports.values())) != len(ports):
            raise SystemExit("provide one distinct --port VM=PORT for each selected VM")
        if root.is_symlink() or (root.exists() and (not root.is_dir() or any(root.iterdir()))):
            raise SystemExit("isolated fixture root must be an empty directory")
        runtime = {
            "namespace": namespace,
            "vms": {spec.name: {"container": f"termex-{namespace}-{spec.name}",
                                "image": f"termex-{namespace}-{spec.name}:local"} for spec in specs},
        }

    if shutil.which("ssh-keygen") is None:
        raise SystemExit("ssh-keygen is required to create fixture keys")

    os.umask(0o077)
    root.mkdir(parents=True, exist_ok=True)
    if runtime is not None:
        create_assets(root, specs, ports, namespace)
        (root / "runtime.json").write_text(json.dumps(runtime, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    else:
        with (root / ".generate.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            create_assets(root, specs)

    if args.start and not args.generate_only:
        start_vms(root, specs)

    print(f"created Termex VM fixture assets at {root}")


if __name__ == "__main__":
    main()
