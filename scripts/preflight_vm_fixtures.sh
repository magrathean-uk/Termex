#!/usr/bin/env bash
set -euo pipefail

TERMEX_VM_ROOT="${TERMEX_VM_ROOT:-${DEVDRIVE:-/Volumes/4TB/dev}/lab/termex-vms}"
LOGIN_JSON="${TERMEX_VM_LOGIN_JSON:-$TERMEX_VM_ROOT/login.json}"
VM_LIST="${TERMEX_VM_LIST:-debian fedora alma opensuse}"
REQUIRE_PORTS="${TERMEX_VM_PREFLIGHT_REQUIRE_PORTS:-0}"
REQUIRE_START_SCRIPT="${TERMEX_VM_PREFLIGHT_REQUIRE_START_SCRIPT:-1}"

fail() {
  echo "fixture preflight: $*" >&2
  exit 1
}

need_dir() {
  local path="$1"
  [[ -d "$path" ]] || fail "missing directory: $path"
}

need_file() {
  local path="$1"
  [[ -f "$path" ]] || fail "missing file: $path"
}

need_exec() {
  local path="$1"
  [[ -x "$path" ]] || fail "missing executable: $path"
}

need_dir "$TERMEX_VM_ROOT"
need_dir "$TERMEX_VM_ROOT/bin"
need_dir "$TERMEX_VM_ROOT/keys"
need_dir "$TERMEX_VM_ROOT/disks"
need_dir "$TERMEX_VM_ROOT/images"
need_file "$LOGIN_JSON"

if [[ "$REQUIRE_START_SCRIPT" == "1" ]]; then
  need_exec "$TERMEX_VM_ROOT/bin/start_vm.sh"
fi

python3 - "$LOGIN_JSON" "$TERMEX_VM_ROOT" "$REQUIRE_PORTS" $VM_LIST <<'PY'
import json
import os
import socket
import sys

login_json = sys.argv[1]
vm_root = sys.argv[2]
require_ports = sys.argv[3] == "1"
requested_vms = sys.argv[4:]

with open(login_json, encoding="utf-8") as f:
    matrix = json.load(f)

errors = []
unreachable = []

def require_field(node, field_name, context):
    value = node.get(field_name)
    if value in (None, ""):
        errors.append(f"{context} missing '{field_name}'")
    return value

def resolve_path(raw_path):
    if not raw_path:
        return raw_path
    return raw_path if os.path.isabs(raw_path) else os.path.join(vm_root, raw_path)

for vm in requested_vms:
    item = matrix.get(vm)
    if item is None:
        errors.append(f"missing VM entry in login.json: {vm}")
        continue

    host = require_field(item, "host", vm)
    port = require_field(item, "port", vm)
    require_field(item, "name", vm)
    require_field(item, "guest_ssh_port", vm)

    password_logins = item.get("password_logins")
    cert_logins = item.get("cert_logins")
    if not isinstance(password_logins, list) or len(password_logins) < 2:
        errors.append(f"{vm} password_logins must have at least 2 entries")
    if not isinstance(cert_logins, list) or len(cert_logins) < 2:
        errors.append(f"{vm} cert_logins must have at least 2 entries")

    if isinstance(cert_logins, list):
        for idx, login in enumerate(cert_logins):
            if not isinstance(login, dict):
                errors.append(f"{vm} cert_logins[{idx}] is not an object")
                continue
            require_field(login, "username", f"{vm} cert_logins[{idx}]")
            key_path = resolve_path(require_field(login, "key", f"{vm} cert_logins[{idx}]"))
            cert_path = resolve_path(require_field(login, "cert", f"{vm} cert_logins[{idx}]"))
            if key_path and not os.path.isfile(key_path):
                errors.append(f"{vm} cert_logins[{idx}] key path missing: {key_path}")
            if cert_path and not os.path.isfile(cert_path):
                errors.append(f"{vm} cert_logins[{idx}] cert path missing: {cert_path}")

    if isinstance(password_logins, list):
        for idx, login in enumerate(password_logins):
            if not isinstance(login, dict):
                errors.append(f"{vm} password_logins[{idx}] is not an object")
                continue
            require_field(login, "username", f"{vm} password_logins[{idx}]")
            require_field(login, "password", f"{vm} password_logins[{idx}]")

    if require_ports and host not in (None, "") and port not in (None, ""):
        try:
            port_int = int(port)
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
                sock.settimeout(2)
                if sock.connect_ex((host, port_int)) != 0:
                    unreachable.append(f"{vm}={host}:{port_int}")
        except Exception as exc:  # noqa: BLE001
            unreachable.append(f"{vm}={host}:{port} ({exc})")

if unreachable:
    errors.append("VM SSH port unreachable: " + ", ".join(unreachable))

if errors:
    for err in errors:
        print(f"fixture preflight: {err}", file=sys.stderr)
    raise SystemExit(1)

print("fixture preflight: ok")
PY
