#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Prepare Termex live SSH UI test fixtures on one or two Linux VMs.

Required:
  TERMEX_TEST_TARGET_HOST          Target VM host/IP

Optional:
  TERMEX_TEST_PROVISION_USER       SSH user used to provision target VM (default: current user)
  TERMEX_TEST_TARGET_SSH_PORT      SSH port for provisioning target VM (default: 22)
  TERMEX_TEST_JUMP_HOST            Jump VM host/IP, when testing jump hosts
  TERMEX_TEST_JUMP_PROVISION_USER  SSH user used to provision jump VM (default: provision user)
  TERMEX_TEST_JUMP_SSH_PORT        SSH port for provisioning jump VM (default: 22)
  TERMEX_TEST_KEY_USER             App login user for key auth (default: termexkey)
  TERMEX_TEST_PASSWORD_USER        App login user for password auth (default: termexpass)
  TERMEX_TEST_PASSWORD             Password for password auth user (default: generated)
  TERMEX_TEST_CERT_USER            App login user for certificate auth (default: termexcert)
  TERMEX_TEST_SUDO                 Privilege command on VM (default: sudo, use empty when provisioning as root)
  TERMEX_TEST_OUTPUT_PLIST         Output plist path (default: /tmp/termex-ui-test-config.plist)
  TERMEX_TEST_FIXTURE_DIR          Local fixture dir (default: /tmp/termex-live-ssh-fixture)

Run:
  bash scripts/prepare_live_ssh_ui_fixture.sh
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

TARGET_HOST="${TERMEX_TEST_TARGET_HOST:?Set TERMEX_TEST_TARGET_HOST}"
PROVISION_USER="${TERMEX_TEST_PROVISION_USER:-$USER}"
TARGET_PORT="${TERMEX_TEST_TARGET_SSH_PORT:-22}"
JUMP_HOST="${TERMEX_TEST_JUMP_HOST:-}"
JUMP_PROVISION_USER="${TERMEX_TEST_JUMP_PROVISION_USER:-$PROVISION_USER}"
JUMP_PORT="${TERMEX_TEST_JUMP_SSH_PORT:-22}"
KEY_USER="${TERMEX_TEST_KEY_USER:-termexkey}"
PASSWORD_USER="${TERMEX_TEST_PASSWORD_USER:-termexpass}"
CERT_USER="${TERMEX_TEST_CERT_USER:-termexcert}"
SUDO_CMD="${TERMEX_TEST_SUDO:-sudo}"
OUTPUT_PLIST="${TERMEX_TEST_OUTPUT_PLIST:-/tmp/termex-ui-test-config.plist}"
FIXTURE_DIR="${TERMEX_TEST_FIXTURE_DIR:-/tmp/termex-live-ssh-fixture}"

mkdir -p "$FIXTURE_DIR"
chmod 700 "$FIXTURE_DIR"

KEY_PATH="$FIXTURE_DIR/test_id_ed25519"
CA_PATH="$FIXTURE_DIR/termex_ui_user_ca"
KNOWN_HOSTS="$FIXTURE_DIR/known_hosts"
PASSWORD_FILE="$FIXTURE_DIR/password.txt"

if [[ ! -f "$KEY_PATH" ]]; then
  ssh-keygen -q -t ed25519 -N "" -C "termex-ui-test" -f "$KEY_PATH"
fi

if [[ ! -f "$CA_PATH" ]]; then
  ssh-keygen -q -t ed25519 -N "" -C "termex-ui-test-ca" -f "$CA_PATH"
fi

if [[ -n "${TERMEX_TEST_PASSWORD:-}" ]]; then
  PASSWORD_TEXT="$TERMEX_TEST_PASSWORD"
  (umask 077; printf '%s' "$PASSWORD_TEXT" > "$PASSWORD_FILE")
  chmod 600 "$PASSWORD_FILE"
elif [[ -f "$PASSWORD_FILE" ]]; then
  PASSWORD_TEXT="$(cat "$PASSWORD_FILE")"
else
  PASSWORD_TEXT="$(python3 - <<'PY'
import secrets
import string

alphabet = string.ascii_letters + string.digits
print("".join(secrets.choice(alphabet) for _ in range(24)))
PY
)"
  (umask 077; printf '%s' "$PASSWORD_TEXT" > "$PASSWORD_FILE")
  chmod 600 "$PASSWORD_FILE"
fi

rm -f "$KEY_PATH-cert.pub"
ssh-keygen -q -s "$CA_PATH" -I "termex-ui-cert-$(date +%s)" -n "$CERT_USER" -V +2d "$KEY_PATH.pub"

