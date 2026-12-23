#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
default_build_env="$ROOT/../build-env.sh"
if [[ -f "$ROOT/build-env.sh" ]]; then
  default_build_env="$ROOT/build-env.sh"
fi
build_env_path="${TERMEX_BUILD_ENV:-${TERMEX_BUILD_ENV_PATH:-$default_build_env}}"
if [[ ! -f "$build_env_path" ]]; then
  echo "Missing required build environment: $build_env_path" >&2
  exit 1
fi
source "$build_env_path"
# shellcheck source=scripts/ui_test_common.sh
source "$ROOT/scripts/ui_test_common.sh"
: "${XCODE_DERIVED_DATA_PATH:?build-env.sh must define XCODE_DERIVED_DATA_PATH}"
: "${SWIFTPM_SHARED_CACHE:?build-env.sh must define SWIFTPM_SHARED_CACHE}"
umask 077

TERMEX_VM_ROOT="${TERMEX_VM_ROOT:-${DEVDRIVE:-/Volumes/4TB/dev}/lab/termex-vms}"
LOGIN_JSON="${TERMEX_VM_LOGIN_JSON:-$TERMEX_VM_ROOT/login.json}"
DESTINATION="${TERMEX_UI_TEST_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro}"
if [[ "$DESTINATION" =~ ^id= ]]; then
  DESTINATION="platform=iOS Simulator,$DESTINATION"
fi
VM_LIST="${TERMEX_VM_LIST:-debian fedora alma opensuse}"
TEST_SET="${TERMEX_UI_TEST_SET:-full}"
PREPARE_PLAIN_KEYS="${TERMEX_VM_PREPARE_PLAIN_KEYS:-1}"
PREPARE_TMUX="${TERMEX_VM_PREPARE_TMUX:-1}"
XCODE_DERIVED_DATA_PATH="${TERMEX_XCODE_DERIVED_DATA_PATH:-$XCODE_DERIVED_DATA_PATH}"
TERMEX_UI_TEST_TIMEOUT_SECONDS="${TERMEX_UI_TEST_TIMEOUT_SECONDS:-300}"
# TERMEX_UI_TEST_STRICT=1 is for releases: a failed test is not tried again.
if [[ "${TERMEX_UI_TEST_STRICT:-0}" == "1" ]]; then
  TERMEX_UI_TEST_RETRY_ON_FAILURE=0
fi
TERMEX_UI_TEST_RETRY_ON_FAILURE="${TERMEX_UI_TEST_RETRY_ON_FAILURE:-1}"
ARTIFACTS_DIR="${TERMEX_VM_UI_ARTIFACTS_DIR:-$ROOT/artifacts/vm-ui-matrix/$(date +%Y%m%d-%H%M%S)}"
XCODEBUILD_FLAGS=()
if [[ "${TERMEX_XCODEBUILD_QUIET:-0}" == "1" ]]; then
  XCODEBUILD_FLAGS+=("-quiet")
fi
if [[ "${TERMEX_COLLECT_TEST_DIAGNOSTICS:-never}" != "default" ]]; then
  XCODEBUILD_FLAGS+=("-collect-test-diagnostics" "${TERMEX_COLLECT_TEST_DIAGNOSTICS:-never}")
fi

if [[ -n "${TERMEX_UI_TEST_ONLY:-}" ]]; then
  read -r -a ONLY_TESTING <<< "$TERMEX_UI_TEST_ONLY"
else
  case "$TEST_SET" in
    smoke)
      ONLY_TESTING=(
      "TermexUITests/TermexUITests/testOnboardingCreatesServerAgainstLiveSSHWhenConfigured"
      "TermexUITests/TermexUITests/testOnboardingConnectsWithPasswordAgainstLiveSSHWhenConfigured"
      "TermexUITests/TermexUITests/testOnboardingConnectsWithOpenSSHCertificateWhenConfigured"
      )
      ;;
    full)
      ONLY_TESTING=("${UI_LIVE_TESTS[@]}")
      ;;
    *)
      echo "unknown TERMEX_UI_TEST_SET=$TEST_SET" >&2
      exit 2
      ;;
  esac
fi

cd "$ROOT"
mkdir -p "$XCODE_DERIVED_DATA_PATH" "$ARTIFACTS_DIR"
UI_RETRY_LOG="${TERMEX_UI_RETRY_LOG:-$ARTIFACTS_DIR/retried-tests.txt}"
touch "$UI_RETRY_LOG"

