#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"
build_env_path="${TERMEX_BUILD_ENV_PATH:-$repo_root/../build-env.sh}"
if [[ -f "$build_env_path" ]]; then
  source "$build_env_path"
fi
: "${BOLYKI_DEV_LIBS:=$HOME/dev/library}"
: "${XCODE_DERIVED_DATA_PATH:=${TERMEX_XCODE_DERIVED_DATA_PATH:-$BOLYKI_DEV_LIBS/derived-data-termex}}"
: "${SWIFTPM_SHARED_CACHE:=${TERMEX_SWIFTPM_SHARED_CACHE:-$BOLYKI_DEV_LIBS/swiftpm}}"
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
"$rg_bin" -q "Terms of Use \\(EULA\\): https://termexapp\\.eu/terms/" "$metadata_root/description.txt" || {
  echo "release description is missing the Termex EULA link" >&2
  exit 1
}

if [[ $full_check -eq 1 ]]; then
  ipa_path="/tmp/termex-release-preflight-${marketing_version}-${build_number}.ipa"
  "$repo_root/scripts/release_to_asc.sh" --skip-upload --ipa-path "$ipa_path"
  [[ -f "$ipa_path" ]] || {
    echo "full preflight did not create ipa: $ipa_path" >&2
    exit 1
  }
  rm -f "$ipa_path"
fi

echo "release dispatch config looks ready"
