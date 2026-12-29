#!/bin/zsh
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
test_root="$(mktemp -d "${TMPDIR:-/tmp}/termex-release-path-test.XXXXXX")"
trap 'rm -rf "$test_root"' EXIT
mkdir -p "$test_root/repo/scripts" "$test_root/bin" "$test_root/Payload/Termex.app/PlugIns/TermexWidgets.appex" "$test_root/derived" "$test_root/cache"
cat > "$test_root/build-env.sh" <<ENV
XCODE_DERIVED_DATA_PATH='$test_root/derived'
SWIFTPM_SHARED_CACHE='$test_root/cache'
ENV
: > "$test_root/dummy-key"
cat > "$test_root/Payload/Termex.app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.termex</string><key>CFBundleShortVersionString</key><string>1.0</string><key>CFBundleVersion</key><string>1</string><key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array></dict></plist>
PLIST
cat > "$test_root/Payload/Termex.app/PlugIns/TermexWidgets.appex/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.termex.Widgets</string><key>CFBundleShortVersionString</key><string>1.0</string><key>CFBundleVersion</key><string>1</string></dict></plist>
PLIST
(cd "$test_root" && /usr/bin/zip -qr fixture.ipa Payload)
sed 's@<key>CFBundleVersion</key><string>1</string>@<key>CFBundleVersion</key><string>2</string>@' \
  "$test_root/Payload/Termex.app/PlugIns/TermexWidgets.appex/Info.plist" > "$test_root/widget.plist"
mv "$test_root/widget.plist" "$test_root/Payload/Termex.app/PlugIns/TermexWidgets.appex/Info.plist"
(cd "$test_root" && /usr/bin/zip -qr old-widget.ipa Payload)
sed 's@<string>arm64</string>@<string>armv7</string>@' "$test_root/Payload/Termex.app/Info.plist" > "$test_root/app.plist"
mv "$test_root/app.plist" "$test_root/Payload/Termex.app/Info.plist"
rm -rf "$test_root/Payload/Termex.app/PlugIns"
(cd "$test_root" && /usr/bin/zip -qr wrong-capability.ipa Payload)
# Both plists can be read, but the app itself fails its checksum when it is unpacked.
/usr/bin/unzip -qqo "$test_root/fixture.ipa" -d "$test_root"
print intact > "$test_root/Payload/Termex.app/Termex"
(cd "$test_root" && /usr/bin/zip -qr0 intact.ipa Payload)
LC_ALL=C perl -pe 's/intact/broken/' "$test_root/intact.ipa" > "$test_root/damaged.ipa"
cat > "$test_root/bin/xcodebuild" <<'MOCK'
#!/bin/zsh
set -eu
if [[ " $* " == *' -showBuildSettings '* ]]; then
  printf '    MARKETING_VERSION = 1.0\n    CURRENT_PROJECT_VERSION = 1\n    PRODUCT_BUNDLE_IDENTIFIER = test.termex\n    DEVELOPMENT_TEAM = TESTTEAM\n'
elif [[ " $* " == *' -exportArchive '* ]]; then
  if [[ "${TEST_FAIL_EXPORT_COPY:-0}" == 1 ]]; then
    # The fallback looks for a directory created after the export marker.
    sleep 1
    pipeline_root="$(mktemp -d "$TMPDIR/XcodeDistPipeline.XXXXXX")/Root"
    mkdir -p "$pipeline_root"
    /usr/bin/unzip -qq "$TEST_ROOT/fixture.ipa" -d "$pipeline_root"
    echo "error: exportArchive Copy failed" >&2
    exit 42
  fi
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == -exportPath ]]; then mkdir -p "$2"; cp "$TEST_ROOT/${TEST_FIXTURE_IPA:-fixture.ipa}" "$2/Termex.ipa"; break; fi
    shift
  done
else
  [[ ! -e "$TEST_ROOT/sync-called" ]] || { echo "store text was sent before the archive" >&2; exit 1; }
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == -archivePath ]]; then
      mkdir -p "$2"
      [[ -z "${TEST_LATE_FILE:-}" ]] || print late > "$TEST_LATE_FILE"
      [[ "${TEST_FAIL_ARCHIVE:-0}" != 1 ]] || exit 42
      break
    fi
    shift
  done