TERMEX_VM_ROOT="$TERMEX_VM_ROOT" \
TERMEX_VM_LOGIN_JSON="$LOGIN_JSON" \
TERMEX_VM_LIST="$VM_LIST" \
TERMEX_VM_PREFLIGHT_REQUIRE_START_SCRIPT=0 \
TERMEX_VM_PREFLIGHT_REQUIRE_PORTS=1 \
scripts/preflight_vm_fixtures.sh

find_timeout_bin() {
  if [[ -n "${TERMEX_XCODEBUILD_TIMEOUT_BIN:-}" ]]; then
    printf '%s\n' "$TERMEX_XCODEBUILD_TIMEOUT_BIN"
    return 0
  fi
  if command -v timeout >/dev/null 2>&1; then
    command -v timeout
    return 0
  fi
  if command -v gtimeout >/dev/null 2>&1; then
    command -v gtimeout
    return 0
  fi
  return 1
}

slugify() {
  printf '%s' "$1" | tr '/[] ' '____' | tr -cd 'A-Za-z0-9_.-'
}

simulator_udid() {
  if [[ "$DESTINATION" =~ id=([^,]+) ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

prepare_simulator_after_shutdown() {
  local udid=""
  if udid="$(simulator_udid)"; then
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    sleep 2
    xcrun simctl boot "$udid" >/dev/null 2>&1 || true
    xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1 || true
    sleep "${TERMEX_UI_TEST_POST_BOOT_SLEEP:-2}"
  else
    echo "Skipping simulator restart: set TERMEX_UI_TEST_DESTINATION to an explicit id=UUID to restart only the test device." >&2
  fi
}

run_ui_xcodebuild_once() {
  local log_file="$1"
  shift
  local status
  local timeout_bin=""
  if [[ "$TERMEX_UI_TEST_TIMEOUT_SECONDS" != "0" ]]; then
    timeout_bin="$(find_timeout_bin || true)"
  fi

  set +e
  if [[ -n "$timeout_bin" ]]; then
    "$timeout_bin" "$TERMEX_UI_TEST_TIMEOUT_SECONDS" xcodebuild "$@" 2>&1 | tee "$log_file"
  else
    xcodebuild "$@" 2>&1 | tee "$log_file"
  fi
  status=${PIPESTATUS[0]}
  return "$status"
}

run_ui_xcodebuild() {
  local vm="$1"
  local test_name="$2"
  shift 2
  local vm_slug
  local test_slug
  vm_slug="$(slugify "$vm")"
  test_slug="$(slugify "$test_name")"
  local attempt=1
  local status=0
  local log_file=""
  local reason=""

  while true; do
    log_file="$(mktemp "$ARTIFACTS_DIR/${vm_slug}-${test_slug}.attempt-${attempt}.log.XXXXXX")"
    set +e
    LAST_RESULT_BUNDLE="$log_file.xcresult"
    run_ui_xcodebuild_once "$log_file" -resultBundlePath "$LAST_RESULT_BUNDLE" "$@"
    status=$?
    set -e

    if [[ "$status" -eq 0 ]]; then
      if (( attempt > 1 )); then
        ui_record_retry "$vm: $test_name" "$attempt" "$reason"
      fi
      return 0
    fi

    local max_attempts=1
    reason="UI test failed: $(ui_failed_tests "$log_file")"
    if ui_runner_launch_failed "$log_file"; then
      max_attempts="${TERMEX_VM_UI_RUNNER_ATTEMPTS:-3}"
      reason="UI test runner launch failed in simulator"
    elif [[ "$TERMEX_UI_TEST_RETRY_ON_FAILURE" == "1" ]]; then
      max_attempts="${TERMEX_VM_UI_TEST_ATTEMPTS:-2}"
    fi

    if (( attempt >= max_attempts )); then
      echo "$reason after $attempt attempt(s). Last log: $log_file" >&2
      return "$status"
    fi

    if ! simulator_udid >/dev/null; then
      echo "Simulator recovery requires TERMEX_UI_TEST_DESTINATION with an explicit id=UUID. Last log: $log_file" >&2
      return "$status"
    fi
    echo "$reason on attempt $attempt/$max_attempts; retrying after simulator restart. Log: $log_file" >&2
    prepare_simulator_after_shutdown
    attempt=$((attempt + 1))
  done
}

reset_simulator_app_if_possible() {
  if [[ "$DESTINATION" =~ id=([^,]+) ]]; then
    xcrun simctl uninstall "${BASH_REMATCH[1]}" com.magrathean.TermexApp >/dev/null 2>&1 || true
  fi
}

run_vm_ui_group() {
  local vm="$1"
  local label="$2"
  shift 2
  local selectors=()
  local test_name
  for test_name in "$@"; do
    echo "--- $vm: $test_name"
    selectors+=("-only-testing:$test_name")
  done
  reset_simulator_app_if_possible
  run_ui_xcodebuild "$vm" "$label" \
    "${XCODEBUILD_FLAGS[@]}" \
    -project Termex.xcodeproj \
    -scheme "Termex (Dev)" \
    -destination "$DESTINATION" \
    -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
    -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
    -parallel-testing-enabled NO \
    "${selectors[@]}" \
    test
  ui_require_passed "$LAST_RESULT_BUNDLE" "$@"
}

# The file holds the login of one machine. Without it no later run can use old settings.
CONFIG_PLIST="/tmp/termex-ui-test-config.plist"
trap 'rm -f "$CONFIG_PLIST"' EXIT

for vm in $VM_LIST; do
  echo "=== Termex VM UI matrix: $vm ==="
  # Nothing of the previous machine may reach this one. The settings are assigned
  # before eval, because a failure inside eval's argument does not stop the script.
  rm -f "$CONFIG_PLIST"
  unset ${!TERMEX_UI_TEST_LIVE_@} ${!TERMEX_UI_TEST_KEY_@} ${!TERMEX_UI_TEST_PASSWORD@} \
    ${!TERMEX_UI_TEST_CERT_@} ${!TERMEX_UI_TEST_JUMP_@} ${!TERMEX_VM_KEY_@} TERMEX_VM_ROOT_PASSWORD
  vm_exports="$(
    python3 - "$LOGIN_JSON" "$vm" "$CONFIG_PLIST" <<'PY'
import json
import os
import plistlib
import shlex
import sys

login_json, vm, config_plist = sys.argv[1:4]
with open(login_json, encoding="utf-8") as f:
    matrix = json.load(f)

item = matrix[vm]
password = item["password_logins"][1]
root = item["password_logins"][0]
cert = item["cert_logins"][0]
key = item["cert_logins"][1]

def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()

values = {
    "TERMEX_UI_TEST_LIVE_HOST": item["host"],
    "TERMEX_UI_TEST_LIVE_PORT": str(item["port"]),
    "TERMEX_UI_TEST_LIVE_USERNAME": key["username"],
    "TERMEX_UI_TEST_LIVE_NAME": f"{item['name']} key",
    "TERMEX_UI_TEST_KEY_NAME": f"{vm}-user3",
    "TERMEX_UI_TEST_KEY_TEXT": read(key["key"]),
    "TERMEX_UI_TEST_PASSWORD_HOST": item["host"],
    "TERMEX_UI_TEST_PASSWORD_PORT": str(item["port"]),
    "TERMEX_UI_TEST_PASSWORD_USERNAME": password["username"],
    "TERMEX_UI_TEST_PASSWORD": password["password"],
    "TERMEX_UI_TEST_PASSWORD_NAME_FOR_SERVER": f"{item['name']} password",
    "TERMEX_UI_TEST_CERT_HOST": item["host"],
    "TERMEX_UI_TEST_CERT_PORT": str(item["port"]),
    "TERMEX_UI_TEST_CERT_USERNAME": cert["username"],
    "TERMEX_UI_TEST_CERT_NAME_FOR_SERVER": f"{item['name']} cert",
    "TERMEX_UI_TEST_CERT_KEY_NAME": f"{vm}-user2",
    "TERMEX_UI_TEST_CERT_KEY_TEXT": read(cert["key"]),
    "TERMEX_UI_TEST_CERT_NAME": f"{vm}-user2-cert",
    "TERMEX_UI_TEST_CERT_TEXT": read(cert["cert"]),
    "TERMEX_UI_TEST_JUMP_HOST": item["host"],
    "TERMEX_UI_TEST_JUMP_PORT": str(item["port"]),
    "TERMEX_UI_TEST_JUMP_USERNAME": key["username"],
    "TERMEX_UI_TEST_JUMP_NAME": f"{item['name']} jump",
    "TERMEX_UI_TEST_JUMP_TARGET_HOST": "127.0.0.1",
    "TERMEX_UI_TEST_JUMP_TARGET_PORT": str(item["guest_ssh_port"]),
    "TERMEX_VM_KEY_PATH": key["key"],
    "TERMEX_VM_KEY_USERNAME": key["username"],
    "TERMEX_VM_ROOT_PASSWORD": root["password"],
}

for k, v in values.items():
    print(f"export {k}={shlex.quote(v)}")

fd = os.open(config_plist, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "wb") as f:
    plistlib.dump(values, f)
PY
  )"
  eval "$vm_exports"

  root_ssh() {
    sshpass -p "$TERMEX_VM_ROOT_PASSWORD" ssh \
      -o PubkeyAuthentication=no \
      -o PreferredAuthentications=password \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/tmp/termex-vm-matrix-known-hosts \
      -p "$TERMEX_UI_TEST_LIVE_PORT" \
      "root@$TERMEX_UI_TEST_LIVE_HOST" \
      "$@"
  }

  root_ssh 'set -e
    mkdir -p /etc/ssh/sshd_config.d
    if ! grep -Rqs "^[[:space:]]*Subsystem[[:space:]]\+sftp" /etc/ssh/sshd_config /etc/ssh/sshd_config.d; then
      cat > /etc/ssh/sshd_config.d/98-termex-sftp.conf <<'"'"'TERMEX_SFTP'"'"'
Subsystem sftp internal-sftp
TERMEX_SFTP
      systemctl restart ssh.service 2>/dev/null || true
      systemctl restart sshd.service 2>/dev/null || true
      service ssh restart 2>/dev/null || true
      service sshd restart 2>/dev/null || true
    fi'

  if [[ "$PREPARE_PLAIN_KEYS" == "1" ]]; then
    public_key="$(ssh-keygen -y -f "$TERMEX_VM_KEY_PATH")"
    public_key_b64="$(printf '%s' "$public_key" | base64)"
    root_ssh \
      "user='$TERMEX_VM_KEY_USERNAME'; key=\"\$(printf '%s' '$public_key_b64' | base64 -d)\"; home=\"\$(getent passwd \"\$user\" | cut -d: -f6)\"; install -d -m 700 -o \"\$user\" -g \"\$user\" \"\$home/.ssh\"; touch \"\$home/.ssh/authorized_keys\"; chown \"\$user:\$user\" \"\$home/.ssh/authorized_keys\"; chmod 600 \"\$home/.ssh/authorized_keys\"; grep -qxF \"\$key\" \"\$home/.ssh/authorized_keys\" || printf '%s\n' \"\$key\" >> \"\$home/.ssh/authorized_keys\""
  fi

  if [[ "$PREPARE_TMUX" == "1" ]]; then
    root_ssh 'set -e
      valid_tmux() { command -v tmux >/dev/null 2>&1 && tmux -V 2>/dev/null | grep -Eq "^tmux[[:space:]]+"; }
      if command -v tmux >/dev/null 2>&1 && ! tmux -V 2>/dev/null | grep -Eq "^tmux[[:space:]]+"; then
        rm -f "$(command -v tmux)"
      fi
      if ! valid_tmux; then
        . /etc/os-release
        case "$ID" in
          debian|ubuntu)
            apt-get update -qq
            DEBIAN_FRONTEND=noninteractive apt-get install -y tmux
            ;;
          fedora|almalinux|rocky|rhel|centos)
            dnf install -y tmux
            ;;
          opensuse*|suse|sles)
            zypper --non-interactive refresh
            zypper --non-interactive install tmux
            ;;
          *)
            echo "unsupported distro for tmux install: $ID" >&2
            exit 2
            ;;
        esac
      fi
      install -d -m 1777 /run/tmux
      valid_tmux'
  fi

  if [[ "${TERMEX_UI_TEST_BATCH:-0}" == "1" ]]; then
    run_vm_ui_group "$vm" "batch" "${ONLY_TESTING[@]}"
  else
    for test_name in "${ONLY_TESTING[@]}"; do
      run_vm_ui_group "$vm" "$test_name" "$test_name"
    done
  fi
done

ui_print_retry_summary
