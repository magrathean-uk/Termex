#!/usr/bin/env bash
# Builds mosh.xcframework and Protobuf_C_.xcframework from the unpacked source archive, for the
# platforms that Termex uses. Works without a network connection and installs nothing.
#
# Usage: build.sh [WORK_FOLDER]          (default: ./work, results in WORK_FOLDER/out)
#   SLICES="ios simulator macos"         platforms to build
#   PARTS="protobuf mosh"                libraries to build
#   JOBS=4                               compiler processes at a time
#   PROTOC=/path/to/protoc               use this Protocol Buffers 3.21 compiler, do not build one
# Needs: Xcode, autoconf, automake, and cmake unless PROTOC is set.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="${1:-$root/work}"
mkdir -p "$work"
work="$(cd "$work" && pwd)"
out="$work/out"
jobs="${JOBS:-4}"
slices="${SLICES:-ios simulator macos}"
parts="${PARTS:-protobuf mosh}"
min_ios=14.0
min_macos=11.0
min_macos_protobuf=12.1

for tool in autoreconf automake xcrun; do
  command -v "$tool" >/dev/null || { echo "missing: $tool" >&2; exit 1; }
done
[[ "$root$work" != *" "* ]] || { echo "the path must not contain a space" >&2; exit 1; }
mkdir -p "$out"

# One Mosh file includes the curses headers without using them. The iOS SDK has none, so those of the
# macOS SDK serve for every platform.
curses="$work/curses"
mkdir -p "$curses"
for header in curses.h ncurses.h ncurses_dll.h term.h unctrl.h; do
  cp "$(xcrun --sdk macosx --show-sdk-path)/usr/include/$header" "$curses/"
done

# ---------------------------------------------------------------- the protobuf compiler
if [[ -z "${PROTOC:-}" ]]; then
  echo "==> protoc"
  cmake -S "$root/protobuf" -B "$work/protoc" -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_STANDARD=17 \
    -Dprotobuf_BUILD_TESTS=OFF -Dprotobuf_WITH_ZLIB=OFF -Dprotobuf_BUILD_SHARED_LIBS=OFF > "$work/protoc.log"
  cmake --build "$work/protoc" --target protoc -j "$jobs" >> "$work/protoc.log"
  PROTOC="$work/protoc/protoc"
fi
"$PROTOC" --version

# ---------------------------------------------------------------- settings of a platform
platform() {
  case "$1" in
    ios)       sdk=iphoneos;        archs="arm64 arm64e";  pb_archs="arm64";        platform_name=iPhoneOS ;;
    simulator) sdk=iphonesimulator; archs="x86_64 arm64";  pb_archs="x86_64 arm64"; platform_name=iPhoneSimulator ;;
    macos)     sdk=macosx;          archs="x86_64 arm64";  pb_archs="x86_64 arm64"; platform_name=MacOSX ;;
    *) echo "unknown platform: $1" >&2; exit 2 ;;
  esac
  minimum="$min_ios"
  pb_minimum="$min_ios"
  if [[ "$1" == macos ]]; then minimum="$min_macos"; pb_minimum="$min_macos_protobuf"; fi
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
}

plist() { # name identifier version minimum
  local minimum_key=MinimumOSVersion
  [[ "$platform_name" == MacOSX ]] && minimum_key=LSMinimumSystemVersion
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$1</string>
  <key>CFBundleIdentifier</key><string>$2</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$3</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$platform_name</string></array>
  <key>$minimum_key</key><string>$4</string>
</dict>
</plist>
PLIST
}

# macOS frameworks keep their files in Versions/A.
macos_layout() { # framework name
  (cd "$1"
    mkdir -p Versions/A/Resources
    mv "$2" Headers Modules Versions/A/
    mv Info.plist Versions/A/Resources/
    ln -s A Versions/Current
    for item in "$2" Headers Modules Resources; do ln -s "Versions/Current/$item" "$item"; done)
}

# ---------------------------------------------------------------- Protocol Buffers runtime
# The files that protobuf/Protobuf-C++.podspec names, compiled as the pod of protobuf-apple does.
protobuf_files() { # extensions as a find expression
  (cd "$root/protobuf/src" &&
    find google/protobuf google/protobuf/stubs google/protobuf/io google/protobuf/util google/protobuf/util/internal \
      -maxdepth 1 -type f \( "$@" \) \
      ! -name '*_test.h' ! -name '*_test.cc' ! -name '*_test.inc' ! -name '*_unittest.h' ! -name '*_unittest.cc' |
      grep -v -E '^google/protobuf/(test_util[^/]*\.(h|cc)|map_lite_test_util\.(h|cc)|map_test_util[^/]*|reflection_tester\.(h|cc))$' |
      LC_ALL=C sort)
}

