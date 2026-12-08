#!/usr/bin/env bash
# Builds the (non-fuzzing) seedgen tool and writes the ML-KEM / hybrid KEX seeds that need real key material to
# $FZ/seeds-gen. The committed copies live in fuzz/seeds/{ssh-hybrid-kex,ssh-kex}; rerun only to refresh them.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FZ="${FZ:-/work/fuzz-termex}"
if ! command -v swiftc >/dev/null 2>&1; then
  FUZZ_SWIFT_ROOT="${FUZZ_SWIFT_ROOT:-/work/fuzz-swift-toolchain}" bash "$HERE/install-toolchain.sh"
  export PATH="${FUZZ_SWIFT_ROOT:-/work/fuzz-swift-toolchain}/current/usr/bin:$PATH"
fi
mkdir -p "$FZ/build-plain" "$FZ/cache" "$FZ/tmp"
export TMPDIR="${TMPDIR:-$FZ/tmp}"
bash "$HERE/make-links.sh"
cd "$HERE"
swift build -c release --product seedgen --scratch-path "$FZ/build-plain" --cache-path "$FZ/cache" -j "$(( ${HOSTMAN_JOBS:-8} / 2 ))"
rm -rf "$FZ/seeds-gen"
"$FZ/build-plain/release/seedgen" "$FZ/seeds-gen"
