#!/bin/zsh
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
test_root="$(mktemp -d "${TMPDIR:-/tmp}/termex-release-path-test.XXXXXX")"
export SKIP_DSYM_UPLOAD=1
trap 'rm -rf "$test_root"' EXIT
mkdir -p "$test_root/scripts" "$test_root/bin" "$test_root/Payload/Termex.app" "$test_root/derived" "$test_root/cache"
cat > "$test_root/build-env.sh" <<ENV
XCODE_DERIVED_DATA_PATH='$test_root/derived'
SWIFTPM_SHARED_CACHE='$test_root/cache'
ENV
: > "$test_root/dummy-key"
cat > "$test_root/Payload/Termex.app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.termex</string><key>CFBundleShortVersionString</key><string>1.0</string><key>CFBundleVersion</key><string>1</string><key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array></dict></plist>
PLIST
(cd "$test_root" && /usr/bin/zip -qr fixture.ipa Payload)
cat > "$test_root/bin/xcodebuild" <<'MOCK'
#!/bin/zsh
set -eu
if [[ " $* " == *' -showBuildSettings '* ]]; then
  printf '    MARKETING_VERSION = 1.0\n    CURRENT_PROJECT_VERSION = 1\n    PRODUCT_BUNDLE_IDENTIFIER = test.termex\n    DEVELOPMENT_TEAM = TESTTEAM\n'
elif [[ " $* " == *' -exportArchive '* ]]; then
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == -exportPath ]]; then mkdir -p "$2"; cp "$TEST_ROOT/fixture.ipa" "$2/Termex.ipa"; break; fi
    shift
  done
else
  if [[ "${TEST_ASSERT_CLEAN_DEFAULTS:-0}" == 1 ]]; then
    [[ ! -e "$TEST_ROOT/Termex-1.0-1.xcarchive" && ! -e "$TEST_ROOT/Termex-1.0-1-export" && ! -e "$TEST_ROOT/Termex-1.0-1.ipa" ]] || { echo "stale owned defaults reached archive" >&2; exit 1; }
  fi
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == -archivePath ]]; then mkdir -p "$2"; [[ "${TEST_FAIL_ARCHIVE:-0}" != 1 ]] || exit 42; break; fi
    shift
  done
fi
MOCK
cat > "$test_root/bin/codesign" <<'MOCK'
#!/bin/zsh
if [[ " $* " == *' -dvv '* ]]; then
  printf 'Authority=Apple Distribution\nTeamIdentifier=TESTTEAM\n' >&2
else
  cat <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>application-identifier</key><string>TESTTEAM.test.termex</string><key>com.apple.developer.team-identifier</key><string>TESTTEAM</string><key>get-task-allow</key><false/></dict></plist>
PLIST
fi
MOCK
cat > "$test_root/bin/xcrun" <<'MOCK'
#!/bin/zsh
print upload > "$TEST_ROOT/upload-called"
exit 0
MOCK
cat > "$test_root/bin/op" <<'MOCK'
#!/bin/zsh
print op > "$TEST_ROOT/op-called"
exit 99
MOCK
cat > "$test_root/scripts/sync_app_store_metadata.sh" <<'MOCK'
#!/bin/zsh
print sync > "$TEST_ROOT/sync-called"
MOCK
chmod +x "$test_root/bin/"* "$test_root/scripts/sync_app_store_metadata.sh"
# Keep the production export PATH isolation, but route xcodebuild to the fixture.
awk -v mock="$test_root/bin/xcodebuild" '{gsub(/xcodebuild/, mock); print}' "${TEST_RELEASE_SOURCE:-$repo_root/scripts/release_to_asc.sh}" > "$test_root/scripts/release_to_asc.sh"
chmod +x "$test_root/scripts/release_to_asc.sh"
export TEST_ROOT="$test_root" TERMEX_BUILD_ENV="$test_root/build-env.sh"
export TERMEX_ASC_KEY_PATH="$test_root/dummy-key" TERMEX_ASC_KEY_ID=dummy TERMEX_ASC_ISSUER_ID=dummy
export PATH="$test_root/bin:$PATH"
release="$test_root/scripts/release_to_asc.sh"
case_name="${TEST_RELEASE_CASE:-all}"
if [[ "$case_name" == all || "$case_name" == protection ]]; then
mkdir -p "$test_root/archive" "$test_root/export"
print archive > "$test_root/archive/sentinel"
print export > "$test_root/export/sentinel"
print ipa > "$test_root/existing.ipa"
for flag target in --archive-path "$test_root/archive" --export-path "$test_root/export" --ipa-path "$test_root/existing.ipa"; do
  if "$release" --skip-upload --skip-metadata-sync "$flag" "$target" > "$test_root/output" 2>&1; then
    echo "release unexpectedly accepted existing $flag" >&2; exit 1
  fi
  [[ -f "$test_root/archive/sentinel" && -f "$test_root/export/sentinel" && "$(cat "$test_root/existing.ipa")" == ipa ]] || {
    echo "release damaged a caller-supplied path" >&2; exit 1
  }
