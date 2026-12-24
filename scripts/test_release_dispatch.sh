#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
default_build_env="$repo_root/../build-env.sh"
if [[ -f "$repo_root/build-env.sh" ]]; then
  default_build_env="$repo_root/build-env.sh"
fi
build_env_path="${TERMEX_BUILD_ENV:-${TERMEX_BUILD_ENV_PATH:-$default_build_env}}"
if [[ ! -f "$build_env_path" ]]; then
  echo "Missing required build environment: $build_env_path" >&2
  exit 1
fi
source "$build_env_path"
: "${XCODE_DERIVED_DATA_PATH:?build-env.sh must define XCODE_DERIVED_DATA_PATH}"
: "${SWIFTPM_SHARED_CACHE:?build-env.sh must define SWIFTPM_SHARED_CACHE}"
XCODE_DERIVED_DATA_PATH="${TERMEX_XCODE_DERIVED_DATA_PATH:-$XCODE_DERIVED_DATA_PATH}"
SWIFTPM_SHARED_CACHE="${TERMEX_SWIFTPM_SHARED_CACHE:-$SWIFTPM_SHARED_CACHE}"
mkdir -p "$XCODE_DERIVED_DATA_PATH" "$SWIFTPM_SHARED_CACHE"
rg_bin="${TERMEX_RG_BIN:-/opt/homebrew/bin/rg}"
if [[ ! -x "$rg_bin" ]]; then
  rg_bin="$(command -v rg)"
fi

full_check=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --full)
      full_check=1
      shift
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

zsh -n "$repo_root/scripts/release_to_asc.sh"
zsh -n "$repo_root/scripts/sync_app_store_metadata.sh"
"$repo_root/scripts/test_release_paths.sh"

test -x "$repo_root/scripts/release_to_asc.sh" || {
  echo "missing executable release_to_asc.sh" >&2
  exit 1
}
test -x "$repo_root/scripts/sync_app_store_metadata.sh" || {
  echo "missing executable sync_app_store_metadata.sh" >&2
  exit 1
}

build_settings="$(xcodebuild -project Termex.xcodeproj -scheme 'Termex (Release)' -configuration Release -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" -showBuildSettings 2>/dev/null)"

build_setting_value() {
  local key="$1"
  printf '%s\n' "$build_settings" | awk -F'= ' -v key="$key" '$1 ~ "^[[:space:]]*" key "[[:space:]]*$" {print $2; exit}'
}

configuration="$(build_setting_value CONFIGURATION)"
marketing_version="$(build_setting_value MARKETING_VERSION)"
build_number="$(build_setting_value CURRENT_PROJECT_VERSION)"
bundle_id="$(build_setting_value PRODUCT_BUNDLE_IDENTIFIER)"
team_id="$(build_setting_value DEVELOPMENT_TEAM)"
code_sign_style="$(build_setting_value CODE_SIGN_STYLE)"
identity="$(printf '%s\n' "$build_settings" | awk -F'= ' '/CODE_SIGN_IDENTITY = / {print $2; exit}')"

required_capability_count="$(/usr/libexec/PlistBuddy -c 'Print :UIRequiredDeviceCapabilities' "$repo_root/Termex/Resources/Termex-Info.plist" 2>/dev/null | "$rg_bin" -c '^[[:space:]]+[^[:space:]]+$' || true)"
required_capability="$(/usr/libexec/PlistBuddy -c 'Print :UIRequiredDeviceCapabilities:0' "$repo_root/Termex/Resources/Termex-Info.plist" 2>/dev/null || true)"
if [[ "$required_capability_count" != "1" || "$required_capability" != "arm64" ]]; then
  echo "release Info.plist must declare only UIRequiredDeviceCapabilities=arm64" >&2
  exit 1
fi

for forbidden_plist_key in \
  NFCReaderUsageDescription \
  UISupportedExternalAccessoryProtocols \
  com.apple.developer.nfc.readersession.iso7816.select-identifiers; do
  if /usr/libexec/PlistBuddy -c "Print :${forbidden_plist_key}" "$repo_root/Termex/Resources/Termex-Info.plist" >/dev/null 2>&1; then
    echo "release Info.plist declares forbidden App Review hardware metadata: $forbidden_plist_key" >&2
    exit 1
  fi
done

for forbidden_entitlement in \
  com.apple.developer.nfc.readersession.formats \
  com.apple.security.smartcard; do
  if /usr/libexec/PlistBuddy -c "Print :${forbidden_entitlement}" "$repo_root/Termex/Resources/Termex.entitlements" >/dev/null 2>&1; then
    echo "release entitlements declare forbidden hardware support: $forbidden_entitlement" >&2
    exit 1
  fi
done

# iCloud sync needs both to receive changes from other devices while the app runs.
/usr/libexec/PlistBuddy -c 'Print :aps-environment' "$repo_root/Termex/Resources/Termex.entitlements" 2>/dev/null | "$rg_bin" -qx 'development' || {
  echo "Termex.entitlements must declare aps-environment = development; the App Store export turns it into production" >&2
  exit 1
}
/usr/libexec/PlistBuddy -c 'Print :UIBackgroundModes' "$repo_root/Termex/Resources/Termex-Info.plist" 2>/dev/null | "$rg_bin" -qx '\s*remote-notification' || {
  echo "release Info.plist must declare the remote-notification background mode" >&2
  exit 1
}

[[ "$configuration" == "Release" ]] || {
  echo "release config is not Release: $configuration" >&2
  exit 1
}
[[ -n "$marketing_version" ]] || {
  echo "missing MARKETING_VERSION" >&2
  exit 1
}
[[ -n "$build_number" ]] || {
  echo "missing CURRENT_PROJECT_VERSION" >&2
  exit 1
}
[[ "$bundle_id" == "com.magrathean.TermexApp" ]] || {
  echo "unexpected bundle id: $bundle_id" >&2
  exit 1
}
[[ "$team_id" == "NPSQV9WYS5" ]] || {
  echo "unexpected development team: $team_id" >&2
  exit 1
}
[[ "$code_sign_style" == "Automatic" ]] || {
  echo "release code signing is not automatic: $code_sign_style" >&2
  exit 1
}
if [[ "$identity" == "Apple Development" ]]; then
  echo "release still signs with Apple Development" >&2
  exit 1
fi

metadata_root="$repo_root/marketing/app-store/v${marketing_version}/metadata/en-GB"
[[ -d "$metadata_root" ]] || {
  echo "missing metadata directory: $metadata_root" >&2
  exit 1
}
for required_file in description.txt keywords.txt promotional_text.txt review_notes.txt subtitle.txt whats_new.txt; do
  [[ -f "$metadata_root/$required_file" ]] || {
    echo "missing metadata file: $metadata_root/$required_file" >&2
    exit 1
  }
done
"$repo_root/scripts/sync_app_store_metadata.sh" --marketing-version "$marketing_version" --validate-only

if [[ $full_check -eq 1 ]]; then
  preflight_dir="$(mktemp -d "${TMPDIR:-/tmp}/termex-release-preflight.XXXXXX")"
  trap 'rm -rf "$preflight_dir"' EXIT
  ipa_path="$preflight_dir/Termex.ipa"
  "$repo_root/scripts/release_to_asc.sh" --skip-upload --archive-path "$preflight_dir/Termex.xcarchive" --export-path "$preflight_dir/export" --ipa-path "$ipa_path"
  [[ -f "$ipa_path" ]] || {
    echo "full preflight did not create ipa: $ipa_path" >&2
    exit 1
  }
fi

echo "release dispatch config looks ready"
