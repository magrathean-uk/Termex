#!/bin/zsh
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/release_to_asc.sh [--skip-upload] [--skip-metadata-sync] [--archive-path PATH] [--export-path PATH] [--ipa-path PATH]
       scripts/release_to_asc.sh --upload-ipa PATH [--skip-metadata-sync]

Builds the Termex release archive, exports an App Store package, falls back to
manual IPA packaging if Xcode's export rsync step fails, and uploads it to App
Store Connect. After a successful upload it syncs the matching App Store
metadata through asc-cli. --skip-upload changes nothing in App Store Connect.

Without the three path options, a build that passes the checks is kept, with its
crash symbols, in a new folder under TERMEX_RELEASE_DIR
(default: ~/Library/Developer/Termex/Releases).

An upload needs a clean working folder and a commit that is on the remote main
branch. Next to the IPA, PATH.source records the commit. --upload-ipa sends an IPA
that this script built earlier, for example after a failed upload. A retry that
syncs metadata also needs a clean checkout of a commit on remote main.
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
trap cleanup_api_key EXIT
trap 'cleanup_api_key; exit 130' INT TERM HUP

skip_upload=0
skip_metadata_sync=0
archive_path=""
export_path=""
ipa_path=""
archive_path_owned=1
export_path_owned=1
ipa_path_owned=1
upload_ipa=""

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
    --upload-ipa)
      upload_ipa="${2:?missing value for --upload-ipa}"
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

