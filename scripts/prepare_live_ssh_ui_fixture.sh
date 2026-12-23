#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Prepare Termex live SSH UI test fixtures on one or two Linux VMs.

Use only machines that you own and can throw away. The script creates accounts,
trusts a certificate authority, and switches on password login and forwarding to
any destination. Run it again with --remove and the same settings to undo that.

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
  bash scripts/prepare_live_ssh_ui_fixture.sh --remove
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

REMOVE=0
if [[ "${1:-}" == "--remove" ]]; then
  REMOVE=1
elif [[ $# -gt 0 ]]; then
  echo "unknown argument: $1" >&2
  usage >&2
  exit 2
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
SUDO_CMD="${TERMEX_TEST_SUDO-sudo}"
OUTPUT_PLIST="${TERMEX_TEST_OUTPUT_PLIST:-/tmp/termex-ui-test-config.plist}"
FIXTURE_DIR="${TERMEX_TEST_FIXTURE_DIR:-/tmp/termex-live-ssh-fixture}"

mkdir -p "$FIXTURE_DIR"
chmod 700 "$FIXTURE_DIR"

KEY_PATH="$FIXTURE_DIR/test_id_ed25519"
CA_PATH="$FIXTURE_DIR/termex_ui_user_ca"
KNOWN_HOSTS="$FIXTURE_DIR/known_hosts"
PASSWORD_FILE="$FIXTURE_DIR/password.txt"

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

# Sent before each remote script on standard input. In the ssh command, the
# password would show in the process lists of both machines.
remote_settings() {
  printf 'TERMEX_KEY_USER=%q\n' "$KEY_USER"
  printf 'TERMEX_PASSWORD_USER=%q\n' "$PASSWORD_USER"
  printf 'TERMEX_CERT_USER=%q\n' "$CERT_USER"
  printf 'TERMEX_SUDO=%q\n' "$SUDO_CMD"
  cat <<'REMOTE'
set -euo pipefail

CONF=/etc/ssh/sshd_config.d/99-termex-ui-test.conf
CA_FILE=/etc/ssh/termex_ui_test_user_ca.pub
# What this script added, so that --remove takes away nothing else.
STATE=/etc/ssh/termex_ui_test_state

run_privileged() {
  if [[ -n "$TERMEX_SUDO" ]]; then
    $TERMEX_SUDO "$@"
  else
    "$@"
  fi
}

recorded() {
  run_privileged grep -qxF "$1" "$STATE" 2>/dev/null
}

record() {
  recorded "$1" || printf '%s\n' "$1" | run_privileged tee -a "$STATE" >/dev/null
}

restart_sshd() {
  if command -v systemctl >/dev/null 2>&1; then
    run_privileged systemctl restart sshd 2>/dev/null || run_privileged systemctl restart ssh 2>/dev/null
  else
    run_privileged service ssh restart 2>/dev/null || run_privileged service sshd restart 2>/dev/null
  fi
}
REMOTE
}

unconfigure_vm() {
  echo "==> Removing the test setup from $1"
  { remote_settings; cat <<'REMOTE'; } | remote "$1" "$2" "$3" "bash -s"

# A function is read completely before it runs, so no command can swallow the
# rest of the script from standard input.
unconfigure() {
# Close the logins first, then remove the accounts.
run_privileged rm -f "$CONF" "$CA_FILE"
if recorded include; then
  run_privileged sed -i '\|^Include /etc/ssh/sshd_config\.d/\*\.conf$|d' /etc/ssh/sshd_config
fi
if ! restart_sshd; then
  echo "Could not restart the SSH server. Restart it, then run --remove again." >&2
  exit 1
fi

failed=0
for user in "$TERMEX_KEY_USER" "$TERMEX_PASSWORD_USER" "$TERMEX_CERT_USER"; do
  id -u "$user" >/dev/null 2>&1 || continue
  if ! recorded "user $user"; then
    echo "Left in place: account $user, which this script has no record of creating."
    continue
  fi
  run_privileged pkill -KILL -u "$user" 2>/dev/null || true
  if run_privileged userdel -r "$user"; then
    echo "Removed: account $user and its home folder"
  else
    echo "Could not remove account $user." >&2
    failed=1
  fi
done
if [[ "$failed" -ne 0 ]]; then
  exit 1
fi
run_privileged rm -f "$STATE"
echo "Removed: $CONF, $CA_FILE"
echo "Left in place: tmux, if it was installed for the tests."
}
unconfigure </dev/null
REMOTE
}

if [[ "$REMOVE" == "1" ]]; then
  unconfigure_vm "$TARGET_HOST" "$PROVISION_USER" "$TARGET_PORT"
  if [[ -n "$JUMP_HOST" ]]; then
    unconfigure_vm "$JUMP_HOST" "$JUMP_PROVISION_USER" "$JUMP_PORT"
  fi
  rm -f "$OUTPUT_PLIST" "$KEY_PATH" "$KEY_PATH.pub" "$KEY_PATH-cert.pub" "$CA_PATH" "$CA_PATH.pub" "$PASSWORD_FILE" "$KNOWN_HOSTS"
  rmdir "$FIXTURE_DIR" 2>/dev/null || true
  echo "removed $OUTPUT_PLIST and the local test keys"
  exit 0
fi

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

configure_vm() {
  local host="$1"
  local user="$2"
  local port="$3"

  {
    remote_settings
    printf 'TERMEX_PASSWORD=%q\n' "$PASSWORD_TEXT"
    printf 'TERMEX_PUBLIC_KEY=%q\n' "$PUBLIC_KEY_TEXT"
    printf 'TERMEX_CA_PUBLIC_KEY=%q\n' "$CA_PUBLIC_KEY_TEXT"
    cat <<'REMOTE'

configure() {
run_privileged install -d -m 755 /etc/ssh
run_privileged touch "$STATE"
run_privileged chmod 600 "$STATE"

ensure_user() {
  local user="$1"
  if ! id -u "$user" >/dev/null 2>&1; then
    record "user $user"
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

printf '%s\n' "$TERMEX_CA_PUBLIC_KEY" | run_privileged tee "$CA_FILE" >/dev/null
run_privileged chmod 644 "$CA_FILE"

if [[ ! -d /etc/ssh/sshd_config.d ]]; then
  run_privileged mkdir -p /etc/ssh/sshd_config.d
  if ! run_privileged grep -q '^Include /etc/ssh/sshd_config.d/\*.conf' /etc/ssh/sshd_config 2>/dev/null; then
    record include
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

restart_sshd || true

echo "Changed on this machine: $CONF, $CA_FILE, $STATE"
for user in "$TERMEX_KEY_USER" "$TERMEX_PASSWORD_USER" "$TERMEX_CERT_USER"; do
  if recorded "user $user"; then
    echo "Test account: $user"
  else
    echo "Test account: $user (it existed before: its login was changed, and --remove keeps the account)"
  fi
done
}
configure </dev/null
REMOTE
  } | remote "$host" "$user" "$port" "bash -s"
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
echo "The server now accepts password logins. Undo everything with: bash scripts/prepare_live_ssh_ui_fixture.sh --remove"
