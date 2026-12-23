#!/usr/bin/env bash
# Builds every Termex fuzz target with -sanitize=fuzzer,address and copies the binaries to $FZ/bin/<target>.
# Run from anywhere inside the source tree: on a Linux x86_64 machine, or inside the
# swift:6.4-noble container on AIRR (aarch64; see fuzz/Containerfile and fuzz/README.md). Idempotent.
#
#   FZ                 output root        (default /work/fuzz-termex)
#   FUZZ_SWIFT_ROOT    toolchain install  (default /work/fuzz-swift-toolchain, shared with the nodex campaign)
#   SWIFT_VERSION      release to install when no suitable swiftc is on PATH (default 6.4.4)
#   HOSTMAN_JOBS       parallelism hint, halved here (default 8)
#   FUZZ_TARGETS       space separated subset to build (default: all)
#   FUZZ_SWIFTPM_CACHE SwiftPM cache dir (default $FZ/cache), set it to share dependency checkouts
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FZ="${FZ:-/work/fuzz-termex}"
JOBS=$(( ${HOSTMAN_JOBS:-8} / 2 ))
[ "$JOBS" -ge 1 ] || JOBS=1
TARGETS="${FUZZ_TARGETS:-ssh-packet ssh-message ssh-kex ssh-hybrid-kex openssh-key terminal-utf8 terminal-osc7}"

# --- toolchain: use a Swift 6.4 or newer 6.x already on PATH (container), else the shared swift.org install ---
have_swift6() { command -v swiftc >/dev/null 2>&1 && swiftc --version 2>&1 | grep -Eq 'Swift version 6\.([4-9]|[1-9][0-9])'; }
if ! have_swift6; then
  FUZZ_SWIFT_ROOT="${FUZZ_SWIFT_ROOT:-/work/fuzz-swift-toolchain}" bash "$HERE/install-toolchain.sh"
  export PATH="${FUZZ_SWIFT_ROOT:-/work/fuzz-swift-toolchain}/current/usr/bin:$PATH"
  # If a shared library were missing, `apt-get download <pkg>` + `dpkg -x` into $FUZZ_SWIFT_ROOT/deps and set this:
  if [ -d "${FUZZ_SWIFT_ROOT:-/work/fuzz-swift-toolchain}/deps/usr/lib" ]; then
    export LD_LIBRARY_PATH="${FUZZ_SWIFT_ROOT:-/work/fuzz-swift-toolchain}/deps/usr/lib/$(uname -m)-linux-gnu:${LD_LIBRARY_PATH:-}"
  fi
fi
swiftc --version | head -1

mkdir -p "$FZ/bin" "$FZ/build" "$FZ/cache" "$FZ/tmp"
export TMPDIR="${TMPDIR:-$FZ/tmp}"

# Symlinks to unchanged product sources (kept out of git, recreated here).
bash "$HERE/make-links.sh"

cd "$HERE"
# Every Swift module (product sources, swift-nio, swift-crypto) gets ASan + libFuzzer coverage; the one C target we
# own (CBcrypt) is instrumented through cSettings in Package.swift. swift-crypto's BoringSSL is not instrumented.
SANITIZE=(-Xswiftc -sanitize=fuzzer,address)
for t in $TARGETS; do
  echo "== building $t"
  swift build -c release --product "$t" --scratch-path "$FZ/build" --cache-path "${FUZZ_SWIFTPM_CACHE:-$FZ/cache}" \
    -j "$JOBS" "${SANITIZE[@]}"
  cp -f "$FZ/build/release/$t" "$FZ/bin/$t"
done

# C++ targets against upstream mosh 1.4.0 (needs protoc, libprotobuf-dev, zlib1g-dev, libncurses-dev). FUZZ_MOSH=0 skips.
if [ "${FUZZ_MOSH:-1}" = 1 ] && [ -z "${FUZZ_TARGETS:-}" ]; then
  echo "== building mosh-terminal mosh-fragment"
  FZ="$FZ" HOSTMAN_JOBS="${HOSTMAN_JOBS:-8}" bash "$HERE/mosh/build-mosh.sh"
fi
ls -l "$FZ/bin"
