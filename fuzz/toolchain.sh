# Sourced by the scripts here, with $HERE set: puts a Swift 6.4 or newer 6.x on PATH. One that is there already (the
# container) is used as it is; otherwise the swift.org release of install-toolchain.sh, by its own folder, because the
# shared `current` link may point to another release.
# shellcheck shell=bash
have_swift6() { command -v swiftc >/dev/null 2>&1 && swiftc --version 2>&1 | grep -Eq 'Swift version 6\.([4-9]|[1-9][0-9])'; }
if ! have_swift6; then
  export SWIFT_VERSION="${SWIFT_VERSION:-6.4.4}" FUZZ_SWIFT_ROOT="${FUZZ_SWIFT_ROOT:-/work/fuzz-swift-toolchain}"
  printf '%s\n' "$SWIFT_VERSION" | grep -Eq '^6\.([4-9]|[1-9][0-9])(\.|$)' ||
    { echo "SWIFT_VERSION=$SWIFT_VERSION is too old: the package needs Swift 6.4 or a newer 6.x" >&2; exit 1; }
  bash "$HERE/install-toolchain.sh"
  export PATH="$FUZZ_SWIFT_ROOT/$SWIFT_VERSION/usr/bin:$PATH"
  # If a shared library were missing, `apt-get download <pkg>` + `dpkg -x` into $FUZZ_SWIFT_ROOT/deps and set this:
  if [ -d "$FUZZ_SWIFT_ROOT/deps/usr/lib" ]; then
    export LD_LIBRARY_PATH="$FUZZ_SWIFT_ROOT/deps/usr/lib/$(uname -m)-linux-gnu:${LD_LIBRARY_PATH:-}"
  fi
fi