KEY_TEXT="$(cat "$KEY_PATH")"
PUBLIC_KEY_TEXT="$(cat "$KEY_PATH.pub")"
CA_PUBLIC_KEY_TEXT="$(cat "$CA_PATH.pub")"
CERT_TEXT="$(cat "$KEY_PATH-cert.pub")"

remote() {
  local host="$1"
  local user="$2"
  local port="$3"
  shift 3
  ssh -p "$port" \
    -o BatchMode=yes \
    -o StrictHostKeyChecking=accept-new \
    -o UserKnownHostsFile="$KNOWN_HOSTS" \
    "$user@$host" "$@"
}

configure_vm() {
  local host="$1"
  local user="$2"
  local port="$3"

  remote "$host" "$user" "$port" \
    "TERMEX_KEY_USER='$KEY_USER' TERMEX_PASSWORD_USER='$PASSWORD_USER' TERMEX_PASSWORD='$PASSWORD_TEXT' TERMEX_CERT_USER='$CERT_USER' TERMEX_PUBLIC_KEY='$PUBLIC_KEY_TEXT' TERMEX_CA_PUBLIC_KEY='$CA_PUBLIC_KEY_TEXT' TERMEX_SUDO='$SUDO_CMD' bash -s" <<'REMOTE'
set -euo pipefail

SUDO="${TERMEX_SUDO:-sudo}"
run_privileged() {
  if [[ -n "$SUDO" ]]; then
    $SUDO "$@"
  else
    "$@"
  fi
}

ensure_user() {
  local user="$1"
  if ! id -u "$user" >/dev/null 2>&1; then
    run_privileged useradd -m -s /bin/bash "$user"
  fi
}

home_for() {
  getent passwd "$1" | cut -d: -f6
}

ensure_user "$TERMEX_KEY_USER"
ensure_user "$TERMEX_PASSWORD_USER"
ensure_user "$TERMEX_CERT_USER"

printf '%s:%s\n' "$TERMEX_PASSWORD_USER" "$TERMEX_PASSWORD" | run_privileged chpasswd

KEY_HOME="$(home_for "$TERMEX_KEY_USER")"
run_privileged install -d -m 700 -o "$TERMEX_KEY_USER" -g "$TERMEX_KEY_USER" "$KEY_HOME/.ssh"
printf '%s\n' "$TERMEX_PUBLIC_KEY" | run_privileged tee "$KEY_HOME/.ssh/authorized_keys" >/dev/null
run_privileged chown "$TERMEX_KEY_USER:$TERMEX_KEY_USER" "$KEY_HOME/.ssh/authorized_keys"
run_privileged chmod 600 "$KEY_HOME/.ssh/authorized_keys"

run_privileged install -d -m 755 /etc/ssh
printf '%s\n' "$TERMEX_CA_PUBLIC_KEY" | run_privileged tee /etc/ssh/termex_ui_test_user_ca.pub >/dev/null
run_privileged chmod 644 /etc/ssh/termex_ui_test_user_ca.pub

if [[ -d /etc/ssh/sshd_config.d ]]; then
  CONF=/etc/ssh/sshd_config.d/99-termex-ui-test.conf
else
  run_privileged mkdir -p /etc/ssh/sshd_config.d
  CONF=/etc/ssh/sshd_config.d/99-termex-ui-test.conf
  if ! grep -q '^Include /etc/ssh/sshd_config.d/\*.conf' /etc/ssh/sshd_config 2>/dev/null; then
    printf '\nInclude /etc/ssh/sshd_config.d/*.conf\n' | run_privileged tee -a /etc/ssh/sshd_config >/dev/null
  fi
fi

cat <<'CONF' | run_privileged tee "$CONF" >/dev/null
PubkeyAuthentication yes
PasswordAuthentication yes
KbdInteractiveAuthentication yes
TrustedUserCAKeys /etc/ssh/termex_ui_test_user_ca.pub
AllowTcpForwarding yes
PermitOpen any
CONF

if ! command -v tmux >/dev/null 2>&1; then
  if command -v apt-get >/dev/null 2>&1; then
    run_privileged env DEBIAN_FRONTEND=noninteractive apt-get update
    run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y tmux
  elif command -v dnf >/dev/null 2>&1; then
    run_privileged dnf install -y tmux
  elif command -v yum >/dev/null 2>&1; then
    run_privileged yum install -y tmux
  elif command -v apk >/dev/null 2>&1; then
    run_privileged apk add tmux
  fi
fi

if command -v systemctl >/dev/null 2>&1; then
  run_privileged systemctl restart sshd 2>/dev/null || run_privileged systemctl restart ssh 2>/dev/null || true
else
  run_privileged service ssh restart 2>/dev/null || run_privileged service sshd restart 2>/dev/null || true
fi
REMOTE
}

