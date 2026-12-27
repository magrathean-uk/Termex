#!/bin/zsh
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/capture_asc_screenshots.sh --device UDID --out DIR [--derived-data DIR] [--packages DIR]

Captures the App Store screenshot set (MarketingScreenshotTests/testAppStoreScreenshots)
on one simulator. Demo data only: onboarding uses demo values and the terminal runs a
scripted session on the on-device demo server. Raw PNGs land in DIR/iphone or DIR/ipad.
That folder is replaced only when all eight pictures were taken and converted; until then
the earlier set stays, and nothing else in DIR is touched.

The simulator is booted, given a clean status bar (09:41, full battery) and shut down
afterwards. Set XCODEBUILD_WRAPPER to run xcodebuild through a local build queue, for
example XCODEBUILD_WRAPPER="build-slot termex --".

Frame the raw set with asc-screens (not part of this repository):
  asc-screens DIR --kind iphone --copy-file marketing/app-store/screenshots/copy.json \
    --template title-top --background '#F7F9FC,#EEF2F8,#E4EBF5' --output-root OUT
EOF
}

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
device="" out="" derived="" packages=""
while (( $# )); do
  case "$1" in
    --device) device="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    --derived-data) derived="$2"; shift 2 ;;
    --packages) packages="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done
[[ -n "$device" && -n "$out" ]] || { usage >&2; exit 2; }
mkdir -p "$out"
out="$(cd "$out" && pwd)"

# The pictures that MarketingScreenshotTests/testAppStoreScreenshots takes.
shots=(
  01-ssh-terminal
  02-sftp-file-transfers
  03-tmux-session-resume
  04-setup-ssh-server
  05-keys-certificates-auth
  06-multi-terminal-workspace
  07-shared-servers
  08-terminal-settings
)

# This run's own folder, on the same volume as the result so that publishing is a rename.
staging="$(mktemp -d "$out/.capture.XXXXXX")"
captured="$staging/captured" previous="$staging/previous" target=""
mkdir "$captured"

cleanup() {
  xcrun simctl status_bar "$device" clear 2>/dev/null || true
  xcrun simctl shutdown "$device" 2>/dev/null || true
  # Stopped between the two renames below: put the earlier set back.
  if [[ -n "$target" && -e "$previous" && ! -e "$target" ]]; then
    mv "$previous" "$target" || { echo "The earlier set is in $previous" >&2; return 0; }
  fi
  rm -rf "$staging"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl bootstatus "$device" -b >/dev/null
xcrun simctl status_bar "$device" override --time "09:41" --batteryState charged --batteryLevel 100 \
  --cellularMode active --cellularBars 4 --wifiMode active --wifiBars 3 --operatorName ""

args=(
  -project "$repo_root/Termex.xcodeproj" -scheme 'Termex (Dev)'
  -destination "platform=iOS Simulator,id=$device"
  -only-testing:TermexUITests/MarketingScreenshotTests/testAppStoreScreenshots
)
[[ -n "$derived" ]] && args+=(-derivedDataPath "$derived")
[[ -n "$packages" ]] && args+=(-clonedSourcePackagesDirPath "$packages" -disableAutomaticPackageResolution)

wrapper=(${=XCODEBUILD_WRAPPER:-})
TEST_RUNNER_TERMEX_ASC_SCREENSHOT_DIR="$captured" "${wrapper[@]}" xcodebuild "${args[@]}" -jobs 4 test

# xcodebuild also succeeds when the test skipped itself, so look at what it wrote.
families=("$captured"/*(N:t))
if (( ${#families} != 1 )) || [[ "${families[1]}" != (iphone|ipad) ]]; then
  echo "Expected pictures of one device family, found: ${families[*]:-none}. The earlier output is unchanged." >&2
  exit 1
fi
family="${families[1]}"
written=("$captured/$family"/*(N.L+0:t))
expected=("${shots[@]/%/.png}")
missing=(${expected:|written}) unexpected=(${written:|expected})
if (( ${#missing} + ${#unexpected} )); then
  echo "The $family set is not the expected one. The earlier output is unchanged." >&2
  echo "Missing or empty: ${missing[*]:-none}. Not expected: ${unexpected[*]:-none}." >&2
  exit 1
fi

# App Store Connect rejects PNGs with an alpha channel.
for name in "${expected[@]}"; do
  magick "$captured/$family/$name" -alpha off "PNG24:$captured/$family/$name"
done

target="$out/$family"
[[ ! -e "$target" ]] || mv "$target" "$previous"
# mv would put this set inside a folder that another capture has published in the meantime.
[[ ! -e "$target" ]] || { echo "Another capture has just written $target. This set is dropped." >&2; exit 1; }
mv "$captured/$family" "$target"
print -rl -- "$target"/${^expected}