fi
MOCK
cat > "$test_root/bin/codesign" <<'MOCK'
#!/bin/zsh
if [[ -n "${TEST_INTERRUPT:-}" ]]; then
  # Like Ctrl-C in a terminal: the signal reaches the script and its running check.
  print -l "$TMPDIR"/termex-ipa-validation.*/app/Payload/*.app(N) > "$TEST_ROOT/interrupted"
  kill "-$TEST_INTERRUPT" -- "-$(ps -o pgid= -p $$ | tr -d ' ')"
  sleep 5
fi
if [[ " $* " == *' -dvv '* ]]; then
  printf 'Authority=Apple Distribution\nTeamIdentifier=TESTTEAM\n' >&2
else
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>aps-environment</key><string>${TEST_APS_ENVIRONMENT:-production}</string><key>application-identifier</key><string>TESTTEAM.test.termex</string><key>com.apple.developer.team-identifier</key><string>TESTTEAM</string><key>get-task-allow</key><false/></dict></plist>
PLIST
fi
MOCK
cat > "$test_root/bin/xcrun" <<'MOCK'
#!/bin/zsh
print upload > "$TEST_ROOT/upload-called"
[[ -z "$(print "$TEST_ROOT"/checked/tmp/termex-ipa-validation.??????(N))" ]] || { echo "the unpacked app was still there during the upload" >&2; exit 1; }
exit "${TEST_FAIL_UPLOAD:-0}"
MOCK
cat > "$test_root/bin/op" <<'MOCK'
#!/bin/zsh
print op > "$TEST_ROOT/op-called"
exit 99
MOCK
cat > "$test_root/repo/scripts/sync_app_store_metadata.sh" <<'MOCK'
#!/bin/zsh
[[ " $* " != *' --validate-only '* ]] || exit 0
print sync > "$TEST_ROOT/sync-called"
MOCK
chmod +x "$test_root/bin/"* "$test_root/repo/scripts/sync_app_store_metadata.sh"
# Keep the production export PATH isolation, but route xcodebuild to the fixture.
awk -v mock="$test_root/bin/xcodebuild" '{gsub(/xcodebuild/, mock); print}' "${TEST_RELEASE_SOURCE:-$repo_root/scripts/release_to_asc.sh}" > "$test_root/repo/scripts/release_to_asc.sh"
chmod +x "$test_root/repo/scripts/release_to_asc.sh"
# An upload needs a commit that is on the main branch of a remote.
git init -q --bare "$test_root/origin.git"
repo_git() { git -C "$test_root/repo" -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false "$@"; }
repo_git init -q
repo_git add scripts
repo_git commit -q -m fixture
repo_git branch -M main
repo_git remote add origin "$test_root/origin.git"
repo_git push -q origin main
export TERMEX_RELEASE_DIR="$test_root/releases"
reset_calls() { rm -f "$test_root/upload-called" "$test_root/sync-called"; }
kept_ipas() { print -l "$test_root"/releases/*/*.ipa(N); }
export TEST_ROOT="$test_root" TERMEX_BUILD_ENV="$test_root/build-env.sh"
export TERMEX_ASC_KEY_PATH="$test_root/dummy-key" TERMEX_ASC_KEY_ID=dummy TERMEX_ASC_ISSUER_ID=dummy
export PATH="$test_root/bin:$PATH"
release="$test_root/repo/scripts/release_to_asc.sh"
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
reset_calls
"$release" --archive-path "$test_root/upload-archive" --export-path "$test_root/upload-export" --ipa-path "$test_root/upload.ipa" || { echo "mock upload failed" >&2; exit 1; }
[[ -f "$test_root/upload-called" ]] || { echo "mock upload was not invoked" >&2; exit 1; }
[[ -f "$test_root/sync-called" ]] || { echo "store text was not sent after the upload" >&2; exit 1; }
grep -qx "commit $(repo_git rev-parse HEAD)" "$test_root/upload.ipa.source" || { echo "source commit was not recorded" >&2; exit 1; }
fi
if [[ "$case_name" == all || "$case_name" == defaults ]]; then
rm -rf "$test_root/releases"
reset_calls
"$release" --skip-upload
[[ ! -e "$test_root/upload-called" && ! -e "$test_root/sync-called" ]] || { echo "--skip-upload changed App Store Connect" >&2; exit 1; }
[[ $(kept_ipas | wc -l) -eq 1 && -n "$(print "$test_root"/releases/*/*.xcarchive(N))" ]] || { echo "validated build was not kept" >&2; exit 1; }

# A failed upload keeps the build, sends no store text, and can be repeated.
rm -rf "$test_root/releases"
if TEST_FAIL_UPLOAD=1 "$release"; then
  echo "mock upload failure was ignored" >&2; exit 1
