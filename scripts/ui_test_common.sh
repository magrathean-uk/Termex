#!/usr/bin/env bash
# Shared by the UI test scripts. Source it; it runs nothing by itself.
# Written for the bash 3.2 of macOS.

# These need a real server. Everything that is in neither list runs in the full gate.
UI_LIVE_TESTS=(
  "TermexUITests/TermexUITests/testOnboardingCreatesServerAgainstLiveSSHWhenConfigured"
  "TermexUITests/TermexUITests/testOnboardingConnectsWithPasswordAgainstLiveSSHWhenConfigured"
  "TermexUITests/TermexUITests/testOnboardingConnectsWithOpenSSHCertificateWhenConfigured"
  "TermexUITests/TermexUITests/testOnboardingConnectsThroughJumpHostWhenConfigured"
  "TermexUITests/TermexUITests/testManualLocalPortForwardStartsAgainstLiveSSHWhenConfigured"
  "TermexUITests/TermexUITests/testOnboardingBadPasswordDoesNotCrashAgainstLiveSSH"
  "TermexUITests/TermexUITests/testOnboardingAllowsSlowHostTrustAndDisconnectsFromTerminalWhenConfigured"
  "TermexUITests/TermexUITests/testOnboardingCreatesPersistentTmuxSessionAgainstLiveSSHWhenConfigured"
  "TermexUITests/TermexUITests/testPersistentTmuxSessionRestoresAfterRelaunchWhenConfigured"
  "TermexUITests/TermexUITests/testWorkspacePaneCloseDisconnectsAgainstLiveSSHWhenConfigured"
)

# These write pictures and skip themselves without an output folder.
UI_SCREENSHOT_TESTS=(
  "TermexUITests/MarketingScreenshotTests/testMarketingScreenshots"
  "TermexUITests/MarketingScreenshotTests/testAppStoreScreenshots"
)

ui_test_common_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Prints "Target/Class/test live|plain" for every test method in the UI test
# folder. "live" means that the method can skip itself without a server.
ui_scan_tests() {
  awk '
    function flush() { if (test != "") print "TermexUITests/" class "/" test, (skips ? "live" : "plain"); test = "" }
    FNR == 1 { flush(); class = "" }
    /^(@MainActor[ \t]+)?(final[ \t]+)?class[ \t]+[A-Za-z0-9_]+[ \t]*:.*XCTestCase/ || /^extension[ \t]+[A-Za-z0-9_]+Tests[ \t]*\{/ {
      flush(); class = $0
      sub(/^.*(class|extension)[ \t]+/, "", class); sub(/[^A-Za-z0-9_].*$/, "", class)
    }
    /(^|[ \t])func[ \t]/ {
      flush(); skips = 0
      if (class != "" && $0 ~ /^[ \t]+(@MainActor[ \t]+)?func[ \t]+test[A-Za-z0-9_]*\(\)/) {
        test = $0; sub(/^.*func[ \t]+/, "", test); sub(/\(.*$/, "", test)
      }
    }
    /requireLiveSSHConfiguration\(|XCTSkip\(/ { skips = 1 }
    END { flush() }
  ' "$1"/TermexUITests/*.swift
}

ui_name_in_list() {
  local wanted="$1" name
  shift
  for name in "$@"; do
    [[ "$name" == "$wanted" ]] && return 0
  done
  return 1
}

# Fails when a listed test no longer exists, or when a test that skips itself
# without a server is in no list.
ui_check_test_lists() {
  local scan name kind status=0
  scan="$(ui_scan_tests "$1")" || return 1
  for name in "${UI_LIVE_TESTS[@]}" "${UI_SCREENSHOT_TESTS[@]}"; do
    if ! grep -Eq "^$name (live|plain)\$" <<< "$scan"; then
      echo "UI test list names a test that does not exist: $name" >&2
      status=1
    fi
  done
  while read -r name kind; do
    if [[ "$kind" == live ]] && ! ui_name_in_list "$name" "${UI_LIVE_TESTS[@]}" "${UI_SCREENSHOT_TESTS[@]}"; then
      echo "UI test needs a server but is not in UI_LIVE_TESTS: $name" >&2
      status=1
    fi
  done <<< "$scan"
  return "$status"
}

ui_non_live_tests() {
  local name kind
  while read -r name kind; do
    ui_name_in_list "$name" "${UI_LIVE_TESTS[@]}" "${UI_SCREENSHOT_TESTS[@]}" || printf '%s\n' "$name"
  done < <(ui_scan_tests "$1")
}

# True only when the simulator could not start the test runner. The runner's
# bundle name is no sign of that, because every build log contains it, and a
# log with a failed test is a test failure whatever else it says.
ui_runner_launch_failed() {
  if grep -Eq "^Test [Cc]ase .* failed|^✘ Test " "$1"; then
    return 1
  fi
  grep -Eq 'FBSOpenApplicationServiceErrorDomain|Application info provider .* returned nil|NSMachErrorDomain|Mach error -308|\(ipc/mig\) server died|Simulator device failed to launch|test runner hung before establishing connection' "$1"
}

# The names of the tests that a log reports as failed, on one line.
ui_failed_tests() {
  sed -n "s/^Test [Cc]ase '-\[[^ ]* \(test[A-Za-z0-9_]*\)\]' failed.*/\1/p" "$1" | sort -u | tr '\n' ' ' | sed 's/ $//'
}

# Reads the result bundle: xcodebuild also succeeds when tests were skipped.
ui_require_passed() {
  local bundle="$1"
  shift
  python3 "$ui_test_common_dir/ui_test_results.py" "$bundle" "$@"
}

# UI_RETRY_LOG names the file that collects the tests which needed another try.
ui_record_retry() {
  local line="$1: passed on attempt $2 (before: $3)"
  echo "RETRIED: $line" >&2
  printf '%s\n' "$line" >> "$UI_RETRY_LOG"
}

# With TERMEX_UI_TEST_STRICT=1 a test that needed another try fails the run.
ui_print_retry_summary() {
  if [[ ! -s "$UI_RETRY_LOG" ]]; then
    echo "==> No test needed another try"
    return 0
  fi
  echo "==> Tests that passed only on another try:"
  sed 's/^/  /' "$UI_RETRY_LOG"
  if [[ "${TERMEX_UI_TEST_STRICT:-0}" == "1" ]]; then
    echo "TERMEX_UI_TEST_STRICT=1: a test that needed another try counts as a failure." >&2
    return 1
  fi
}
