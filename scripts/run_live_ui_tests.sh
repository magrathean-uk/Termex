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

cd "$ROOT"

# The tests read each value from the environment first and from this file second.
CONFIG_PLIST="/tmp/termex-ui-test-config.plist"

# Prints the tests that can run with the present settings. A test without a jump
# host is left out, because the jump host is optional. Any other missing value stops
# the run here: xcodebuild would skip the test and still report success.
runnable_tests="$(python3 - "$CONFIG_PLIST" "${ONLY_TESTING[@]}" <<'PY'
import os
import plistlib
import sys
import time

path, tests = sys.argv[1], sys.argv[2:]
stored = {}
if os.path.exists(path):
    with open(path, "rb") as f:
        stored = plistlib.load(f)
    age = time.time() - os.path.getmtime(path)
    print(f"Using {path}, written {time.ctime(os.path.getmtime(path))}.", file=sys.stderr)
    if age > 2 * 24 * 3600:
        print("It is more than two days old, so its certificate has expired. Prepare the server again.", file=sys.stderr)


def has(name):
    return bool(os.environ.get(name) or stored.get(name))


live = ["TERMEX_UI_TEST_LIVE_HOST", "TERMEX_UI_TEST_LIVE_USERNAME"]
extra = {
    "testOnboardingConnectsWithPasswordAgainstLiveSSHWhenConfigured": [
        "TERMEX_UI_TEST_PASSWORD_HOST", "TERMEX_UI_TEST_PASSWORD_USERNAME", "TERMEX_UI_TEST_PASSWORD"],
    "testOnboardingConnectsWithOpenSSHCertificateWhenConfigured": [
        "TERMEX_UI_TEST_CERT_HOST", "TERMEX_UI_TEST_CERT_USERNAME",
        "TERMEX_UI_TEST_CERT_TEXT", "TERMEX_UI_TEST_CERT_KEY_TEXT"],
}
missing = set()
for test in tests:
    name = test.rsplit("/", 1)[-1]
    if name == "testSettingsThemePickerShowsCuratedThemes":
        print(test)
        continue
    missing.update(value for value in live + extra.get(name, []) if not has(value))
    if name == "testOnboardingConnectsThroughJumpHostWhenConfigured" and not (
            has("TERMEX_UI_TEST_JUMP_HOST") or has("TERMEX_UI_TEST_LIVE_JUMP_HOST")):
        print("Leaving out the jump host test: TERMEX_UI_TEST_JUMP_HOST is not set.", file=sys.stderr)
        continue
    print(test)
if missing:
    print("No live test ran. These settings are missing from the environment and from " + path + ":", file=sys.stderr)
    for value in sorted(missing):
        print("  " + value, file=sys.stderr)
    print("Run scripts/prepare_live_ssh_ui_fixture.sh, or export them.", file=sys.stderr)
    sys.exit(1)
PY
)"

ONLY_TESTING=()
ARGS=()
while IFS= read -r test_name; do
  ONLY_TESTING+=("$test_name")
  ARGS+=("-only-testing:$test_name")
done <<< "$runnable_tests"

# Xcode hands a variable to the test process only with this prefix.
for name in ${!TERMEX_UI_TEST_@}; do
  export "TEST_RUNNER_$name=${!name}"
done

RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/termex-live-ui.XXXXXX")"

run_ui_xcodebuild() {
  local attempt="$1"
  shift
  local status
  set +e
  xcodebuild -resultBundlePath "$RUN_DIR/attempt-$attempt.xcresult" "$@" 2>&1 | tee "$RUN_DIR/attempt-$attempt.log"
  status=${PIPESTATUS[0]}
  set -e
  if [[ "$status" -ne 0 ]]; then
    return "$status"
  fi
  ui_require_passed "$RUN_DIR/attempt-$attempt.xcresult" "${ONLY_TESTING[@]}"
}

XCODEBUILD_ARGS=(
  -project Termex.xcodeproj
  -scheme "Termex (Dev)"
  -destination "$DESTINATION"
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH"
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE"
  "${ARGS[@]}"
  test
)

status=0
run_ui_xcodebuild 1 "${XCODEBUILD_ARGS[@]}" || status=$?
if [[ "$status" -ne 0 ]] && ui_runner_launch_failed "$RUN_DIR/attempt-1.log"; then
  if [[ "$DESTINATION" =~ id=([^,]+) ]]; then
    echo "UI test runner launch failed in simulator; retrying once." >&2
    simulator_id="${BASH_REMATCH[1]}"
    xcrun simctl shutdown "$simulator_id" >/dev/null 2>&1 || true
    xcrun simctl boot "$simulator_id" >/dev/null 2>&1 || true
    xcrun simctl bootstatus "$simulator_id" -b >/dev/null 2>&1 || true
    status=0
    run_ui_xcodebuild 2 "${XCODEBUILD_ARGS[@]}" || status=$?
  else
    echo "Simulator recovery requires TERMEX_UI_TEST_DESTINATION with an explicit id=UUID." >&2
  fi
fi

if [[ "$status" -ne 0 ]]; then
  echo "Live UI tests failed. Logs and results: $RUN_DIR" >&2
  exit "$status"
fi
rm -rf "$RUN_DIR"
echo "Every requested UI test ran and passed (${#ONLY_TESTING[@]})."
