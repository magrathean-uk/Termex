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
: "${XCODE_DERIVED_DATA_PATH:?build-env.sh must define XCODE_DERIVED_DATA_PATH}"
: "${SWIFTPM_SHARED_CACHE:?build-env.sh must define SWIFTPM_SHARED_CACHE}"

DESTINATION="${TERMEX_UI_TEST_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro}"
if [[ "$DESTINATION" =~ ^id= ]]; then
  DESTINATION="platform=iOS Simulator,$DESTINATION"
fi
VM_LIST="${TERMEX_VM_LIST:-debian fedora alma opensuse}"
ARTIFACTS_DIR="${TERMEX_FEATURE_GATE_ARTIFACTS_DIR:-$ROOT/artifacts/full-feature-gate/$(date +%Y%m%d-%H%M%S)}"
TERMEX_VM_ROOT="${TERMEX_VM_ROOT:-${DEVDRIVE:-/Volumes/4TB/dev}/lab/termex-vms}"
LOGIN_JSON="${TERMEX_VM_LOGIN_JSON:-$TERMEX_VM_ROOT/login.json}"
XCODE_DERIVED_DATA_PATH="${TERMEX_XCODE_DERIVED_DATA_PATH:-$XCODE_DERIVED_DATA_PATH}"
# Package tests keep SwiftPM scratch and cache under the routed library root (BOLYKI_DEV_LIBS, the parent of
# SWIFTPM_SHARED_CACHE), never in ~/Library/Caches or the package .build folders. TERMEX_SWIFTPM_* override both.
SWIFTPM_LIBRARY_ROOT="${BOLYKI_DEV_LIBS:-$(dirname "$SWIFTPM_SHARED_CACHE")}"
TERMEX_SWIFTPM_BUILD_ROOT="${TERMEX_SWIFTPM_BUILD_ROOT:-$SWIFTPM_LIBRARY_ROOT/swiftpm-build/$(basename "$ROOT")}"
TERMEX_SWIFTPM_CACHE_PATH="${TERMEX_SWIFTPM_CACHE_PATH:-$SWIFTPM_LIBRARY_ROOT/swiftpm-cache}"
TERMEX_UI_TEST_TIMEOUT_SECONDS="${TERMEX_UI_TEST_TIMEOUT_SECONDS:-300}"
XCODEBUILD_FLAGS=(-jobs 4)
if [[ "${TERMEX_XCODEBUILD_QUIET:-0}" == "1" ]]; then
  XCODEBUILD_FLAGS+=("-quiet")
fi
if [[ "${TERMEX_COLLECT_TEST_DIAGNOSTICS:-never}" != "default" ]]; then
  XCODEBUILD_FLAGS+=("-collect-test-diagnostics" "${TERMEX_COLLECT_TEST_DIAGNOSTICS:-never}")
fi

cd "$ROOT"
mkdir -p "$ARTIFACTS_DIR" "$XCODE_DERIVED_DATA_PATH"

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

run_xcodebuild_once() {
  local log_file="$1"
  shift
  local timeout_seconds="${TERMEX_XCODEBUILD_TIMEOUT_SECONDS:-0}"
  local timeout_bin=""
  if [[ "$timeout_seconds" != "0" ]]; then
    timeout_bin="$(find_timeout_bin || true)"
  fi

  if [[ -n "$timeout_bin" ]]; then
    "$timeout_bin" "$timeout_seconds" xcodebuild "$@" 2>&1 | tee "$log_file"
  else
    xcodebuild "$@" 2>&1 | tee "$log_file"
  fi
  local status=${PIPESTATUS[0]}
  return "$status"
}

