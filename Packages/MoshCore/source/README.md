# Source of the Mosh library in Termex

Termex links a prebuilt Mosh library. This page names the source that it was built from and explains how to build it again. The complete source is published as one archive under [mosh-source-1.4.0+blink-18.4.5](https://github.com/magrathean-uk/Termex/releases/tag/mosh-source-1.4.0+blink-18.4.5), which also contains this page.

The archive belongs to Termex 2026.12.0, 2027.1.0 and every later version until `Packages/MoshCore/Package.swift` links another Mosh release.

## What Termex ships

| Binary | Where it comes from | SHA-256 of the archive |
| --- | --- | --- |
| `mosh.xcframework`, a static library | `mosh.xcframework.zip` of [blinksh/mosh-apple v1.4.0+blink-18.4.5](https://github.com/blinksh/mosh-apple/releases/tag/v1.4.0+blink-18.4.5) | `d6dce7664ecce1b15931d6b0b8aaf3b1cacebe390669df960fe47318cb0dda05` |
| `Protobuf_C_.xcframework`, a dynamic library | `Protobuf_C_-static.xcframework.zip` of [blinksh/protobuf-apple v3.21.1](https://github.com/blinksh/protobuf-apple/releases/tag/v3.21.1). Its file name says "static", but the libraries in it are dynamic. | `a74e23890cf2093047544e18e999f493cf90be42a0ebd1bf5d4c0252d7cf377a` |

## Which source it was built from

[`sources.txt`](sources.txt) holds the exact commits.

| Folder in the archive | What it is | Licence |
| --- | --- | --- |
| `mosh` | [blinksh/mosh](https://github.com/blinksh/mosh) at `3640d36`: Mosh 1.4.0, later changes of the Mosh project up to `1105d48`, and the changes by Blink | GPL-3.0-or-later (`COPYING`, `COPYING.iOS`) |
| `mosh-apple` | [blinksh/mosh-apple](https://github.com/blinksh/mosh-apple) at `eefe690`: the original build script, `Sources/build/main.swift`, and the CI job that ran it | None stated |
| `FMake` | [blinksh/FMake](https://github.com/blinksh/FMake) 0.0.18: helper package of both build scripts, with the compiler flags | None stated |
| `protobuf` | [Protocol Buffers](https://github.com/protocolbuffers/protobuf) 3.21.9 at `90b73ac`, unchanged | BSD-3-Clause (`LICENSE`) |
| `protobuf-apple` | [blinksh/protobuf-apple](https://github.com/blinksh/protobuf-apple) at `a0015af`: the original build script and `Podfile` for Protocol Buffers | None stated |

Nothing in these folders is changed. Termex uses the library as Blink publishes it and adds no change of its own to Mosh or Protocol Buffers.

Blink's changes to Mosh are the iOS client (`src/frontend/iosclient.*`, `src/frontend/moshiosbridge.*`), saving and restoring a session (`src/protobufs/restoration.proto`), the display setup without a terminal database (`src/terminal/terminaldisplayinit_ios.cc`), more text styles, the prediction option and a character width table for Unicode 17. To see all of them, compare the folder with tag `mosh-1.4.0` of [mobile-shell/mosh](https://github.com/mobile-shell/mosh).

Mosh itself contains code with its own notices, which are kept in the files: the OCB cipher mode by Ted Krovetz (`src/crypto/ocb_internal.cc`, ISC licence, and `src/crypto/ae.h`, public domain) and the character width table (`src/util/widechar_width.h`, made with [widecharwidth](https://github.com/ridiculousfish/widecharwidth), CC0).

AES, zlib and the C++ library are not in the binary. They come from the operating system.

## How this was established

- `Package.swift` fixes the SHA-256 of `mosh.xcframework.zip`, and the release that offers it was built by the CI job at `eefe690`. The build script at that commit names Mosh commit `3640d36`.
- The debug data in the shipped library names Xcode 16.4, Apple clang 17.0.0 (clang-1700.0.13.5), the iOS 18.5 SDK and the paths of that CI job. It also names the source line of every declaration. Of the 2,370 in files written by hand, 2,361 fit commit `3640d36`, and the other nine are names from compiler macros. With the commit of Blink's previous release 146 differ, and with Mosh 1.4.0 it is 2,000.
- All 130 Protocol Buffers headers in the framework are identical to those of tag `v3.21.9`. The framework itself says 3.21.9 and Xcode 13.2.1.

## Build it

You need a Mac with Xcode, `autoconf`, `automake` and `cmake`. Unpack the archive in a folder whose path has no space, and run:

```bash
./build.sh
```

The script needs no network connection and installs nothing. It builds the Protocol Buffers compiler, the Protocol Buffers library and Mosh for iOS devices, the iOS simulator and macOS. The results are `work/out/mosh.xcframework` and `work/out/Protobuf_C_.xcframework`. The head of the script lists its options, for example `SLICES=ios` for devices only.

To use your own build in Termex, copy both frameworks to `Packages/MoshCore` and give the `mosh` target in `Package.swift` a `path` in place of `url` and `checksum`, as the `Protobuf_C_` target has it.

The script follows the original build scripts and differs from them in these points:

- It builds only the platforms that Termex uses. The original also builds for tvOS, watchOS and Mac Catalyst.
- It builds `protoc` from the enclosed Protocol Buffers source. The original took version 21 from Homebrew. For Mosh's files, 3.21.9 and 21.12 generate the same code apart from the version number in one check.
- It takes the curses headers from the macOS SDK. The original took them from Homebrew. One Mosh file includes them and uses nothing from them.
- It compiles Protocol Buffers directly, from the files that its `Protobuf-C++.podspec` names. The original used CocoaPods, which adds an empty class and two version symbols.
- It writes plain version numbers into the `Info.plist` files.

## Comparison with the shipped library

The archive was built on 24 December 2026 with Xcode 27.3, autoconf 2.73, automake 1.20 and cmake 4.5.2, and compared with the shipped library:

- For every architecture of the three platforms, Mosh exports the same 630 symbols (without inlined template code, which each compiler names in its own way).
- On arm64 for iOS devices, both hold the same 30 object files, and all 3,616 declarations in the debug data of the shipped library are in the rebuilt one at the same file and line. The code is 232,660 bytes long, in the shipped library 233,988.
- On macOS, both refuse a malformed key with the same message and send their first packet for a valid one.
- `MoshCoreBridge`, the part of Termex that calls Mosh, compiles against the rebuilt frameworks.

The files are not identical byte for byte, because Mosh was built with Xcode 16.4 and Protocol Buffers with Xcode 13.2.1. A session with a server was not part of the comparison.

## Make the archive

The archive itself is made in a checkout of [Termex](https://github.com/magrathean-uk/Termex), not from the archive: `Packages/MoshCore/source/make-archive.sh OUTPUT_FOLDER` fetches the commits in `sources.txt` from GitHub and writes the archive, the licence text and their checksums. It needs `git` and a network connection. The same commits and the same version of these scripts give the same archive on the same system.

The source is published as a release and not kept in this repository, because it consists of about 2,500 files with 39 MB, most of them from Protocol Buffers.