fi
[[ $(kept_ipas | wc -l) -eq 1 && ! -e "$test_root/sync-called" ]] || { echo "failed upload lost the build or changed the store text" >&2; exit 1; }
reset_calls
"$release" --upload-ipa "$(kept_ipas)" --skip-metadata-sync
[[ -f "$test_root/upload-called" && $(kept_ipas | wc -l) -eq 1 ]] || { echo "existing ipa was not uploaded" >&2; exit 1; }
print changed >> "$(kept_ipas)"
reset_calls
if "$release" --upload-ipa "$(kept_ipas)" --skip-metadata-sync; then
  echo "a changed ipa was accepted" >&2; exit 1
fi
[[ ! -e "$test_root/upload-called" ]] || { echo "a changed ipa was uploaded" >&2; exit 1; }

# A build that fails or does not pass the checks leaves nothing behind.
rm -rf "$test_root/releases"
if TEST_FAIL_ARCHIVE=1 "$release" --skip-upload; then
  echo "mock archive failure was ignored" >&2; exit 1
fi
if TEST_FIXTURE_IPA=old-widget.ipa "$release" --skip-upload > "$test_root/output" 2>&1; then
  echo "a widget with another build number was accepted" >&2; exit 1
fi
grep -q 'build number mismatch in TermexWidgets.appex' "$test_root/output" || { echo "release failed for a reason other than the widget" >&2; exit 1; }
if TEST_APS_ENVIRONMENT=development "$release" --skip-upload > "$test_root/output" 2>&1; then
  echo "a build with the development push environment was accepted" >&2; exit 1
fi
grep -q 'does not have aps-environment = production' "$test_root/output" || { echo "release failed for a reason other than the push environment" >&2; exit 1; }
[[ -z "$(print "$test_root"/releases/*(N))" ]] || { echo "failed build was not cleaned" >&2; exit 1; }
fi
if [[ "$case_name" == all || "$case_name" == source ]]; then
reset_calls
print change > "$test_root/repo/uncommitted"
if "$release" --skip-metadata-sync; then
  echo "uncommitted changes were accepted for an upload" >&2; exit 1
fi
"$release" --skip-upload --archive-path "$test_root/dirty-archive" --export-path "$test_root/dirty-export" --ipa-path "$test_root/dirty.ipa"
if "$release" --upload-ipa "$test_root/dirty.ipa" --skip-metadata-sync; then
  echo "an ipa with uncommitted changes was accepted for an upload" >&2; exit 1
fi
repo_git add uncommitted
repo_git commit -q -m unpublished
if "$release" --skip-metadata-sync; then
  echo "an unpublished commit was accepted for an upload" >&2; exit 1
fi
[[ ! -e "$test_root/upload-called" ]] || { echo "an untraceable build was uploaded" >&2; exit 1; }
repo_git reset -q --hard HEAD~1
fi
if [[ "$case_name" == all || "$case_name" == preserve ]]; then
"$release" --skip-upload --skip-metadata-sync --archive-path "$test_root/new-archive" --export-path "$test_root/new-export" --ipa-path "$test_root/new.ipa"
[[ -f "$test_root/new.ipa" && -d "$test_root/new-archive" && -d "$test_root/new-export" ]] || { echo "release failed to preserve supplied outputs" >&2; exit 1; }
fi
if [[ "$case_name" == all || "$case_name" == retry-metadata ]]; then
  retry_ipa="$test_root/retry-metadata.ipa"
  reset_calls
  "$release" --skip-upload --archive-path "$test_root/retry-archive" \
    --export-path "$test_root/retry-export" --ipa-path "$retry_ipa"

  retry_listing="$test_root/repo/whats_new.txt"
  print 'Unpublished listing text' > "$retry_listing"
  if "$release" --upload-ipa "$retry_ipa" > "$test_root/output" 2>&1; then
    echo "metadata retry accepted a dirty checkout" >&2
    exit 1
  fi
  grep -qxF 'refusing to sync metadata from a changed checkout' "$test_root/output"
  [[ ! -e "$test_root/upload-called" && ! -e "$test_root/sync-called" ]]

  "$release" --upload-ipa "$retry_ipa" --skip-metadata-sync
  [[ -f "$test_root/upload-called" && ! -e "$test_root/sync-called" ]]
  reset_calls

  repo_git add whats_new.txt
  repo_git commit -q -m 'Unpublished listing'
  if "$release" --upload-ipa "$retry_ipa" > "$test_root/output" 2>&1; then
    echo "metadata retry accepted an unpublished commit" >&2
    exit 1
  fi
  grep -qxF "commit $(repo_git rev-parse HEAD) is not on the remote main branch" "$test_root/output"
  [[ ! -e "$test_root/upload-called" && ! -e "$test_root/sync-called" ]]

  repo_git reset -q --hard HEAD~1
  "$release" --upload-ipa "$retry_ipa"
  [[ -f "$test_root/upload-called" && -f "$test_root/sync-called" ]]