build_protobuf() { # platform
  local slice="$1" framework="$out/$1/Protobuf_C_.framework" arch libraries=()
  platform "$slice"
  rm -rf "$framework"
  mkdir -p "$framework/Headers" "$framework/Modules"
  for arch in $pb_archs; do
    echo "==> Protobuf_C_ $slice $arch"
    local objects="$work/protobuf-$slice-$arch"
    local flags="-arch $arch -isysroot $sysroot -m$sdk-version-min=$pb_minimum"
    rm -rf "$objects"; mkdir -p "$objects"
    # shellcheck disable=SC2016
    protobuf_files -name '*.cc' | FLAGS="$flags" SOURCE="$root/protobuf/src" OBJECTS="$objects" \
      xargs -P "$jobs" -n 1 sh -c 'xcrun clang++ -std=gnu++14 -Os -g -DNDEBUG -w -fembed-bitcode $FLAGS \
        -I"$SOURCE" -c "$SOURCE/$1" -o "$OBJECTS/$(echo "$1" | tr / _).o"' compile
    # shellcheck disable=SC2086
    xcrun clang++ $flags -dynamiclib -fembed-bitcode -install_name @rpath/Protobuf_C_.framework/Protobuf_C_ \
      -current_version 1 -compatibility_version 1 "$objects"/*.o -o "$objects/Protobuf_C_"
    libraries+=("$objects/Protobuf_C_")
  done
  lipo -create "${libraries[@]}" -output "$framework/Protobuf_C_"
  protobuf_files -name '*.h' -o -name '*.inc' | while read -r header; do
    mkdir -p "$framework/Headers/$(dirname "$header")"
    cp "$root/protobuf/src/$header" "$framework/Headers/$header"
  done
  { printf '#ifdef __OBJC__\n#import <Foundation/Foundation.h>\n#endif\n\n'
    protobuf_files -name '*.h' | sed 's/.*/#import "&"/'; } > "$framework/Headers/Protobuf-C++-umbrella.h"
  printf 'framework module Protobuf_C_ {\n  umbrella header "Protobuf-C++-umbrella.h"\n\n  export *\n  module * { export * }\n}\n' \
    > "$framework/Modules/module.modulemap"
  plist Protobuf_C_ org.cocoapods.Protobuf-C- 3.21.9 "$pb_minimum" > "$framework/Info.plist"
  if [[ "$slice" == macos ]]; then macos_layout "$framework" Protobuf_C_; fi
}

# ---------------------------------------------------------------- Mosh
# The same flags and steps as mosh-apple/Sources/build/main.swift.
build_mosh() { # platform
  local slice="$1" framework="$out/$1/mosh.framework" arch libraries=()
  platform "$slice"
  rm -rf "$framework"
  mkdir -p "$framework/Headers" "$framework/Modules"
  for arch in $archs; do
    echo "==> mosh $slice $arch"
    local tree="$work/mosh-$slice-$arch"
    local flags="-O3 -fembed-bitcode -arch $arch -isysroot $sysroot -m$sdk-version-min=$minimum"
    rm -rf "$tree"; cp -R "$root/mosh" "$tree"
    (cd "$tree"
      export ac_cv_path_PROTOC="$PROTOC"
      export protobuf_CFLAGS="-I$root/protobuf/src" protobuf_LIBS="$out/$slice/Protobuf_C_.framework"
      export TINFO_CFLAGS="-I$curses" TINFO_LIBS="-lncurses"
      CC="$(xcrun -find clang)"; export CC
      export CPP="$CC -E" CFLAGS="$flags" CPPFLAGS="$flags"
      AR="$(xcrun -find ar)"; RANLIB="$(xcrun -find ranlib)"; export AR RANLIB
      export LDFLAGS="-Wc,-fembed-bitcode -arch $arch -isysroot $sysroot"
      ./autogen.sh &&
      ./configure --prefix="$tree/installed" --disable-server --disable-client --enable-ios-controller \
        --host="$arch-apple-darwin" &&
      make -j "$jobs") > "$tree.log" 2>&1 || { tail -40 "$tree.log" >&2; exit 1; }
    xcrun libtool -static -o "$tree/libmosh.a" "$tree"/src/crypto/libmoshcrypto.a \
      "$tree"/src/network/libmoshnetwork.a "$tree"/src/protobufs/libmoshprotos.a \
      "$tree"/src/statesync/libmoshstatesync.a "$tree"/src/terminal/libmoshterminal.a \
      "$tree"/src/frontend/libmoshiosclient.a "$tree"/src/util/libmoshutil.a
    libraries+=("$tree/libmosh.a")
  done
  lipo -create "${libraries[@]}" -output "$framework/mosh"
  cp "$root/mosh/src/frontend/moshiosbridge.h" "$framework/Headers/"
  printf 'module mosh {\n  umbrella "."\n\n  export *\n}' > "$framework/Modules/module.modulemap"
  plist mosh org.mosh 1.4.0 "$minimum" > "$framework/Info.plist"
  if [[ "$slice" == macos ]]; then macos_layout "$framework" mosh; fi
}

mosh_frameworks=()
protobuf_frameworks=()
for slice in $slices; do
  if [[ " $parts " == *" protobuf "* ]]; then
    build_protobuf "$slice"
    protobuf_frameworks+=(-framework "$out/$slice/Protobuf_C_.framework")
  fi
  if [[ " $parts " == *" mosh "* ]]; then
    build_mosh "$slice"
    mosh_frameworks+=(-framework "$out/$slice/mosh.framework")
  fi
done
if [[ ${#mosh_frameworks[@]} -gt 0 ]]; then
  rm -rf "$out/mosh.xcframework"
  xcodebuild -create-xcframework "${mosh_frameworks[@]}" -output "$out/mosh.xcframework"
fi
if [[ ${#protobuf_frameworks[@]} -gt 0 ]]; then
  rm -rf "$out/Protobuf_C_.xcframework"
  xcodebuild -create-xcframework "${protobuf_frameworks[@]}" -output "$out/Protobuf_C_.xcframework"
fi
echo "==> done: $out"