configure_vm "$TARGET_HOST" "$PROVISION_USER" "$TARGET_PORT"

if [[ -n "$JUMP_HOST" ]]; then
  configure_vm "$JUMP_HOST" "$JUMP_PROVISION_USER" "$JUMP_PORT"
fi

TERMEX_PLIST_TARGET_HOST="$TARGET_HOST" \
TERMEX_PLIST_TARGET_PORT="$TARGET_PORT" \
TERMEX_PLIST_JUMP_HOST="$JUMP_HOST" \
TERMEX_PLIST_JUMP_PORT="$JUMP_PORT" \
TERMEX_PLIST_KEY_USER="$KEY_USER" \
TERMEX_PLIST_PASSWORD_USER="$PASSWORD_USER" \
TERMEX_PLIST_PASSWORD_TEXT="$PASSWORD_TEXT" \
TERMEX_PLIST_CERT_USER="$CERT_USER" \
TERMEX_PLIST_KEY_TEXT="$KEY_TEXT" \
TERMEX_PLIST_CERT_TEXT="$CERT_TEXT" \
python3 - "$OUTPUT_PLIST" <<'PY'
import os
import plistlib
import sys

path = sys.argv[1]
env = os.environ
data = {
    "TERMEX_UI_TEST_LIVE_HOST": env["TERMEX_PLIST_TARGET_HOST"],
    "TERMEX_UI_TEST_LIVE_USERNAME": env["TERMEX_PLIST_KEY_USER"],
    "TERMEX_UI_TEST_LIVE_NAME": "Termex VM",
    "TERMEX_UI_TEST_LIVE_PORT": env["TERMEX_PLIST_TARGET_PORT"],
    "TERMEX_UI_TEST_KEY_NAME": "test_id_ed25519",
    "TERMEX_UI_TEST_KEY_TEXT": env["TERMEX_PLIST_KEY_TEXT"],
    "TERMEX_UI_TEST_PASSWORD_HOST": env["TERMEX_PLIST_TARGET_HOST"],
    "TERMEX_UI_TEST_PASSWORD_USERNAME": env["TERMEX_PLIST_PASSWORD_USER"],
    "TERMEX_UI_TEST_PASSWORD_NAME_FOR_SERVER": "Termex VM Password",
    "TERMEX_UI_TEST_PASSWORD_PORT": env["TERMEX_PLIST_TARGET_PORT"],
    "TERMEX_UI_TEST_PASSWORD": env["TERMEX_PLIST_PASSWORD_TEXT"],
    "TERMEX_UI_TEST_CERT_HOST": env["TERMEX_PLIST_TARGET_HOST"],
    "TERMEX_UI_TEST_CERT_USERNAME": env["TERMEX_PLIST_CERT_USER"],
    "TERMEX_UI_TEST_CERT_NAME_FOR_SERVER": "Termex VM Cert",
    "TERMEX_UI_TEST_CERT_PORT": env["TERMEX_PLIST_TARGET_PORT"],
    "TERMEX_UI_TEST_CERT_KEY_NAME": "test_id_ed25519",
    "TERMEX_UI_TEST_CERT_KEY_TEXT": env["TERMEX_PLIST_KEY_TEXT"],
    "TERMEX_UI_TEST_CERT_NAME": "test_id_ed25519-cert.pub",
    "TERMEX_UI_TEST_CERT_TEXT": env["TERMEX_PLIST_CERT_TEXT"],
}
jump_host = env.get("TERMEX_PLIST_JUMP_HOST", "")
if jump_host:
    data.update({
        "TERMEX_UI_TEST_JUMP_HOST": jump_host,
        "TERMEX_UI_TEST_JUMP_USERNAME": env["TERMEX_PLIST_KEY_USER"],
        "TERMEX_UI_TEST_JUMP_NAME": "Termex Jump VM",
        "TERMEX_UI_TEST_JUMP_PORT": env["TERMEX_PLIST_JUMP_PORT"],
        "TERMEX_UI_TEST_JUMP_TARGET_HOST": env["TERMEX_PLIST_TARGET_HOST"],
        "TERMEX_UI_TEST_JUMP_TARGET_PORT": env["TERMEX_PLIST_TARGET_PORT"],
    })

# Create the file as 0600 from the start; the plist holds credentials.
fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "wb") as f:
    plistlib.dump(data, f)
PY

chmod 600 "$OUTPUT_PLIST"
echo "wrote $OUTPUT_PLIST"