# Manual packaging changes directory while zipping the app.
if [[ -n "$ipa_path" && "$ipa_path" != /* ]]; then
  ipa_path="$(pwd -P)/$ipa_path"
fi

# Refuse caller-owned outputs before credential access or metadata changes. The
# commit record next to the IPA is one of them, even when the IPA has been moved.
for output_path in "$archive_path" "$export_path" "$ipa_path" "${ipa_path:+$ipa_path.source}"; do
  if [[ -n "$output_path" && ( -e "$output_path" || -L "$output_path" ) ]]; then
    echo "release output already exists: $output_path" >&2
    exit 1
  fi
done

if [[ -n "$upload_ipa" ]]; then
  if [[ $skip_upload -eq 1 || -n "$archive_path$export_path$ipa_path" ]]; then
    echo "--upload-ipa cannot be combined with --skip-upload or an output path" >&2
    exit 1
  fi
  [[ -f "$upload_ipa" ]] || {
    echo "missing ipa: $upload_ipa" >&2
    exit 1
  }
  ipa_path="$upload_ipa"
  archive_path_owned=0
  export_path_owned=0
  ipa_path_owned=0
fi

working_folder_state() {
  if [[ -n "$(git -C "$repo_root" status --porcelain)" ]]; then
    print modified
  else
    print clean
  fi
}

require_metadata_checkout() {
  if [[ "$(working_folder_state)" != "clean" || "$(git -C "$repo_root" rev-parse HEAD)" != "$metadata_commit" ]]; then
    echo "refusing to sync metadata from a changed checkout" >&2
    return 1
  fi
}

require_commit_on_main() {
  git -C "$repo_root" fetch --quiet origin main
  git -C "$repo_root" merge-base --is-ancestor "$1" FETCH_HEAD || {
    echo "commit $1 is not on the remote main branch" >&2
    return 1
  }
}

# An uploaded build must lead back to a published commit.
if [[ -n "$upload_ipa" ]]; then
  source_record="$upload_ipa.source"
  [[ -f "$source_record" ]] || {
    echo "missing $source_record: only an ipa that this script built can be uploaded" >&2
    exit 1
  }
  source_commit="$(awk '$1 == "commit" {print $2}' "$source_record")"
  source_state="$(awk '$1 == "state" {print $2}' "$source_record")"
  recorded_hash="$(awk '$1 == "sha256" {print $2}' "$source_record")"
  [[ "$recorded_hash" == "$(shasum -a 256 "$upload_ipa" | awk '{print $1}')" ]] || {
    echo "the ipa has changed since it was built: $upload_ipa" >&2
    exit 1
  }
else
  source_commit="$(git -C "$repo_root" rev-parse HEAD)"
  source_state="$(working_folder_state)"
fi
if [[ $skip_upload -eq 0 ]]; then
  if [[ "$source_state" != "clean" ]]; then
    echo "refusing to upload a build with uncommitted changes" >&2
    exit 1
  fi
  require_commit_on_main "$source_commit"
elif [[ "$source_state" != "clean" ]]; then
  echo "warning: the working folder has uncommitted changes, so this build cannot be uploaded" >&2
fi
echo "==> Source commit: $source_commit ($source_state)"

metadata_commit=""
if [[ -n "$upload_ipa" && $skip_metadata_sync -eq 0 ]]; then
  metadata_commit="$(git -C "$repo_root" rev-parse HEAD)"
  require_metadata_checkout
  if [[ "$metadata_commit" != "$source_commit" ]]; then
    require_commit_on_main "$metadata_commit"
  fi
fi

if [[ -z "$api_key_path" ]]; then
  vault_item="${TERMEX_ASC_1PASSWORD_ITEM:?set it to the op://vault/item that holds the App Store Connect key, or set TERMEX_ASC_KEY_PATH}"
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

# The listing is written last. A missing text has to show before the long build.
if [[ $skip_upload -eq 0 && $skip_metadata_sync -eq 0 ]]; then
  "$repo_root/scripts/sync_app_store_metadata.sh" --marketing-version "$marketing_version" --validate-only
fi

base_name="Termex-${marketing_version}-${build_number}"
release_folder=""
outputs_validated=0
if [[ -z "$upload_ipa" && ( -z "$archive_path" || -z "$export_path" || -z "$ipa_path" ) ]]; then
  release_dir="${TERMEX_RELEASE_DIR:-$HOME/Library/Developer/Termex/Releases}"
  mkdir -p "$release_dir"
  # A new folder for each run, so that no run can overwrite an earlier build.
  release_folder="$(mktemp -d "$release_dir/$base_name.XXXXXX")"
  archive_path="${archive_path:-$release_folder/$base_name.xcarchive}"
  export_path="${export_path:-$release_folder/export}"
  ipa_path="${ipa_path:-$release_folder/$base_name.ipa}"
fi

# A build that did not pass the checks is worth nothing. One that did stays,
# even when the upload fails: it holds the only local crash symbols.
cleanup_release() {
  cleanup_api_key
  if [[ $outputs_validated -eq 1 ]]; then return 0; fi
  if [[ $archive_path_owned -eq 1 ]]; then rm -rf "$archive_path"; fi
  if [[ $export_path_owned -eq 1 ]]; then rm -rf "$export_path"; fi
  if [[ $ipa_path_owned -eq 1 ]]; then rm -rf "$ipa_path"; fi
  if [[ -n "$release_folder" ]]; then rmdir "$release_folder" 2>/dev/null || true; fi
  return 0
}
trap cleanup_release EXIT
trap 'cleanup_release; exit 130' INT TERM HUP

export_options_path="$(mktemp -t termex-release-export-options)"
export_log="$(mktemp -t termex-release-export-log)"
export_marker="$(mktemp -t termex-release-export-marker)"

# Everything that the checks unpack goes in here, so that one cleanup removes it
# however a check ends. If that fails, the key and the build are still handled.
validation_root=""
cleanup_validation() {
  [[ -z "$validation_root" ]] || rm -rf "$validation_root" || true
}

cleanup_temp_artifacts() {
  cleanup_validation
  cleanup_release
  rm -f "$export_options_path" "$export_log" "$export_marker"
}

trap cleanup_temp_artifacts EXIT
trap 'cleanup_temp_artifacts; exit 130' INT TERM HUP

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
  <string>${team_identifier}</string>
  <key>uploadSymbols</key>
  <true/>
</dict>
</plist>
EOF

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

# Checks the app and every extension in it, because App Store Connect refuses an
# extension whose version differs from the app's.
validate_ipa_metadata() {
  local ipa_file="$1"
  local expected_bundle_id="$2"
  local expected_version="$3"
  local expected_build="$4"
  local unpacked="$validation_root/metadata"
  local app_plist=""
  local info_plist=""
  local bundle=""
  local actual=""
  local failed=0

  mkdir "$unpacked"
  /usr/bin/unzip -qq "$ipa_file" 'Payload/*/Info.plist' -d "$unpacked" 2>/dev/null || true
  app_plist="$(find "$unpacked/Payload" -mindepth 2 -maxdepth 2 -path '*.app/Info.plist' -print -quit 2>/dev/null || true)"
  [[ -n "$app_plist" ]] || {
    echo "ipa has no app Info.plist: $ipa_file" >&2
    return 1
  }

  for info_plist in "$app_plist" "${app_plist:h}"/(PlugIns|Extensions)/*.appex/Info.plist(N); do
    bundle="${info_plist:h:t}"
    actual="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info_plist" 2>/dev/null || true)"
    if [[ "$info_plist" == "$app_plist" ]]; then
      [[ "$actual" == "$expected_bundle_id" ]] || {
        echo "ipa bundle id mismatch in $bundle: expected $expected_bundle_id, got ${actual:-none}" >&2
        failed=1
      }
    elif [[ "$actual" != "$expected_bundle_id".* ]]; then
      echo "ipa bundle id mismatch in $bundle: expected it to start with $expected_bundle_id., got ${actual:-none}" >&2
      failed=1
    fi
    actual="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_plist" 2>/dev/null || true)"
    [[ "$actual" == "$expected_version" ]] || {
      echo "ipa marketing version mismatch in $bundle: expected $expected_version, got ${actual:-none}" >&2
      failed=1
    }
    actual="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$info_plist" 2>/dev/null || true)"
    [[ "$actual" == "$expected_build" ]] || {
      echo "ipa build number mismatch in $bundle: expected $expected_build, got ${actual:-none}" >&2
      failed=1
    }
  done
  return $failed
}

validate_ipa_app_review_hardware_metadata() {
  local ipa_file="$1"
  local payload_member=""
  local info_plist="$validation_root/Info.plist"
  local required_capability_count=""
  local required_capability=""

  payload_member="$(/usr/bin/unzip -Z1 "$ipa_file" 'Payload/*.app/Info.plist' | head -n 1)"
  [[ -n "$payload_member" ]] || {
    echo "ipa has no app Info.plist: $ipa_file" >&2
    return 1
  }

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
  local entitlements_file="$validation_root/entitlements.plist"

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

  codesign -d --entitlements :- "$app_path" >"$entitlements_file" 2>/dev/null
  /usr/libexec/PlistBuddy -c "Print :application-identifier" "$entitlements_file" 2>/dev/null | "$rg_bin" -x "${expected_team_id}\\.${expected_bundle_id}" || {
    echo "signed app has wrong application-identifier entitlement: $app_path" >&2
    return 1
  }
  /usr/libexec/PlistBuddy -c "Print :com.apple.developer.team-identifier" "$entitlements_file" 2>/dev/null | "$rg_bin" -x "$expected_team_id" || {
    echo "signed app has wrong team entitlement: $app_path" >&2
    return 1
  }
  /usr/libexec/PlistBuddy -c "Print :get-task-allow" "$entitlements_file" 2>/dev/null | "$rg_bin" -x "false" || {
    echo "signed app still has get-task-allow enabled: $app_path" >&2
    return 1
  }
  # iCloud sync learns of changes on other devices through push. The source says
  # development; the export for the App Store must have replaced it.
  /usr/libexec/PlistBuddy -c "Print :aps-environment" "$entitlements_file" 2>/dev/null | "$rg_bin" -x "production" || {
    echo "signed app does not have aps-environment = production: $app_path" >&2
    return 1
  }
}

validate_ipa_signing() {
  local ipa_file="$1"
  local expected_team_id="$2"
  local expected_bundle_id="$3"
  local unzip_root="$validation_root/app"
  local app_path=""

  mkdir "$unzip_root"
  /usr/bin/unzip -qq "$ipa_file" -d "$unzip_root"
  app_path="$(find "$unzip_root/Payload" -maxdepth 1 -type d -name '*.app' -print -quit)"
  [[ -n "$app_path" ]] || {
    echo "ipa has no .app payload: $ipa_file" >&2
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
}

if [[ -z "$upload_ipa" ]]; then
  : >"$export_marker"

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

  # The early check was minutes ago, and another build can use the same path.
  if [[ -e "$ipa_path" || -L "$ipa_path" ]]; then
    echo "release output appeared during the build: $ipa_path" >&2
    exit 1
  fi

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
    (package_manual_ipa "$manual_root")
  fi
fi

validation_root="$(mktemp -d "${TMPDIR:-/tmp}/termex-ipa-validation.XXXXXX")"
# In subshells: zsh skips the EXIT trap when a command fails inside a function,
# and the key and the unchecked build would stay on disk.
(validate_ipa_metadata "$ipa_path" "$bundle_identifier" "$marketing_version" "$build_number")
(validate_ipa_app_review_hardware_metadata "$ipa_path")
(validate_ipa_signing "$ipa_path" "$team_identifier" "$bundle_identifier")
outputs_validated=1

# The upload can take long and does not need the unpacked app.
cleanup_validation

if [[ -z "$upload_ipa" ]]; then
  # The folder may have changed while the archive was built.
  if [[ "$(git -C "$repo_root" rev-parse HEAD)" != "$source_commit" || "$(working_folder_state)" != "clean" ]]; then
    source_state="modified"
  fi
  source_record="$ipa_path.source"
  source_record_text="commit $source_commit
state $source_state
sha256 $(shasum -a 256 "$ipa_path" | awk '{print $1}')"
  # The early check was minutes ago. With noclobber the shell creates the file or
  # fails, so a record that appeared since then is never replaced.
  if [[ -e "$source_record" || -L "$source_record" ]] ||
    ! (setopt noclobber; print -r -- "$source_record_text" > "$source_record"); then
    echo "cannot write the commit record: $source_record" >&2
    echo "Something else is there since the build started, or the folder cannot be written. Nothing was replaced or uploaded." >&2
    echo "The checked build is kept: $ipa_path" >&2
    echo "Archive with crash symbols: $archive_path" >&2
    echo "To upload it later, move the other file away and save these lines as $source_record:" >&2
    print -r -- "$source_record_text" >&2
    exit 1
  fi
fi
echo "==> IPA ready: $ipa_path"
echo "==> Source commit: $source_commit ($source_state)"
if [[ -n "$archive_path" ]]; then
  echo "==> Archive with crash symbols: $archive_path"
fi

if [[ $skip_upload -eq 1 ]]; then
  echo "==> Skipping upload. App Store Connect is unchanged."
  exit 0
fi
if [[ "$source_state" != "clean" ]]; then
  echo "refusing to upload: the working folder changed during the build" >&2
  exit 1
fi
if [[ -n "$metadata_commit" ]]; then
  require_metadata_checkout
fi

export API_PRIVATE_KEYS_DIR="$(dirname "$api_key_path")"

echo "==> Uploading to App Store Connect"
xcrun altool \
  --upload-package "$ipa_path" \
  --api-key "$api_key_id" \
  --api-issuer "$api_issuer_id" \
  --output-format json \
  --show-progress || {
    echo "The upload failed. The ipa is kept. Try again with: scripts/release_to_asc.sh --upload-ipa $ipa_path" >&2
    exit 1
  }

# Last, so that a failed build or upload leaves the store listing as it was.
if [[ $skip_metadata_sync -eq 0 ]]; then
  if [[ -n "$metadata_commit" ]] && ! require_metadata_checkout; then
    echo "The build is uploaded. Store metadata was not sent." >&2
    exit 1
  fi
  echo "==> Syncing App Store metadata for ${marketing_version}"
  "$repo_root/scripts/sync_app_store_metadata.sh" --marketing-version "$marketing_version" || {
    echo "The build is uploaded, but the store text is not complete. Run scripts/sync_app_store_metadata.sh again." >&2
    exit 1
  }
fi