run_simulator_xcodebuild() {
  local attempts="${TERMEX_SIMULATOR_XCODEBUILD_ATTEMPTS:-3}"
  local attempt=1
  local status=0
  local log_file=""

  if ! [[ "$attempts" =~ ^[1-9][0-9]*$ ]]; then
    echo "TERMEX_SIMULATOR_XCODEBUILD_ATTEMPTS must be a positive integer." >&2
    return 2
  fi

  while (( attempt <= attempts )); do
    log_file="$(mktemp "$ARTIFACTS_DIR/ui-xcodebuild.log.XXXXXX")"
    set +e
    run_xcodebuild_once "$log_file" "$@"
    status=$?
    set -e

    if [[ "$status" -eq 0 ]]; then
      return 0
    fi

    if ! ([[ "$status" -eq 124 || "$status" -eq 137 ]] || grep -Eq 'TermexUITests\.xctrunner|FBSOpenApplicationServiceErrorDomain|Application info provider .* returned nil|NSMachErrorDomain|Mach error -308|server died|Simulator device failed to launch|test runner hung before establishing connection' "$log_file"); then
      return "$status"
    fi

    if (( attempt >= attempts )); then
      echo "Simulator runner failed after $attempts attempts. Last log: $log_file" >&2
      return "$status"
    fi

    if ! simulator_udid >/dev/null; then
      echo "Simulator recovery requires TERMEX_UI_TEST_DESTINATION with an explicit id=UUID. Last log: $log_file" >&2
      return "$status"
    fi
    echo "Simulator runner failed on attempt $attempt/$attempts; retrying after simulator restart. Log: $log_file" >&2
    prepare_simulator_after_shutdown
    attempt=$((attempt + 1))
  done

  return "$status"
}

reset_simulator_app_if_possible() {
  local udid=""
  if udid="$(simulator_udid)"; then
    xcrun simctl uninstall "$udid" com.magrathean.TermexApp >/dev/null 2>&1 || true
  fi
}

reset_simulator_app_if_possible
# The UI fixture registers Termex with StoreKit on the simulator. The hosted
# tests must follow it on the same device with the application still installed.
TERMEX_XCODEBUILD_TIMEOUT_SECONDS="$TERMEX_UI_TEST_TIMEOUT_SECONDS" \
  run_simulator_xcodebuild \
  "${XCODEBUILD_FLAGS[@]}" \
  -project Termex.xcodeproj \
  -scheme "Termex (Dev)" \
  -destination "$DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  -parallel-testing-enabled NO \
  -only-testing:TermexUITests/PaywallPurchaseUITests \
  test

TERMEX_UI_TESTING=1 TERMEX_UI_TEST_RESET=1 \
  TERMEX_XCODEBUILD_TIMEOUT_SECONDS="${TERMEX_APP_TEST_TIMEOUT_SECONDS:-600}" \
  run_simulator_xcodebuild \
  "${XCODEBUILD_FLAGS[@]}" \
  -project Termex.xcodeproj \
  -scheme "Termex (Dev)" \
  -destination "$DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  -parallel-testing-enabled NO \
  -only-testing:TermexTests \
  -skip-testing:TermexTests/SavedSSHOpenSSHPeerTests \
  test

run_package_tests() {
  local package="$1"
  shift
  swift test --package-path "$ROOT/Packages/$package" \
    --jobs "${TERMEX_SWIFTPM_JOBS:-4}" \
    --scratch-path "$TERMEX_SWIFTPM_BUILD_ROOT/$package" \
    --cache-path "$TERMEX_SWIFTPM_CACHE_PATH" "$@"
}

run_package_tests ConfigKit
run_package_tests TerminalKit
run_package_tests AgentKit
run_package_tests SSHCore
run_package_tests swift-nio-ssh

NON_LIVE_UI_TESTS=(
  "TermexUITests/AppLockUITests/testEnabledLockCoversColdLaunch"
  "TermexUITests/TermexUITests/testOnboardingImportsKeyInlineAndReachesFinish"
  "TermexUITests/TermexUITests/testOnboardingImportKeyPresentsDocumentPicker"
  "TermexUITests/TermexUITests/testAddServerImportKeyPresentsDocumentPicker"
  "TermexUITests/TermexUITests/testSettingsThemePickerShowsCuratedThemes"
  "TermexUITests/TermexUITests/testSettingsCoreControlsAndDiagnosticsOpen"
  "TermexUITests/TermexUITests/testOnboardingDemoModeSeedsFakeDataAndAvoidsLiveSSH"
  "TermexUITests/TermexUITests/testDemoTerminalTapTogglesKeyboardFocus"
  "TermexUITests/TermexUITests/testDemoTerminalCtrlModifierAppliesToTypedInput"
  "TermexUITests/TermexUITests/testTransferBadgeOpensTransfersSheetWhenSeeded"
  "TermexUITests/TermexUITests/testSnippetsAddEditDuplicateFlow"
  "TermexUITests/TermexUITests/testExtraKeyFunctionRowScrollAndModifierStates"
  "TermexUITests/TermexUITests/testPersistentTmuxToggleAppearsOnFinish"
)

