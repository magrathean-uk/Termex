#!/usr/bin/env bash
# Builds the two mosh libFuzzer targets (mosh-terminal, mosh-fragment) against upstream mosh 1.4.0 sources,
# with ASan, -DNDEBUG (so only mosh's own fatal_assert checks stay active). Architecture-neutral C++.
# Needs: clang++ with the libFuzzer runtime (the swift.org toolchain has both), protoc, libprotobuf-dev, zlib1g-dev, curl.
# Env: FZ (work dir, default /work/fuzz-termex), CXX (default: toolchain clang++, else clang++ on PATH).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FZ="${FZ:-/work/fuzz-termex}"
MOSH_VERSION=1.4.0
MOSH_SHA256=872e4b134e5df29c8933dff12350785054d2fd2839b5ae6b5587b14db1465ddd
MOSH_URL="https://github.com/mobile-shell/mosh/releases/download/mosh-${MOSH_VERSION}/mosh-${MOSH_VERSION}.tar.gz"
W="$FZ/mosh"
mkdir -p "$W" "$FZ/bin"

CXX="${CXX:-}"
if [ -z "$CXX" ]; then
  for c in "${FUZZ_SWIFT_ROOT:-/work/fuzz-swift-toolchain}/current/usr/bin/clang++" "$(command -v clang++ || true)"; do
    [ -n "$c" ] && [ -x "$c" ] && { CXX="$c"; break; }
  done
fi
[ -n "$CXX" ] || { echo "no clang++" >&2; exit 1; }

if [ ! -d "$W/mosh-$MOSH_VERSION/src" ]; then
  curl -fsSL -o "$W/mosh.tgz" "$MOSH_URL"
  echo "$MOSH_SHA256  $W/mosh.tgz" | sha256sum -c -
  tar -xzf "$W/mosh.tgz" -C "$W"
fi
SRC="$W/mosh-$MOSH_VERSION/src"
OBJ="$W/obj"; GEN="$W/gen"
mkdir -p "$OBJ" "$GEN"

protoc --proto_path="$SRC/protobufs" --cpp_out="$GEN" "$SRC"/protobufs/*.proto

INC="-I$HERE -I$GEN -I$SRC/terminal -I$SRC/statesync -I$SRC/network -I$SRC/util -I$SRC/crypto -I$SRC/protobufs"
CXXFLAGS="-std=c++17 -O1 -g -DNDEBUG -fno-omit-frame-pointer -fsanitize=fuzzer-no-link,address -w $INC"

LIBSRC="$SRC/terminal/parser.cc $SRC/terminal/parserstate.cc $SRC/terminal/parseraction.cc \
 $SRC/terminal/terminal.cc $SRC/terminal/terminaldispatcher.cc $SRC/terminal/terminaldisplay.cc \
 $SRC/terminal/terminaldisplayinit.cc $SRC/terminal/terminalframebuffer.cc $SRC/terminal/terminalfunctions.cc \
 $SRC/terminal/terminaluserinput.cc $SRC/statesync/completeterminal.cc $SRC/statesync/user.cc \
 $SRC/network/compressor.cc $SRC/network/transportfragment.cc $SRC/util/timestamp.cc \
 $GEN/hostinput.pb.cc $GEN/userinput.pb.cc $GEN/transportinstruction.pb.cc"

JOBS="${HOSTMAN_JOBS:-4}"
for f in $LIBSRC; do
  o="$OBJ/$(basename "${f%.cc}").o"
  [ "$o" -nt "$f" ] || echo "$CXX $CXXFLAGS -c $f -o $o"
done | xargs -P "$JOBS" -I{} sh -c '{}'
objs=""; for f in $LIBSRC; do objs="$objs $OBJ/$(basename "${f%.cc}").o"; done

for t in mosh-terminal mosh-fragment; do
  src="$HERE/${t//-/_}.cc"
  # gold prints one harmless "Cannot export local symbol __asan_check_*" warning per symbol; drop them.
  "$CXX" $CXXFLAGS "$src" $objs -fsanitize=fuzzer,address -lprotobuf -lz -ltinfo -o "$FZ/bin/$t" \
    2> >(grep -v 'Cannot export local symbol' >&2)
  echo "built $FZ/bin/$t"
done
