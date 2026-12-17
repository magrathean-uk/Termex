#!/bin/zsh
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/release_to_asc.sh [--skip-upload] [--skip-metadata-sync] [--archive-path PATH] [--export-path PATH] [--ipa-path PATH]

Builds the Termex release archive, exports an App Store package, falls back to
manual IPA packaging if Xcode's export rsync step fails, syncs the matching
App Store metadata through asc-cli, and uploads to App Store Connect unless
--skip-upload is passed.
EOF
}

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
project_path="$repo_root/Termex.xcodeproj"
scheme_name="Termex (Release)"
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

api_key_path="${TERMEX_ASC_KEY_PATH:-}"
api_key_id="${TERMEX_ASC_KEY_ID:-}"
api_issuer_id="${TERMEX_ASC_ISSUER_ID:-}"
api_key_temp_dir=""
cleanup_api_key() {
  [[ -z "$api_key_temp_dir" ]] || rm -rf "$api_key_temp_dir"
}
trap cleanup_api_key EXIT INT TERM HUP

skip_upload=0
skip_metadata_sync=0
archive_path=""
export_path=""
ipa_path=""
archive_path_owned=1
export_path_owned=1
ipa_path_owned=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-upload)
      skip_upload=1
      shift
      ;;
    --skip-metadata-sync)
      skip_metadata_sync=1
      shift
      ;;
    --archive-path)
      archive_path="${2:?missing value for --archive-path}"
      archive_path_owned=0
      shift 2
      ;;
    --export-path)
      export_path="${2:?missing value for --export-path}"
      export_path_owned=0
      shift 2
      ;;
    --ipa-path)
      ipa_path="${2:?missing value for --ipa-path}"
      ipa_path_owned=0
      shift 2
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

# Refuse caller-owned outputs before credential access or metadata changes.
for output_path in "$archive_path" "$export_path" "$ipa_path"; do
  if [[ -n "$output_path" && ( -e "$output_path" || -L "$output_path" ) ]]; then
    echo "release output already exists: $output_path" >&2
    exit 1
  fi
done

if [[ -z "$api_key_path" ]]; then
  vault_item="${TERMEX_ASC_1PASSWORD_ITEM:-op://Personal/Apple App Store Connect Recovery Admin}"
  api_key_id="${api_key_id:-$(op read "$vault_item/key_id" --no-newline)}"
  api_issuer_id="${api_issuer_id:-$(op read "$vault_item/issuer_id" --no-newline)}"
  api_key_temp_dir="$(mktemp -d "${TMPDIR:-/tmp}/termex-asc-key.XXXXXX")"
  chmod 700 "$api_key_temp_dir"
  api_key_path="$api_key_temp_dir/AuthKey_${api_key_id}.p8"
  op read "$vault_item/credential" --out-file "$api_key_path" --file-mode 0600 --no-newline
fi
[[ -n "$api_key_id" && -n "$api_issuer_id" ]] || {
  echo "Explicit key files require TERMEX_ASC_KEY_ID and TERMEX_ASC_ISSUER_ID" >&2
  exit 1
}
[[ -f "$api_key_path" ]] || {
  echo "missing App Store Connect key: $api_key_path" >&2
  exit 1
}

build_settings="$(xcodebuild -project "$project_path" -scheme "$scheme_name" -configuration Release -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" -showBuildSettings 2>/dev/null)"
build_setting_value() {
  local key="$1"
  printf '%s\n' "$build_settings" | awk -F'= ' -v key="$key" '$1 ~ "^[[:space:]]*" key "[[:space:]]*$" {print $2; exit}'
}

marketing_version="$(build_setting_value MARKETING_VERSION)"
build_number="$(build_setting_value CURRENT_PROJECT_VERSION)"
bundle_identifier="$(build_setting_value PRODUCT_BUNDLE_IDENTIFIER)"
team_identifier="$(build_setting_value DEVELOPMENT_TEAM)"

