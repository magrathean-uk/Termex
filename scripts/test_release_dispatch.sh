#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

test -x "$repo_root/scripts/release_to_asc.sh" || {
  echo "missing executable release_to_asc.sh" >&2
  exit 1
}

build_settings="$(xcodebuild -project Termex.xcodeproj -scheme 'Termex (Release)' -configuration Release -showBuildSettings 2>/dev/null)"
identity="$(printf '%s\n' "$build_settings" | awk -F'= ' '/CODE_SIGN_IDENTITY = / {print $2; exit}')"

if [[ "$identity" == "Apple Development" ]]; then
  echo "release still signs with Apple Development" >&2
  exit 1
fi

echo "release dispatch config looks ready"
