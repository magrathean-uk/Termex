#!/bin/zsh
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/sync_app_store_metadata.sh [--marketing-version VERSION] [--skip-review-notes] [--validate-only]

Creates or updates the App Store version for the given Termex marketing
version, then syncs metadata from marketing/app-store/v<VERSION>/metadata/
through asc-cli. --validate-only checks the local metadata without contacting
App Store Connect.

Every locale folder of the version is sent. Set TERMEX_METADATA_LOCALES to a
comma-separated list to send only some of them.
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
python_bin="${TERMEX_PYTHON_BIN:-/usr/bin/python3}"
if [[ ! -x "$python_bin" ]]; then
  python_bin="$(command -v python3)"
fi

asc_cli_root="${TERMEX_ASC_CLI_ROOT:-$repo_root/../asc-cli}"
asc_bin_path="${TERMEX_ASC_BIN:-}"
app_id="${TERMEX_ASC_APP_ID:-6759266993}"
app_name="${TERMEX_APP_NAME:-Termex}"
platform="${TERMEX_ASC_PLATFORM:-ios}"
privacy_policy_url="${TERMEX_PRIVACY_POLICY_URL:-https://magrathean.uk/solutions/termex/privacy/}"
marketing_url="${TERMEX_MARKETING_URL:-https://magrathean.uk/solutions/termex/}"
support_url="${TERMEX_SUPPORT_URL:-https://magrathean.uk/solutions/termex/#support}"
review_notes_locale="${TERMEX_REVIEW_NOTES_LOCALE:-en-GB}"
metadata_locales="${TERMEX_METADATA_LOCALES:-}"

marketing_version=""
skip_review_notes=0
validate_only=0
listing_failed=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --marketing-version)
      marketing_version="${2:?missing value for --marketing-version}"
      shift 2
      ;;
    --skip-review-notes)
      skip_review_notes=1
      shift
      ;;
    --validate-only)
      validate_only=1
      shift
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

if [[ -z "$marketing_version" ]]; then
  build_settings="$(xcodebuild -project "$project_path" -scheme "$scheme_name" -configuration Release -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" -showBuildSettings 2>/dev/null)"
  marketing_version="$(printf '%s\n' "$build_settings" | awk -F'= ' '/^[[:space:]]*MARKETING_VERSION[[:space:]]*=/ {print $2; exit}')"
fi

[[ -n "$marketing_version" ]] || {
  echo "failed to resolve marketing version" >&2
  exit 1
}

metadata_root="$repo_root/marketing/app-store/v${marketing_version}/metadata"
[[ -d "$metadata_root" ]] || {
  echo "missing metadata directory: $metadata_root" >&2
  exit 1
}

locale_is_requested() {
  [[ -z "$metadata_locales" || ",$metadata_locales," == *",$1,"* ]]
}

# The limits of App Store Connect, in characters.
check_length() {
  local file="$1"
  local limit="$2"
  local length
  length="$("$python_bin" -c 'import sys; print(len(open(sys.argv[1], encoding="utf-8").read().strip()))' "$file")"
  (( length <= limit )) || {
    echo "metadata file has $length characters, at most $limit are allowed: $file" >&2
    exit 1
  }
}

