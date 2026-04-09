#!/bin/zsh
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/release_to_asc.sh [--skip-upload] [--archive-path PATH] [--export-path PATH] [--ipa-path PATH]

Builds the Termex release archive, exports an App Store package, falls back to
manual IPA packaging if Xcode's export rsync step fails, and uploads to App
Store Connect unless --skip-upload is passed.
EOF
}

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
project_path="$repo_root/Termex.xcodeproj"
scheme_name="Termex (Release)"

api_key_path="${TERMEX_ASC_KEY_PATH:-$HOME/dev/creds/AuthKey_96SRQR4URV.p8}"
api_key_id="${TERMEX_ASC_KEY_ID:-96SRQR4URV}"
api_issuer_id="${TERMEX_ASC_ISSUER_ID:-68675105-ed73-42b2-82dc-2110ada5ee03}"

skip_upload=0
archive_path=""
export_path=""
ipa_path=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-upload)
      skip_upload=1
      shift
      ;;
    --archive-path)
      archive_path="${2:?missing value for --archive-path}"
      shift 2
      ;;
    --export-path)
      export_path="${2:?missing value for --export-path}"
      shift 2
      ;;
    --ipa-path)
      ipa_path="${2:?missing value for --ipa-path}"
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

[[ -f "$api_key_path" ]] || {
  echo "missing App Store Connect key: $api_key_path" >&2
  exit 1
}

build_settings="$(xcodebuild -project "$project_path" -scheme "$scheme_name" -configuration Release -showBuildSettings 2>/dev/null)"
marketing_version="$(printf '%s\n' "$build_settings" | awk -F'= ' '/MARKETING_VERSION = / {print $2; exit}')"
build_number="$(printf '%s\n' "$build_settings" | awk -F'= ' '/CURRENT_PROJECT_VERSION = / {print $2; exit}')"

[[ -n "$marketing_version" ]] || {
  echo "failed to read MARKETING_VERSION" >&2
  exit 1
}
[[ -n "$build_number" ]] || {
  echo "failed to read CURRENT_PROJECT_VERSION" >&2
  exit 1
}

base_name="Termex-${marketing_version}-${build_number}"
archive_path="${archive_path:-/tmp/${base_name}.xcarchive}"
export_path="${export_path:-/tmp/${base_name}-export}"
ipa_path="${ipa_path:-/tmp/${base_name}.ipa}"
export_options_path="/tmp/${base_name}-exportOptions.plist"
export_log="$(mktemp -t termex-release-export)"

rm -rf "$archive_path" "$export_path"
rm -f "$ipa_path" "$export_options_path"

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

echo "==> Archiving ${marketing_version} (${build_number})"
xcodebuild \
  -project "$project_path" \
  -scheme "$scheme_name" \
  -destination 'generic/platform=iOS' \
  -archivePath "$archive_path" \
  -authenticationKeyPath "$api_key_path" \
  -authenticationKeyID "$api_key_id" \
  -authenticationKeyIssuerID "$api_issuer_id" \
  -allowProvisioningUpdates \
  archive

echo "==> Exporting archive"
set +e
xcodebuild \
  -exportArchive \
  -archivePath "$archive_path" \
  -exportPath "$export_path" \
  -exportOptionsPlist "$export_options_path" \
  -authenticationKeyPath "$api_key_path" \
  -authenticationKeyID "$api_key_id" \
  -authenticationKeyIssuerID "$api_issuer_id" \
  2>&1 | tee "$export_log"
export_status=${pipestatus[1]}
set -e

find_manual_pipeline_root() {
  local temp_root="${TMPDIR:-/tmp}"
  temp_root="${temp_root%/}"
  local latest_payload
  latest_payload="$(
    find "$temp_root" -maxdepth 3 -type d -path "$temp_root/XcodeDistPipeline.*/Root/Payload" -print0 2>/dev/null \
      | xargs -0 stat -f '%m %N' 2>/dev/null \
      | sort -nr \
      | head -n 1 \
      | cut -d' ' -f2-
  )"
  [[ -n "$latest_payload" ]] || return 1
  dirname "$latest_payload"
}

package_manual_ipa() {
  local root_path="$1"
  [[ -d "$root_path/Payload" ]] || {
    echo "manual package root has no Payload: $root_path" >&2
    return 1
  }
  rm -f "$ipa_path"
  (
    cd "$root_path"
    if [[ -d SwiftSupport ]]; then
      /usr/bin/zip -qry "$ipa_path" Payload SwiftSupport
    else
      /usr/bin/zip -qry "$ipa_path" Payload
    fi
  )
}

if [[ $export_status -eq 0 ]]; then
  exported_ipa="$(find "$export_path" -maxdepth 1 -name '*.ipa' -print -quit)"
  [[ -n "$exported_ipa" ]] || {
    echo "xcodebuild export succeeded but no ipa found in $export_path" >&2
    exit 1
  }
  cp "$exported_ipa" "$ipa_path"
else
  grep -q "error: exportArchive Copy failed" "$export_log" || exit "$export_status"
  manual_root="$(find_manual_pipeline_root || true)"
  [[ -n "$manual_root" ]] || {
    echo "export failed and manual packaging root was not found" >&2
    exit "$export_status"
  }
  echo "==> Xcode export hit rsync copy bug. Packaging IPA from $manual_root"
  package_manual_ipa "$manual_root"
fi

echo "==> IPA ready: $ipa_path"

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