[[ -n "$marketing_version" ]] || {
  echo "failed to read MARKETING_VERSION" >&2
  exit 1
}
[[ -n "$build_number" ]] || {
  echo "failed to read CURRENT_PROJECT_VERSION" >&2
  exit 1
}
[[ -n "$bundle_identifier" ]] || {
  echo "failed to read PRODUCT_BUNDLE_IDENTIFIER" >&2
  exit 1
}
[[ -n "$team_identifier" ]] || {
  echo "failed to read DEVELOPMENT_TEAM" >&2
  exit 1
}

base_name="Termex-${marketing_version}-${build_number}"
archive_path="${archive_path:-/tmp/${base_name}.xcarchive}"
export_path="${export_path:-/tmp/${base_name}-export}"
ipa_path="${ipa_path:-/tmp/${base_name}.ipa}"

cleanup_owned_outputs() {
  if [[ $archive_path_owned -eq 1 ]]; then rm -rf "$archive_path"; fi
  if [[ $export_path_owned -eq 1 ]]; then rm -rf "$export_path"; fi
  if [[ $ipa_path_owned -eq 1 ]]; then rm -rf "$ipa_path"; fi
  return 0
}
cleanup_release() {
  cleanup_api_key
  cleanup_owned_outputs
}
trap cleanup_release EXIT INT TERM HUP
cleanup_owned_outputs

if [[ $skip_metadata_sync -eq 0 ]]; then
  echo "==> Syncing App Store metadata for ${marketing_version}"
  "$repo_root/scripts/sync_app_store_metadata.sh" --marketing-version "$marketing_version"
fi

export_options_path="$(mktemp -t termex-release-export-options)"
export_log="$(mktemp -t termex-release-export-log)"
export_marker="$(mktemp -t termex-release-export-marker)"

cleanup_temp_artifacts() {
  cleanup_release
  rm -f "$export_options_path" "$export_log" "$export_marker"
}

trap cleanup_temp_artifacts EXIT INT TERM HUP

cat >"$export_options_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>destination</key>
  <string>export</string>
  <key>manageAppVersionAndBuildNumber</key>
  <false/>
  <key>method</key>
  <string>app-store-connect</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>stripSwiftSymbols</key>
  <true/>
  <key>teamID</key>
  <string>NPSQV9WYS5</string>
  <key>uploadSymbols</key>
  <true/>
</dict>
</plist>
EOF

: >"$export_marker"

echo "==> Patching mosh.xcframework Info.plists (vendored 4-component version + placeholder MinimumOSVersion)"
mosh_root="$SWIFTPM_SHARED_CACHE/artifacts/moshcore/mosh/mosh.xcframework"
if [[ -d "$mosh_root" ]]; then
  for variant in ios-arm64_arm64e ios-arm64_x86_64-simulator; do
    plist="$mosh_root/$variant/mosh.framework/Info.plist"
    [[ -f "$plist" ]] || continue
    /usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 1.4.0' "$plist" 2>/dev/null || true
    /usr/libexec/PlistBuddy -c 'Set :MinimumOSVersion 14.0' "$plist" 2>/dev/null || true
  done
fi

echo "==> Archiving ${marketing_version} (${build_number})"
xcodebuild \
  -project "$project_path" \
  -scheme "$scheme_name" \
  -destination 'generic/platform=iOS' \
  -jobs 4 \
  -derivedDataPath "$XCODE_DERIVED_DATA_PATH" \
  -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" \
  -archivePath "$archive_path" \
  -authenticationKeyPath "$api_key_path" \
  -authenticationKeyID "$api_key_id" \
  -authenticationKeyIssuerID "$api_issuer_id" \
  -allowProvisioningUpdates \
  archive

if [[ "${SKIP_DSYM_UPLOAD:-0}" != 1 ]]; then
  echo "==> Uploading dSYMs to the crash backend"
  "$repo_root/scripts/upload-dsyms.sh" termex "$archive_path"
fi

