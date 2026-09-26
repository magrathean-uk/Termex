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
TEST_SET="${TERMEX_UI_TEST_SET:-full}"

case "$TEST_SET" in
  smoke)
    ONLY_TESTING=(
      "TermexUITests/TermexUITests/testOnboardingCreatesServerAgainstLiveSSHWhenConfigured"
      "TermexUITests/TermexUITests/testOnboardingConnectsWithPasswordAgainstLiveSSHWhenConfigured"
      "TermexUITests/TermexUITests/testOnboardingBadPasswordDoesNotCrashAgainstLiveSSH"
      "TermexUITests/TermexUITests/testSettingsThemePickerShowsCuratedThemes"
    )
    ;;
  full)
    ONLY_TESTING=(
      "TermexUITests/TermexUITests/testOnboardingCreatesServerAgainstLiveSSHWhenConfigured"
      "TermexUITests/TermexUITests/testOnboardingConnectsWithPasswordAgainstLiveSSHWhenConfigured"
      "TermexUITests/TermexUITests/testOnboardingAllowsSlowHostTrustAndDisconnectsFromTerminalWhenConfigured"
      "TermexUITests/TermexUITests/testOnboardingBadPasswordDoesNotCrashAgainstLiveSSH"
      "TermexUITests/TermexUITests/testOnboardingCreatesPersistentTmuxSessionAgainstLiveSSHWhenConfigured"
      "TermexUITests/TermexUITests/testPersistentTmuxSessionRestoresAfterRelaunchWhenConfigured"
      "TermexUITests/TermexUITests/testOnboardingConnectsWithOpenSSHCertificateWhenConfigured"
      "TermexUITests/TermexUITests/testOnboardingConnectsThroughJumpHostWhenConfigured"
      "TermexUITests/TermexUITests/testManualLocalPortForwardStartsAgainstLiveSSHWhenConfigured"
      "TermexUITests/TermexUITests/testSettingsThemePickerShowsCuratedThemes"
    )
    ;;
  *)
    echo "unknown TERMEX_UI_TEST_SET=$TEST_SET" >&2
    exit 2
    ;;
esac

ARGS=()
for test_name in "${ONLY_TESTING[@]}"; do
  ARGS+=("-only-testing:$test_name")
done

cd "$ROOT"

run_ui_xcodebuild() {
  local log_file
  log_file="$(mktemp -t termex-ui-xcodebuild.XXXXXX.log)"
  local status
  set +e
  xcodebuild "$@" 2>&1 | tee "$log_file"
  status=${PIPESTATUS[0]}
  set -e

  if [[ "$status" -eq 0 ]]; then
    rm -f "$log_file"
    return 0
  fi

  if grep -Eq 'TermexUITests\.xctrunner|FBSOpenApplicationServiceErrorDomain|Application info provider .* returned nil' "$log_file"; then
    if [[ "$DESTINATION" =~ id=([^,]+) ]]; then
      echo "UI test runner launch failed in simulator; retrying once." >&2
      rm -f "$log_file"
      local simulator_id="${BASH_REMATCH[1]}"
      xcrun simctl shutdown "$simulator_id" >/dev/null 2>&1 || true
      xcrun simctl boot "$simulator_id" >/dev/null 2>&1 || true
      xcrun simctl bootstatus "$simulator_id" -b >/dev/null 2>&1 || true
    else
      echo "Simulator recovery requires TERMEX_UI_TEST_DESTINATION with an explicit id=UUID. Last log: $log_file" >&2
      return "$status"
    fi
    xcodebuild "$@"
    return
  fi

  rm -f "$log_file"
  return "$status"
}

run_ui_xcodebuild \
  -project Termex.xcodeproj \
  -scheme "Termex (Dev)" \
  -destination "$DESTINATION" \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  "${ARGS[@]}" \
  test