fi
if [[ "$case_name" == all || "$case_name" == relative-ipa ]]; then
  for filename in 'relative.ipa' 'relative name.ipa'; do
    standard="$test_root/standard-export"
    fallback="$test_root/fallback-export"
    mkdir -p "$standard" "$fallback" "$fallback/temp"
    (cd "$standard" && "$release" --skip-upload --archive-path "$standard/$filename.archive" \
      --export-path "$standard/$filename.export" --ipa-path "$filename")
    (cd "$fallback" && TMPDIR="$fallback/temp" TEST_FAIL_EXPORT_COPY=1 \
      "$release" --skip-upload --archive-path "$fallback/$filename.archive" \
      --export-path "$fallback/$filename.export" --ipa-path "$filename")
    [[ -f "$standard/$filename" && -f "$fallback/$filename" ]]
    [[ -f "$standard/$filename.source" && -f "$fallback/$filename.source" ]]
    cmp <(/usr/bin/unzip -p "$standard/$filename" Payload/Termex.app/Info.plist) \
      <(/usr/bin/unzip -p "$fallback/$filename" Payload/Termex.app/Info.plist)
  done
fi
if [[ "$case_name" == all || "$case_name" == validation ]]; then
# Each run removes only what its own checks unpacked, whatever their result.
checked="$test_root/checked"
rm -rf "$test_root/releases"
mkdir -p "$checked/tmp/termex-ipa-validation.other" "$checked/input" "$test_root/releases/earlier/Termex.xcarchive"
print other > "$checked/tmp/termex-ipa-validation.other/sentinel"
print other > "$checked/tmp/sentinel"
print symbols > "$test_root/releases/earlier/Termex.xcarchive/sentinel"
print ipa > "$test_root/releases/earlier/Termex.ipa"
for name in fixture old-widget wrong-capability damaged; do
  cp "$test_root/$name.ipa" "$checked/input/$name.ipa"
  {
    print "commit $(repo_git rev-parse HEAD)"
    print "state clean"
    print "sha256 $(shasum -a 256 "$checked/input/$name.ipa" | awk '{print $1}')"
  } > "$checked/input/$name.ipa.source"
done
snapshot() {
  find "$checked" "$test_root/releases/earlier" -print | LC_ALL=C sort
  find "$checked" "$test_root/releases/earlier" -type f -exec shasum -a 256 {} + | LC_ALL=C sort
}
before="$(snapshot)"
# Usage: check_run STATUS MESSAGE IPA_NAME [VARIABLE=VALUE ...]
# Runs one ipa as a new build and as an existing one, each in its own process group.
check_run() {
  local expected="$1" message="$2" name="$3" mode="" result=0
  shift 3
  for mode in build existing; do
    local arguments=(--skip-upload)
    [[ "$mode" == build ]] || arguments=(--upload-ipa "$checked/input/$name.ipa" --skip-metadata-sync)
    reset_calls
    rm -f "$test_root/interrupted"
    result=0
    env TMPDIR="$checked/tmp" TEST_FIXTURE_IPA="$name.ipa" "$@" \
      perl -e 'setpgrp(0, 0); exec @ARGV or die' "$release" "${arguments[@]}" > "$test_root/output" 2>&1 || result=$?
    [[ $result -eq $expected ]] || { cat "$test_root/output" >&2; echo "$mode of $name.ipa returned $result, not $expected ($*)" >&2; exit 1; }
    grep -q -- "$message" "$test_root/output" || { cat "$test_root/output" >&2; echo "$mode of $name.ipa did not report: $message" >&2; exit 1; }
    [[ "$(snapshot)" == "$before" ]] || { diff <(print -r -- "$before") <(snapshot) >&2 || true; echo "$mode of $name.ipa left files or changed others ($*)" >&2; exit 1; }
    if [[ $expected -eq 0 && "$mode" == build ]]; then
      [[ $(kept_ipas | wc -l) -eq 2 && -n "$(print "$test_root"/releases/Termex-*/*.xcarchive(N))" ]] || { echo "validated build was not kept" >&2; exit 1; }
      rm -rf "$test_root"/releases/Termex-*
    fi
    [[ -z "$(print "$test_root"/releases/Termex-*(N))" ]] || { echo "$mode of $name.ipa left an unchecked build" >&2; exit 1; }
    [[ $expected -eq 0 || ! -e "$test_root/upload-called" ]] || { echo "$mode of $name.ipa was uploaded" >&2; exit 1; }
  done
}
check_run 0 'IPA ready' fixture
check_run 1 'build number mismatch in TermexWidgets.appex' old-widget
check_run 1 'UIRequiredDeviceCapabilities=arm64' wrong-capability
check_run 2 'bad CRC' damaged
check_run 1 'does not have aps-environment = production' fixture TEST_APS_ENVIRONMENT=development
for signal in INT TERM; do
  check_run 130 'Source commit' fixture "TEST_INTERRUPT=$signal"
  grep -q '\.app$' "$test_root/interrupted" || { echo "the $signal did not arrive while the app was unpacked" >&2; exit 1; }
