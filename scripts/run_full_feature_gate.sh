#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source /Users/bolyki/dev/source/build-env.sh

DESTINATION="${TERMEX_UI_TEST_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro}"
VM_LIST="${TERMEX_VM_LIST:-debian fedora alma opensuse}"
ARTIFACTS_DIR="${TERMEX_FEATURE_GATE_ARTIFACTS_DIR:-$ROOT/artifacts/full-feature-gate/$(date +%Y%m%d-%H%M%S)}"
XCODEBUILD_FLAGS=()
if [[ "${TERMEX_XCODEBUILD_QUIET:-0}" == "1" ]]; then
  XCODEBUILD_FLAGS+=("-quiet")
fi
if [[ "${TERMEX_COLLECT_TEST_DIAGNOSTICS:-never}" != "default" ]]; then
  XCODEBUILD_FLAGS+=("-collect-test-diagnostics" "${TERMEX_COLLECT_TEST_DIAGNOSTICS:-never}")
fi

cd "$ROOT"
mkdir -p "$ARTIFACTS_DIR"

xcodebuild \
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
  "TermexUITests/TermexUITests/testOnboardingDemoModeSeedsFakeDataAndAvoidsLiveSSH"
  "TermexUITests/TermexUITests/testDemoTerminalTapTogglesKeyboardFocus"
  "TermexUITests/TermexUITests/testDemoTerminalCtrlModifierAppliesToTypedInput"
  "TermexUITests/TermexUITests/testSnippetsAddEditDuplicateFlow"
  "TermexUITests/TermexUITests/testExtraKeyFunctionRowScrollAndModifierStates"
  "TermexUITests/TermexUITests/testPersistentTmuxToggleAppearsOnFinish"
)

UI_ARGS=()
for test_name in "${NON_LIVE_UI_TESTS[@]}"; do
  UI_ARGS+=("-only-testing:$test_name")
done

xcodebuild \
  "${XCODEBUILD_FLAGS[@]}" \
  -project Termex.xcodeproj \
  -scheme "Termex (Dev)" \
  -destination "$DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  "${UI_ARGS[@]}" \
  test

TERMEX_XCODEBUILD_QUIET="${TERMEX_XCODEBUILD_QUIET:-0}" TERMEX_VM_LIST="$VM_LIST" TERMEX_UI_TEST_SET=full scripts/run_vm_matrix_ui_tests.sh

echo "==> SFTP live matrix"
TERMEX_VM_LIST="$VM_LIST" TERMEX_SFTP_MATRIX_REQUIRED="${TERMEX_SFTP_MATRIX_REQUIRED:-1}" \
  swift test --package-path Packages/SSHCore --filter "SFTPMatrixLiveTests|LiveSFTPIntegrationTests" \
  | tee "$ARTIFACTS_DIR/sftp-live.log"

echo "==> SFTP throughput summary"
grep -E "Test Case|SFTP elapsed" "$ARTIFACTS_DIR/sftp-live.log" \
  > "$ARTIFACTS_DIR/sftp-throughput.txt" || true
echo "SFTP artifacts: $ARTIFACTS_DIR/sftp-live.log"