done
# A refused caller path must fail before any credential or metadata operation.
if env -u TERMEX_ASC_KEY_PATH -u TERMEX_ASC_KEY_ID -u TERMEX_ASC_ISSUER_ID "$release" --archive-path "$test_root/archive" > "$test_root/output" 2>&1; then
  echo "release unexpectedly accepted existing path without credentials" >&2; exit 1
fi
[[ ! -e "$test_root/op-called" && ! -e "$test_root/sync-called" ]] || { echo "release performed external work before refusing path" >&2; exit 1; }
if "$release" --archive-path "$test_root/archive" > "$test_root/output" 2>&1; then
  echo "release unexpectedly accepted existing path before metadata sync" >&2; exit 1
fi
[[ ! -e "$test_root/sync-called" ]] || { echo "release synced metadata before refusing path" >&2; exit 1; }
"${TERMEX_RG_BIN:-$(command -v rg)}" -q 'release output already exists' "$test_root/output" || { echo "release failed for a reason other than the output precondition" >&2; exit 1; }
fi
if [[ "$case_name" == all || "$case_name" == upload ]]; then
"$release" --skip-metadata-sync --archive-path "$test_root/upload-archive" --export-path "$test_root/upload-export" --ipa-path "$test_root/upload.ipa" || { echo "mock upload failed" >&2; exit 1; }
[[ -f "$test_root/upload-called" ]] || { echo "mock upload was not invoked" >&2; exit 1; }
fi
if [[ "$case_name" == all || "$case_name" == defaults ]]; then
# Use isolated default names, keeping actual /tmp output outside the fixture untouched.
sed -i '' "s@/tmp/\${base_name}@$test_root/\${base_name}@g" "$release"
mkdir -p "$test_root/Termex-1.0-1.xcarchive" "$test_root/Termex-1.0-1-export"
"$release" --skip-upload --skip-metadata-sync --ipa-path "$test_root/preflight.ipa"
[[ ! -e "$test_root/Termex-1.0-1.xcarchive" && ! -e "$test_root/Termex-1.0-1-export" ]] || { echo "script-owned preflight outputs remain" >&2; exit 1; }
mkdir -p "$test_root/Termex-1.0-1.xcarchive" "$test_root/Termex-1.0-1-export"
mkdir -p "$test_root/Termex-1.0-1.ipa"
print stale > "$test_root/Termex-1.0-1.ipa/sentinel"
export TEST_ASSERT_CLEAN_DEFAULTS=1
"$release" --skip-upload
"$release"
[[ ! -e "$test_root/Termex-1.0-1.xcarchive" && ! -e "$test_root/Termex-1.0-1-export" && ! -e "$test_root/Termex-1.0-1.ipa" ]] || { echo "script-owned outputs remain" >&2; exit 1; }
if TEST_FAIL_ARCHIVE=1 "$release" --skip-upload --skip-metadata-sync; then
  echo "mock archive failure was ignored" >&2; exit 1
fi
[[ ! -e "$test_root/Termex-1.0-1.xcarchive" ]] || { echo "failed archive was not cleaned" >&2; exit 1; }
fi
if [[ "$case_name" == all || "$case_name" == preserve ]]; then
"$release" --skip-upload --skip-metadata-sync --archive-path "$test_root/new-archive" --export-path "$test_root/new-export" --ipa-path "$test_root/new.ipa"
[[ -f "$test_root/new.ipa" && -d "$test_root/new-archive" && -d "$test_root/new-export" ]] || { echo "release failed to preserve supplied outputs" >&2; exit 1; }
fi
echo "release path regression passed ($case_name)"