done
fi
if [[ "$case_name" == all || "$case_name" == record ]]; then
# The IPA of an earlier build was moved away, but its commit record stayed.
reset_calls
rm -f "$test_root/op-called"
print 'commit earlier' > "$test_root/moved.ipa.source"
ln -s "$test_root/nowhere" "$test_root/linked.ipa.source"
for name in moved linked; do
  if env -u TERMEX_ASC_KEY_PATH -u TERMEX_ASC_KEY_ID -u TERMEX_ASC_ISSUER_ID "$release" --skip-upload \
    --archive-path "$test_root/$name-archive" --export-path "$test_root/$name-export" --ipa-path "$test_root/$name.ipa" > "$test_root/output" 2>&1; then
    echo "release unexpectedly accepted an existing commit record" >&2; exit 1
  fi
  grep -qxF "release output already exists: $test_root/$name.ipa.source" "$test_root/output" || { echo "release failed for a reason other than the commit record" >&2; exit 1; }
  [[ -z "$(print "$test_root/$name"{.ipa,-archive,-export}(N))" && ! -e "$test_root/op-called" ]] || { echo "release started work before refusing the commit record" >&2; exit 1; }
done
[[ "$(cat "$test_root/moved.ipa.source")" == 'commit earlier' && -L "$test_root/linked.ipa.source" && ! -e "$test_root/nowhere" ]] || { echo "release damaged an existing commit record" >&2; exit 1; }

# An IPA that another build has put there meanwhile is not replaced.
if TEST_LATE_FILE="$test_root/other.ipa" "$release" --skip-upload \
  --archive-path "$test_root/other-archive" --export-path "$test_root/other-export" --ipa-path "$test_root/other.ipa" > "$test_root/output" 2>&1; then
  echo "release unexpectedly replaced a late ipa" >&2; exit 1
fi
grep -qxF "release output appeared during the build: $test_root/other.ipa" "$test_root/output" || { echo "release failed for a reason other than the late ipa" >&2; exit 1; }
[[ "$(cat "$test_root/other.ipa")" == late && ! -e "$test_root/other.ipa.source" && -d "$test_root/other-archive" ]] || { echo "release damaged a late ipa or its own archive" >&2; exit 1; }

# A record that appears during the build stays too, and so does the checked build.
if TEST_LATE_FILE="$test_root/late.ipa.source" "$release" \
  --archive-path "$test_root/late-archive" --export-path "$test_root/late-export" --ipa-path "$test_root/late.ipa" > "$test_root/output" 2>&1; then
  echo "release unexpectedly replaced a late commit record" >&2; exit 1
fi
grep -qxF "cannot write the commit record: $test_root/late.ipa.source" "$test_root/output" || { echo "release failed for a reason other than the late commit record" >&2; exit 1; }
[[ "$(cat "$test_root/late.ipa.source")" == late ]] || { echo "release damaged a late commit record" >&2; exit 1; }
[[ -f "$test_root/late.ipa" && -d "$test_root/late-archive" && -d "$test_root/late-export" ]] || { echo "release discarded a checked build" >&2; exit 1; }
[[ ! -e "$test_root/upload-called" && ! -e "$test_root/sync-called" ]] || { echo "release uploaded a build without its commit record" >&2; exit 1; }
# The printed lines are enough to upload the kept build.
tail -n 3 "$test_root/output" > "$test_root/late.ipa.source"
"$release" --upload-ipa "$test_root/late.ipa" --skip-metadata-sync
[[ -f "$test_root/upload-called" ]] || { echo "the kept build was not uploaded" >&2; exit 1; }
fi
echo "release path regression passed ($case_name)"
