#!/bin/zsh
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/capture_asc_screenshots.sh --device UDID --out DIR [--derived-data DIR] [--packages DIR]

Captures the App Store screenshot set (MarketingScreenshotTests/testAppStoreScreenshots)
on one simulator. Demo data only: onboarding uses demo values and the terminal runs a
scripted session on the on-device demo server. Raw PNGs land in DIR/iphone or DIR/ipad.

The simulator is booted, given a clean status bar (09:41, full battery) and shut down
afterwards. Set XCODEBUILD_WRAPPER to run xcodebuild through a local build queue, for
example XCODEBUILD_WRAPPER="build-slot termex --".

Frame the raw set with asc-screens (not part of this repository):
  asc-screens DIR --kind iphone --copy-file marketing/app-store/2027.1.0/screenshots/copy.json \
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

xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl bootstatus "$device" -b >/dev/null
xcrun simctl status_bar "$device" override --time "09:41" --batteryState charged --batteryLevel 100 \
  --cellularMode active --cellularBars 4 --wifiMode active --wifiBars 3 --operatorName ""
trap 'xcrun simctl status_bar "$device" clear 2>/dev/null; xcrun simctl shutdown "$device" 2>/dev/null' EXIT

args=(
  -project "$repo_root/Termex.xcodeproj" -scheme 'Termex (Dev)'
  -destination "platform=iOS Simulator,id=$device"
  -only-testing:TermexUITests/MarketingScreenshotTests/testAppStoreScreenshots
)
[[ -n "$derived" ]] && args+=(-derivedDataPath "$derived")
[[ -n "$packages" ]] && args+=(-clonedSourcePackagesDirPath "$packages" -disableAutomaticPackageResolution)

wrapper=(${=XCODEBUILD_WRAPPER:-})
TEST_RUNNER_TERMEX_ASC_SCREENSHOT_DIR="$out" "${wrapper[@]}" xcodebuild "${args[@]}" -jobs 4 test

# App Store Connect rejects PNGs with an alpha channel.
for png in "$out"/*/*.png(N); do
  magick "$png" -alpha off "PNG24:$png"
done
ls -1 "$out"/*/*.png(N)