echo "==> Normalizing embedded Mosh metadata before export signing"
embedded_mosh_plist="$archive_path/Products/Applications/Termex.app/Frameworks/mosh.framework/Info.plist"
if [[ -f "$embedded_mosh_plist" ]]; then
  /usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 1.4.0' "$embedded_mosh_plist"
  /usr/libexec/PlistBuddy -c 'Set :MinimumOSVersion 14.0' "$embedded_mosh_plist"
fi

echo "==> Exporting archive"
set +e
# Xcode's rsync launches a second rsync from PATH. Keep both on Apple's
# implementation so Homebrew's incompatible extended-attribute flags cannot
# break the final package copy.
PATH=/usr/bin:/bin:/usr/sbin:/sbin xcodebuild \
  -exportArchive \
  -archivePath "$archive_path" \
  -exportPath "$export_path" \
  -exportOptionsPlist "$export_options_path" \
  -authenticationKeyPath "$api_key_path" \
  -authenticationKeyID "$api_key_id" \
  -authenticationKeyIssuerID "$api_issuer_id" \
  -allowProvisioningUpdates \
  2>&1 | tee "$export_log"
export_status=${pipestatus[1]}
set -e

bundle_info_matches_expected() {
  local info_plist="$1"
  local expected_bundle_id="$2"
  local expected_version="$3"
  local expected_build="$4"
  local actual_bundle_id=""
  local actual_version=""
  local actual_build=""

  actual_bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info_plist" 2>/dev/null)" || return 1
  actual_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_plist" 2>/dev/null)" || return 1
  actual_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$info_plist" 2>/dev/null)" || return 1

  [[ "$actual_bundle_id" == "$expected_bundle_id" ]] || return 1
  [[ "$actual_version" == "$expected_version" ]] || return 1
  [[ "$actual_build" == "$expected_build" ]] || return 1
}

manual_pipeline_root_matches_expected() {
  local root_path="$1"
  local expected_bundle_id="$2"
  local expected_version="$3"
  local expected_build="$4"
  local info_plist

  info_plist="$(find "$root_path/Payload" -maxdepth 2 -path '*/Info.plist' -print -quit 2>/dev/null)"
  [[ -n "$info_plist" ]] || return 1
  bundle_info_matches_expected "$info_plist" "$expected_bundle_id" "$expected_version" "$expected_build"
}