validated_locale_count=0
for locale_dir in "$metadata_root"/*(/N); do
  locale="${locale_dir:t}"
  locale_is_requested "$locale" || continue
  validated_locale_count=$((validated_locale_count + 1))
  for required_file in description.txt keywords.txt promotional_text.txt subtitle.txt whats_new.txt; do
    [[ -f "$locale_dir/$required_file" ]] || {
      echo "missing metadata file: $locale_dir/$required_file" >&2
      exit 1
    }
  done
  check_length "$locale_dir/description.txt" 4000
  check_length "$locale_dir/keywords.txt" 100
  check_length "$locale_dir/promotional_text.txt" 170
  check_length "$locale_dir/subtitle.txt" 30
  check_length "$locale_dir/whats_new.txt" 4000
  "$rg_bin" -Fqx 'Terms of Use (EULA): https://magrathean.uk/solutions/termex/terms/' "$locale_dir/description.txt" || {
    echo "description is missing the Termex EULA link: $locale_dir/description.txt" >&2
    exit 1
  }
done

if (( validated_locale_count == 0 )); then
  echo "no metadata locales matched '${metadata_locales:-any}' under $metadata_root" >&2
  exit 1
fi

if [[ $validate_only -eq 1 ]]; then
  echo "validated local App Store metadata for ${marketing_version}"
  exit 0
fi

if [[ ! -x "$asc_bin_path" && -x "$asc_cli_root/.build/debug/asc" ]]; then
  asc_bin_path="$asc_cli_root/.build/debug/asc"
fi

if [[ -x "$asc_bin_path" ]]; then
  asc_cmd=("$asc_bin_path")
else
  [[ -d "$asc_cli_root" ]] || {
    echo "missing asc-cli checkout: $asc_cli_root" >&2
    exit 1
  }
  asc_cmd=(swift run --package-path "$asc_cli_root" asc)
fi

# How App Store Connect says that a field cannot change in the present state.
locked_field_pattern="INVALID_STATE|STATE_ERROR|can ?not be (edited|modified)|not acceptable for the current resource state"

run_asc() {
  "${asc_cmd[@]}" "$@"
}

json_first_id() {
  local payload="$1"
  JSON_PAYLOAD="$payload" "$python_bin" - <<'PY'
import json
import os
payload = json.loads(os.environ["JSON_PAYLOAD"])
items = payload.get("data", [])
if items:
    value = items[0].get("id")
    if value:
        print(value)
PY
}

json_find_id() {
  local payload="$1"
  local key="$2"
  local expected="$3"
  JSON_PAYLOAD="$payload" "$python_bin" - "$key" "$expected" <<'PY'
import json, sys
import os
key, expected = sys.argv[1], sys.argv[2]
payload = json.loads(os.environ["JSON_PAYLOAD"])
for item in payload.get("data", []):
    if str(item.get(key, "")) == expected:
        value = item.get("id")
        if value:
            print(value)
            break
PY
}

read_trimmed_file() {
  local path="$1"
  "$python_bin" - "$path" <<'PY'
from pathlib import Path
import sys
print(Path(sys.argv[1]).read_text().strip())
PY
}

run_asc auth check >/dev/null

versions_json="$(run_asc versions list --app-id "$app_id" --output json)"
version_id="$(json_find_id "$versions_json" versionString "$marketing_version")"
if [[ -z "${version_id:-}" ]]; then
  created_version_json="$(run_asc versions create --app-id "$app_id" --version "$marketing_version" --platform "$platform" --output json)"
  version_id="$(printf '%s' "$created_version_json" | "$python_bin" -c 'import json,sys; payload=json.load(sys.stdin); print(payload["data"]["id"])')"
fi

app_infos_json="$(run_asc app-infos list --app-id "$app_id" --output json)"
app_info_id="$(json_first_id "$app_infos_json")"
[[ -n "${app_info_id:-}" ]] || {
  echo "failed to resolve app info id for app $app_id" >&2
  exit 1
}

for locale_dir in "$metadata_root"/*(/N); do
  locale="${locale_dir:t}"
  locale_is_requested "$locale" || continue
  echo "==> Sending the $locale listing"
  description_file="$locale_dir/description.txt"
  keywords_file="$locale_dir/keywords.txt"
  promotional_text_file="$locale_dir/promotional_text.txt"
  review_notes_file="$locale_dir/review_notes.txt"
  subtitle_file="$locale_dir/subtitle.txt"
  whats_new_file="$locale_dir/whats_new.txt"
  name_file="$locale_dir/name.txt"

  app_info_localizations_json="$(run_asc app-info-localizations list --app-info-id "$app_info_id" --output json)"
  app_info_localization_id="$(json_find_id "$app_info_localizations_json" locale "$locale")"
  if [[ -z "${app_info_localization_id:-}" ]]; then
    echo "warning: App Store Connect has no app information for $locale, so its subtitle and privacy address were not sent" >&2
  else
    subtitle_value="$(read_trimmed_file "$subtitle_file")"
    # App Store Connect locks these fields while a version is in review or on
    # sale. Only that answer is harmless; anything else fails the run.
    app_info_status=0
    app_info_output="$(run_asc app-info-localizations update \
      --localization-id "$app_info_localization_id" \
      --subtitle "$subtitle_value" \
      --privacy-policy-url "$privacy_policy_url" \
      2>&1)" || app_info_status=$?
    if [[ $app_info_status -ne 0 ]]; then
      printf '%s\n' "$app_info_output" >&2
      if printf '%s\n' "$app_info_output" | "$rg_bin" -qi "$locked_field_pattern"; then
        echo "warning: the subtitle and privacy address for $locale are locked in App Store Connect and were not changed" >&2
      else
        echo "failed to update the subtitle and privacy address for $locale" >&2
        listing_failed=1
      fi
    fi
  fi

  version_localizations_json="$(run_asc version-localizations list --version-id "$version_id" --output json)"
  version_localization_id="$(json_find_id "$version_localizations_json" locale "$locale")"
  if [[ -z "${version_localization_id:-}" ]]; then
    created_version_localization_json="$(run_asc version-localizations create --version-id "$version_id" --locale "$locale" --output json)"
    version_localization_id="$(printf '%s' "$created_version_localization_json" | "$python_bin" -c 'import json,sys; payload=json.load(sys.stdin); print(payload["data"]["id"])')"
  fi

  run_asc version-localizations update \
    --localization-id "$version_localization_id" \
    --whats-new "$(cat "$whats_new_file")" \
    --description "$(cat "$description_file")" \
    --keywords "$(read_trimmed_file "$keywords_file")" \
    --marketing-url "$marketing_url" \
    --support-url "$support_url" \
    --promotional-text "$(read_trimmed_file "$promotional_text_file")" \
    >/dev/null

  if [[ $skip_review_notes -eq 0 && "$locale" == "$review_notes_locale" && -f "$review_notes_file" ]]; then
    run_asc version-review-detail update \
      --version-id "$version_id" \
      --notes "$(cat "$review_notes_file")" \
      >/dev/null
  fi
done

if [[ $listing_failed -ne 0 ]]; then
  echo "App Store metadata for ${marketing_version} is not complete" >&2
  exit 1
fi
echo "synced App Store metadata for ${marketing_version}"
