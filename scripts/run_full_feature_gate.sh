#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source /Users/bolyki/dev/source/build-env.sh

DESTINATION="${TERMEX_UI_TEST_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro}"
VM_LIST="${TERMEX_VM_LIST:-debian fedora alma opensuse}"
ARTIFACTS_DIR="${TERMEX_FEATURE_GATE_ARTIFACTS_DIR:-$ROOT/artifacts/full-feature-gate/$(date +%Y%m%d-%H%M%S)}"
TERMEX_VM_ROOT="${TERMEX_VM_ROOT:-/Users/bolyki/dev/test/termex-vms}"
LOGIN_JSON="${TERMEX_VM_LOGIN_JSON:-$TERMEX_VM_ROOT/login.json}"
XCODE_DERIVED_DATA_PATH="${TERMEX_XCODE_DERIVED_DATA_PATH:-$BOLYKI_DEV_LIBS/derived-data-termex}"
XCODEBUILD_FLAGS=()
if [[ "${TERMEX_XCODEBUILD_QUIET:-0}" == "1" ]]; then
  XCODEBUILD_FLAGS+=("-quiet")
fi
if [[ "${TERMEX_COLLECT_TEST_DIAGNOSTICS:-never}" != "default" ]]; then
  XCODEBUILD_FLAGS+=("-collect-test-diagnostics" "${TERMEX_COLLECT_TEST_DIAGNOSTICS:-never}")
fi

cd "$ROOT"
mkdir -p "$ARTIFACTS_DIR" "$XCODE_DERIVED_DATA_PATH"

run_simulator_xcodebuild() {
  local log_file="$ARTIFACTS_DIR/ui-xcodebuild-$(date +%s).log"
  local status
  set +e
  xcodebuild "$@" 2>&1 | tee "$log_file"
  status=${PIPESTATUS[0]}
  set -e

  if [[ "$status" -eq 0 ]]; then
    return 0
  fi

  if grep -Eq 'TermexUITests\.xctrunner|FBSOpenApplicationServiceErrorDomain|Application info provider .* returned nil' "$log_file"; then
    echo "Simulator launch failed; retrying once after simulator shutdown." >&2
    xcrun simctl shutdown all >/dev/null 2>&1 || true
    sleep 5
    xcodebuild "$@"
    return
  fi

  return "$status"
}

run_simulator_xcodebuild \
  "${XCODEBUILD_FLAGS[@]}" \
  -project Termex.xcodeproj \
  -scheme "Termex (Dev)" \
  -destination "$DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  -only-testing:TermexTests \
  test

(cd Packages/ConfigKit && swift test)
(cd Packages/TerminalKit && swift test)
(cd Packages/SSHCore && swift test)

NON_LIVE_UI_TESTS=(
  "TermexUITests/TermexUITests/testOnboardingImportsKeyInlineAndReachesFinish"
  "TermexUITests/TermexUITests/testOnboardingImportKeyPresentsDocumentPicker"
  "TermexUITests/TermexUITests/testAddServerImportKeyPresentsDocumentPicker"
  "TermexUITests/TermexUITests/testSettingsThemePickerShowsCuratedThemes"
  "TermexUITests/TermexUITests/testSettingsCoreControlsAndDiagnosticsOpen"
  "TermexUITests/TermexUITests/testOnboardingDemoModeSeedsFakeDataAndAvoidsLiveSSH"
  "TermexUITests/TermexUITests/testDemoTerminalTapTogglesKeyboardFocus"
  "TermexUITests/TermexUITests/testDemoTerminalCtrlModifierAppliesToTypedInput"
  "TermexUITests/TermexUITests/testTransferBadgeOpensTransfersSheetWhenSeeded"
  "TermexUITests/TermexUITests/testTransferProgressAccessibilityOpensDetailsWhenSeeded"
  "TermexUITests/TermexUITests/testSnippetsAddEditDuplicateFlow"
  "TermexUITests/TermexUITests/testExtraKeyFunctionRowScrollAndModifierStates"
  "TermexUITests/TermexUITests/testPersistentTmuxToggleAppearsOnFinish"
)

UI_ARGS=()
for test_name in "${NON_LIVE_UI_TESTS[@]}"; do
  UI_ARGS+=("-only-testing:$test_name")
done

run_simulator_xcodebuild \
  "${XCODEBUILD_FLAGS[@]}" \
  -project Termex.xcodeproj \
  -scheme "Termex (Dev)" \
  -destination "$DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  "${UI_ARGS[@]}" \
  test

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

TERMEX_XCODE_DERIVED_DATA_PATH="$XCODE_DERIVED_DATA_PATH" TERMEX_XCODEBUILD_QUIET="${TERMEX_XCODEBUILD_QUIET:-0}" TERMEX_VM_LIST="$VM_LIST" TERMEX_UI_TEST_SET=full scripts/run_vm_matrix_ui_tests.sh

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
  swift test --package-path Packages/SSHCore --filter "SFTPMatrixLiveTests|LiveSFTPIntegrationTests" \
  | tee "$ARTIFACTS_DIR/sftp-live.log"

echo "==> SFTP throughput summary"
grep -E "Test Case|SFTP elapsed" "$ARTIFACTS_DIR/sftp-live.log" \
  > "$ARTIFACTS_DIR/sftp-throughput.txt" || true
echo "SFTP artifacts: $ARTIFACTS_DIR/sftp-live.log"