find_manual_pipeline_root() {
  local expected_bundle_id="$1"
  local expected_version="$2"
  local expected_build="$3"
  local temp_root="${TMPDIR:-/tmp}"
  temp_root="${temp_root%/}"
  local candidate_roots=()
  local root_path
  while IFS= read -r -d '' root_path; do
    candidate_roots+=("$root_path")
  done < <(find "$temp_root" -maxdepth 2 -type d -path "$temp_root/XcodeDistPipeline.*/Root" -newer "$export_marker" -print0 2>/dev/null)

  [[ ${#candidate_roots[@]} -gt 0 ]] || return 1

  for root_path in "${(@On)candidate_roots}"; do
    if manual_pipeline_root_matches_expected "$root_path" "$expected_bundle_id" "$expected_version" "$expected_build"; then
      printf '%s\n' "$root_path"
      return 0
    fi
  done

  return 1
}

package_manual_ipa() {
  local root_path="$1"
  [[ -d "$root_path/Payload" ]] || {
    echo "manual package root has no Payload: $root_path" >&2
    return 1
  }
  (
    cd "$root_path"
    if [[ -d SwiftSupport ]]; then
      /usr/bin/zip -qry "$ipa_path" Payload SwiftSupport
    else
      /usr/bin/zip -qry "$ipa_path" Payload
    fi
  )
}

validate_ipa_metadata() {
  local ipa_file="$1"
  local expected_bundle_id="$2"
  local expected_version="$3"
  local expected_build="$4"
  local payload_member=""
  local temp_plist=""
  local actual_bundle_id=""
  local actual_version=""
  local actual_build=""

  payload_member="$(/usr/bin/unzip -Z1 "$ipa_file" 'Payload/*.app/Info.plist' | head -n 1)"
  [[ -n "$payload_member" ]] || {
    echo "ipa has no app Info.plist: $ipa_file" >&2
    return 1
  }

  temp_plist="$(mktemp -t termex-ipa-info)"
  /usr/bin/unzip -p "$ipa_file" "$payload_member" >"$temp_plist"

  if ! actual_bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$temp_plist" 2>/dev/null)"; then
    echo "failed to read ipa bundle identifier: $ipa_file" >&2
    rm -f "$temp_plist"
    return 1
  fi
  if ! actual_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$temp_plist" 2>/dev/null)"; then
    echo "failed to read ipa marketing version: $ipa_file" >&2
    rm -f "$temp_plist"
    return 1
  fi
  if ! actual_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$temp_plist" 2>/dev/null)"; then
    echo "failed to read ipa build number: $ipa_file" >&2
    rm -f "$temp_plist"
    return 1
  fi

  rm -f "$temp_plist"

  [[ "$actual_bundle_id" == "$expected_bundle_id" ]] || {
    echo "ipa bundle id mismatch: expected $expected_bundle_id, got $actual_bundle_id" >&2
    return 1
  }
  [[ "$actual_version" == "$expected_version" ]] || {
    echo "ipa marketing version mismatch: expected $expected_version, got $actual_version" >&2
    return 1
  }
  [[ "$actual_build" == "$expected_build" ]] || {
    echo "ipa build number mismatch: expected $expected_build, got $actual_build" >&2
    return 1
  }
}

validate_ipa_app_review_hardware_metadata() {
  local ipa_file="$1"
  local payload_member=""
  local tmpdir=""
  local info_plist=""
  local required_capability_count=""
  local required_capability=""

  payload_member="$(/usr/bin/unzip -Z1 "$ipa_file" 'Payload/*.app/Info.plist' | head -n 1)"
  [[ -n "$payload_member" ]] || {
    echo "ipa has no app Info.plist: $ipa_file" >&2
    return 1
  }

  tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/termex-ipa-plist.XXXXXX")"
  info_plist="$tmpdir/Info.plist"
  /usr/bin/unzip -p "$ipa_file" "$payload_member" > "$info_plist"

  required_capability_count="$(/usr/libexec/PlistBuddy -c 'Print :UIRequiredDeviceCapabilities' "$info_plist" 2>/dev/null | "$rg_bin" -c '^[[:space:]]+[^[:space:]]+$' || true)"
  required_capability="$(/usr/libexec/PlistBuddy -c 'Print :UIRequiredDeviceCapabilities:0' "$info_plist" 2>/dev/null || true)"
  if [[ "$required_capability_count" != "1" || "$required_capability" != "arm64" ]]; then
    echo "ipa must declare only UIRequiredDeviceCapabilities=arm64" >&2
    return 1
  fi

  for forbidden_key in \
    NFCReaderUsageDescription \
    UISupportedExternalAccessoryProtocols \
    com.apple.developer.nfc.readersession.iso7816.select-identifiers; do
    if /usr/bin/plutil -extract "$forbidden_key" raw -o - "$info_plist" >/dev/null 2>&1; then
      echo "ipa declares forbidden App Review hardware metadata: $forbidden_key" >&2
      return 1
    fi
  done
}

validate_app_signing() {
  local app_path="$1"
  local expected_team_id="$2"
  local expected_bundle_id="$3"
  local sign_output=""
  local entitlements_file=""

  sign_output="$(codesign -dvv "$app_path" 2>&1)"
  printf '%s\n' "$sign_output" | "$rg_bin" -q "Authority=Apple Distribution" || {
    echo "app is not signed with Apple Distribution: $app_path" >&2
    printf '%s\n' "$sign_output" >&2
    return 1
  }
  printf '%s\n' "$sign_output" | "$rg_bin" -q "TeamIdentifier=$expected_team_id" || {
    echo "signed app has wrong team id: $app_path" >&2
    printf '%s\n' "$sign_output" >&2
    return 1
  }

  entitlements_file="$(mktemp -t termex-ipa-entitlements)"
  codesign -d --entitlements :- "$app_path" >"$entitlements_file" 2>/dev/null
  /usr/libexec/PlistBuddy -c "Print :application-identifier" "$entitlements_file" 2>/dev/null | "$rg_bin" -x "${expected_team_id}\\.${expected_bundle_id}" || {
    echo "signed app has wrong application-identifier entitlement: $app_path" >&2
    rm -f "$entitlements_file"
    return 1
  }
  /usr/libexec/PlistBuddy -c "Print :com.apple.developer.team-identifier" "$entitlements_file" 2>/dev/null | "$rg_bin" -x "$expected_team_id" || {
    echo "signed app has wrong team entitlement: $app_path" >&2
    rm -f "$entitlements_file"
    return 1
  }
  /usr/libexec/PlistBuddy -c "Print :get-task-allow" "$entitlements_file" 2>/dev/null | "$rg_bin" -x "false" || {
    echo "signed app still has get-task-allow enabled: $app_path" >&2
    rm -f "$entitlements_file"
    return 1
  }
  rm -f "$entitlements_file"
}

validate_ipa_signing() {
  local ipa_file="$1"
  local expected_team_id="$2"
  local expected_bundle_id="$3"
  local unzip_root=""
  local app_path=""

  unzip_root="$(mktemp -d -t termex-ipa-validate)"
  /usr/bin/unzip -qq "$ipa_file" -d "$unzip_root"
  app_path="$(find "$unzip_root/Payload" -maxdepth 1 -type d -name '*.app' -print -quit)"
  [[ -n "$app_path" ]] || {
    echo "ipa has no .app payload: $ipa_file" >&2
    rm -rf "$unzip_root"
    return 1
  }

  for forbidden_entitlement in \
    com.apple.developer.nfc.readersession.formats \
    com.apple.security.smartcard; do
    if codesign -d --entitlements :- "$app_path" 2>/dev/null | /usr/bin/plutil -extract "$forbidden_entitlement" raw -o - - >/dev/null 2>&1; then
      echo "signed app declares forbidden hardware entitlement: $forbidden_entitlement" >&2
      return 1
    fi
  done

  validate_app_signing "$app_path" "$expected_team_id" "$expected_bundle_id"
  rm -rf "$unzip_root"
}

if [[ $export_status -eq 0 ]]; then
  exported_ipa="$(find "$export_path" -maxdepth 1 -name '*.ipa' -print -quit)"
  [[ -n "$exported_ipa" ]] || {
    echo "xcodebuild export succeeded but no ipa found in $export_path" >&2
    exit 1
  }
  cp "$exported_ipa" "$ipa_path"
else
  "$rg_bin" -q "error: exportArchive Copy failed" "$export_log" || exit "$export_status"
  manual_root="$(find_manual_pipeline_root "$bundle_identifier" "$marketing_version" "$build_number" || true)"
  [[ -n "$manual_root" ]] || {
    echo "export failed and manual packaging root was not found" >&2
    exit "$export_status"
  }
  echo "==> Xcode export hit rsync copy bug. Packaging IPA from $manual_root"
  package_manual_ipa "$manual_root"
fi

validate_ipa_metadata "$ipa_path" "$bundle_identifier" "$marketing_version" "$build_number"
validate_ipa_app_review_hardware_metadata "$ipa_path"
validate_ipa_signing "$ipa_path" "$team_identifier" "$bundle_identifier"

if [[ $ipa_path_owned -eq 1 ]]; then
  echo "==> Temporary IPA ready (removed on exit): $ipa_path"
else
  echo "==> IPA ready: $ipa_path"
fi

if [[ $skip_upload -eq 1 ]]; then
  echo "==> Skipping upload"
  exit 0
fi

export API_PRIVATE_KEYS_DIR="$(dirname "$api_key_path")"

echo "==> Uploading to App Store Connect"
xcrun altool \
  --upload-package "$ipa_path" \
  --api-key "$api_key_id" \
  --api-issuer "$api_issuer_id" \
  --output-format json \
  --show-progress
