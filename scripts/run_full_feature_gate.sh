#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source /Users/bolyki/dev/source/build-env.sh

DESTINATION="${TERMEX_UI_TEST_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro}"
VM_LIST="${TERMEX_VM_LIST:-debian fedora alma opensuse}"

cd "$ROOT"

xcodebuild \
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
  "TermexUITests/TermexUITests/testOnboardingImportsKeyInlineAndReachesReview"
  "TermexUITests/TermexUITests/testOnboardingImportKeyPresentsDocumentPicker"
  "TermexUITests/TermexUITests/testAddServerImportKeyPresentsDocumentPicker"
  "TermexUITests/TermexUITests/testSettingsThemePickerShowsCuratedThemes"
  "TermexUITests/TermexUITests/testOnboardingDemoModeSeedsFakeDataAndAvoidsLiveSSH"
  "TermexUITests/TermexUITests/testDemoTerminalTapTogglesKeyboardFocus"
  "TermexUITests/TermexUITests/testDemoTerminalCtrlModifierAppliesToTypedInput"
  "TermexUITests/TermexUITests/testSnippetsAddEditDuplicateFlow"
  "TermexUITests/TermexUITests/testExtraKeyFunctionRowScrollAndModifierStates"
  "TermexUITests/TermexUITests/testPersistentTmuxToggleAppearsOnReview"
)

UI_ARGS=()
for test_name in "${NON_LIVE_UI_TESTS[@]}"; do
  UI_ARGS+=("-only-testing:$test_name")
done

xcodebuild \
  -project Termex.xcodeproj \
  -scheme "Termex (Dev)" \
  -destination "$DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  "${UI_ARGS[@]}" \
  test

TERMEX_VM_LIST="$VM_LIST" TERMEX_UI_TEST_SET=full scripts/run_vm_matrix_ui_tests.sh