run_non_live_ui() {
  local selectors=()
  local test_name
  for test_name in "$@"; do
    echo "==> Non-live UI: $test_name"
    selectors+=("-only-testing:$test_name")
  done
  if [[ "${TERMEX_UI_TEST_SHUTDOWN_BETWEEN:-1}" == "1" ]]; then
    prepare_simulator_after_shutdown
  fi
  TERMEX_XCODEBUILD_TIMEOUT_SECONDS="$TERMEX_UI_TEST_TIMEOUT_SECONDS" \
    run_simulator_xcodebuild \
    "${XCODEBUILD_FLAGS[@]}" \
    -project Termex.xcodeproj \
    -scheme "Termex (Dev)" \
    -destination "$DESTINATION" \
    -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
    -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
    -parallel-testing-enabled NO \
    "${selectors[@]}" \
    test
}

if [[ "${TERMEX_UI_TEST_BATCH:-0}" == "1" ]]; then
  run_non_live_ui "${NON_LIVE_UI_TESTS[@]}"
else
  for test_name in "${NON_LIVE_UI_TESTS[@]}"; do
    run_non_live_ui "$test_name"
  done
fi

TERMEX_VM_ROOT="$TERMEX_VM_ROOT" \
TERMEX_VM_LOGIN_JSON="$LOGIN_JSON" \
TERMEX_VM_LIST="$VM_LIST" \
TERMEX_VM_PREFLIGHT_REQUIRE_START_SCRIPT="${TERMEX_START_VM_FIXTURES:-1}" \
TERMEX_VM_PREFLIGHT_REQUIRE_PORTS=0 \
scripts/preflight_vm_fixtures.sh

if [[ "${TERMEX_START_VM_FIXTURES:-1}" == "1" ]]; then
  for vm in $VM_LIST; do
    "$TERMEX_VM_ROOT/bin/start_vm.sh" "$vm"
  done
fi

TERMEX_VM_ROOT="$TERMEX_VM_ROOT" \
TERMEX_VM_LOGIN_JSON="$LOGIN_JSON" \
TERMEX_VM_LIST="$VM_LIST" \
TERMEX_VM_PREFLIGHT_REQUIRE_START_SCRIPT=0 \
TERMEX_VM_PREFLIGHT_REQUIRE_PORTS=1 \
scripts/preflight_vm_fixtures.sh

TERMEX_XCODE_DERIVED_DATA_PATH="$XCODE_DERIVED_DATA_PATH" \
TERMEX_XCODEBUILD_QUIET="${TERMEX_XCODEBUILD_QUIET:-0}" \
TERMEX_VM_LIST="$VM_LIST" \
TERMEX_UI_TEST_SET=full \
TERMEX_VM_UI_ARTIFACTS_DIR="$ARTIFACTS_DIR/vm-ui" \
scripts/run_vm_matrix_ui_tests.sh

eval "$(
  python3 - "$LOGIN_JSON" $VM_LIST <<'PY'
import json
import shlex
import sys

login_json = sys.argv[1]
first_vm = sys.argv[2]
with open(login_json, encoding="utf-8") as f:
    matrix = json.load(f)

item = matrix[first_vm]
key = item["cert_logins"][1]
with open(key["key"], encoding="utf-8") as f:
    key_text = f.read()

values = {
    "TERMEX_UI_TEST_LIVE_HOST": item["host"],
    "TERMEX_UI_TEST_LIVE_PORT": str(item["port"]),
    "TERMEX_UI_TEST_LIVE_USERNAME": key["username"],
    "TERMEX_UI_TEST_KEY_TEXT": key_text,
}

for name, value in values.items():
    print(f"export {name}={shlex.quote(value)}")
PY
)"

echo "==> SFTP live matrix"
TERMEX_VM_LIST="$VM_LIST" TERMEX_SFTP_MATRIX_REQUIRED="${TERMEX_SFTP_MATRIX_REQUIRED:-1}" \
  run_package_tests SSHCore --filter "SFTPMatrixLiveTests|LiveSFTPIntegrationTests" \
  | tee "$ARTIFACTS_DIR/sftp-live.log"

echo "==> SFTP throughput summary"
grep -E "Test Case|SFTP elapsed" "$ARTIFACTS_DIR/sftp-live.log" \
  > "$ARTIFACTS_DIR/sftp-throughput.txt" || true
echo "SFTP artifacts: $ARTIFACTS_DIR/sftp-live.log"
