# Third-party notices

This page lists the third-party material in Termex, with versions, licences and the
upstream notice texts that [NOTICE](../../NOTICE) refers to.

It follows the release review boundary in [licensing guidance](licensing.md). Versions
come from the Package.resolved files at repository commit 5e301e9; licences and copyright
holders come from each component's own licence file, notice file or source headers at the
resolved revision.

## Components in the app

The app target links these components.

| Component | Version | Licence (SPDX) | Copyright holder | Source |
| --- | --- | --- | --- | --- |
| SwiftTerm (vendored, `Packages/SwiftTerm`) | Modified copy of 1.20.0 (commit `5d14406`) | MIT | Miguel de Icaza; the xterm.js authors; SourceLair Private Company; Christopher Jeffrey | https://github.com/migueldeicaza/SwiftTerm |
| swift-nio-ssh (vendored, `Packages/swift-nio-ssh`) | Modified copy of 0.3.5 (commit `791437a`) | Apache-2.0 | Apple Inc. and the SwiftNIO project authors | https://github.com/Joannis/swift-nio-ssh, a fork of https://github.com/apple/swift-nio-ssh |
| SwiftNIO | 2.106.1 (`ba59188`) | Apache-2.0 | Apple Inc. and the SwiftNIO project authors | https://github.com/apple/swift-nio |
| Swift Crypto | 5.4.0 (`df01f95`) | Apache-2.0 | Apple Inc. and the SwiftCrypto project authors | https://github.com/apple/swift-crypto |
| BoringSSL, compiled into Swift Crypto's CryptoExtras | Revision `d6467d0` as vendored in Swift Crypto 5.4.0 | Apache-2.0 | The OpenSSL Project Authors; The BoringSSL Authors; Oracle and/or its affiliates (some files); the fiat-crypto authors (`third_party/fiat`) | https://boringssl.googlesource.com/boringssl |
| SwiftASN1 | 1.8.1 (`298eca2`) | Apache-2.0 | Apple Inc. and the SwiftASN1 project authors | https://github.com/apple/swift-asn1 |
| Swift Atomics | 1.3.1 (`0442cb5`) | Apache-2.0 WITH Swift-exception | Apple Inc. and the Swift project authors | https://github.com/apple/swift-atomics |
| Swift Collections | 1.7.8 (`c423e34`) | Apache-2.0 WITH Swift-exception | Apple Inc. and the Swift project authors | https://github.com/apple/swift-collections |
| SshConfig | 1.0.1 (`7974cd3`) | Apache-2.0 | Artem Labazin | https://github.com/xxlabaza/SshConfig |
| `mosh` binary target (`Packages/MoshCore`) | Release `v1.4.0+blink-18.4.5` | GPL-3.0 | See the Mosh project | https://github.com/blinksh/mosh-apple |
| `Protobuf_C_` binary target (vendored, `Packages/MoshCore/Protobuf_C_.xcframework`) | Release `v3.21.1` of the wrapper, iOS and macOS slices; Protocol Buffers 3.21.9 | BSD-3-Clause | Google Inc. | https://github.com/blinksh/protobuf-apple |

Swift Atomics and Swift Collections are used by SwiftNIO and, for Swift Atomics, by
swift-nio-ssh. SwiftASN1 is used by Swift Crypto's CryptoExtras. `Apache-2.0 WITH
Swift-exception` is the Apache License 2.0 with the Swift Runtime Library Exception, as
stated at the end of each of those licence files.

`Packages/SSHCore/Sources/CBcrypt` contains bcrypt and Blowfish code from OpenBSD, in
the form in which the Citadel project (https://github.com/orlandos-nl/Citadel)
distributes it. The OpenBSD files keep their own copyright, conditions and disclaimer
notices: Niels Provos (blf.c, blf.h and bcrypt.c) and
Ted Unangst (bcrypt.c and bcrypt-kdf.c). This
product includes software developed by Niels Provos.

bcrypt-kdf.c:

```text
Copyright (c) 2013 Ted Unangst <tedu@openbsd.org>

Permission to use, copy, modify, and distribute this software for any purpose
with or without fee is hereby granted, provided that the above copyright notice
and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH
REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND
FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT,
INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS
OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER
TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF
THIS SOFTWARE.
```

Citadel's parts of the whole folder:

```text
MIT License

Copyright (c) 2022 Orlandos

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## Modified SwiftTerm

`Packages/SwiftTerm` is a modified copy of SwiftTerm 1.20.0 (commit `5d14406`,
https://github.com/migueldeicaza/SwiftTerm). These files under `Sources/SwiftTerm`
differ from that release: `Buffer.swift`, `BufferLine.swift`, `EscapeSequenceParser.swift`,
`KittyGraphics.swift`, `SixelDcsHandler.swift`, `Terminal.swift`, `TerminalOptions.swift`,
`Apple/AppleTerminalView.swift`, `Apple/TerminalViewDelegate.swift`,
`Apple/Metal/CoreTextGlyphRasterizer.swift`, `Apple/Metal/GlyphAtlas.swift`,
`Apple/Metal/MetalBufferingMode.swift`, `Apple/Metal/MetalTerminalRenderer.swift`,
`Apple/Metal/Shaders.metal`, `Mac/MacLocalTerminalView.swift`, `Mac/MacTerminalView.swift`
and `iOS/iOSTerminalView.swift`. `Apple/SelectionHandleGeometry.swift` is new and was
written by Magrathean for Termex. The copy also contains the security fixes of SwiftTerm 1.21.0 for
GHSA-45h2-xwcc-qjvw, GHSA-5f3c-w4m7-9mfw, GHSA-ggcc-64xw-85x4 and GHSA-4fp8-c22g-v2h2, partly taken
over and partly in Termex's own form. The package manifest, the sample app and the README also
differ, and some upstream development tools are not included. Termex changes to the sources
are marked `// Termex patch:` where they are made (for example, `AppleTerminalView.swift` makes
`queuePendingDisplay` public and adds `noteUserInput(sent:)` so Termex's paste keeps SwiftTerm's
input side effects). `Packages/SwiftTerm/LICENSE` is the release's licence text.

## Material inside SwiftTerm

SwiftTerm carries two kinds of third-party material under licences other than its own.

- Unicode Character Database tables. `Sources/SwiftTerm/Apple/ArabicShapingData.swift`
  (from Unicode 17.0 ArabicShaping.txt and UnicodeData.txt),
  `Sources/SwiftTerm/Apple/BidiMirroringData.swift` (from Unicode 17.0 BidiMirroring.txt)
  and `Sources/SwiftTerm/UnicodeWidthData.swift` (generated from Unicode data files) are
  derived from the Unicode Character Database, https://www.unicode.org/Public/17.0.0/ucd/.
  The Unicode License v3 applies to that data; its text is reproduced below.
- libsixel. `Sources/SwiftTerm/SixelDcsHandler.swift` contains colour-conversion code that
  its comment describes as ported from libsixel, https://github.com/saitoha/libsixel.
  libsixel is licensed under the MIT License, Copyright (c) 2014-2016 Hayaki Saito. The
  libsixel revision it was ported from is not recorded and must be confirmed.

## Modified swift-nio-ssh

`Packages/swift-nio-ssh` is a modified copy of swift-nio-ssh 0.3.5 as published at
https://github.com/Joannis/swift-nio-ssh (tag `0.3.5`, commit
`791437a67f5394b13060314c778c0f63124803b1`). That repository is a fork of Apple's
https://github.com/apple/swift-nio-ssh. The base was established by comparing the
repository's first import of the package (commit 1ba4034) with every release tag of both
repositories; tag `0.3.5` of the fork is the closest match. `LICENSE.txt` is unchanged.
The fork's 0.3.5 release has no NOTICE file.

MAGRATHEAN UK LTD (Magrathean) changed the files listed below. Each carries a line
beginning "Modified by MAGRATHEAN UK LTD for Termex, 2026" directly after its licence
header, which says what changed. Compared with the base, these files differ:

- `Package.swift`
- `Sources/NIOSSH/ByteBuffer+SSH.swift`
- `Sources/NIOSSH/Child Channels/ChildChannelUserEvents.swift`
- `Sources/NIOSSH/Child Channels/SSHChannelMultiplexer.swift`
- `Sources/NIOSSH/Child Channels/SSHChannelType.swift`
- `Sources/NIOSSH/Child Channels/SSHChildChannel.swift`
- `Sources/NIOSSH/Connection State Machine/Operations/AcceptsKeyExchangeMessages.swift`
- `Sources/NIOSSH/Connection State Machine/Operations/AcceptsUserAuthMessages.swift`
- `Sources/NIOSSH/Connection State Machine/Operations/AcceptsVersionMessages.swift`
- `Sources/NIOSSH/Connection State Machine/Operations/SendsKeyExchangeMessages.swift`
- `Sources/NIOSSH/Connection State Machine/SSHConnectionStateMachine.swift`
- `Sources/NIOSSH/Connection State Machine/States/SentVersionState.swift`
- `Sources/NIOSSH/Constants.swift`
- `Sources/NIOSSH/Docs.docc/index.md` (notice in an HTML comment)
- `Sources/NIOSSH/Key Exchange/EllipticCurveKeyExchange.swift`
- `Sources/NIOSSH/Key Exchange/SSHKeyExchangeStateMachine.swift`
- `Sources/NIOSSH/Keys And Signatures/CustomKeys.swift`
- `Sources/NIOSSH/Keys And Signatures/NIOSSHCertifiedPublicKey.swift`
- `Sources/NIOSSH/Keys And Signatures/NIOSSHPrivateKey.swift`
- `Sources/NIOSSH/Keys And Signatures/NIOSSHPublicKey.swift`
- `Sources/NIOSSH/Keys And Signatures/NIOSSHSignature.swift`
- `Sources/NIOSSH/NIOSSHHandler.swift`
- `Sources/NIOSSH/Role.swift`
- `Sources/NIOSSH/SSHClientConfiguration.swift`
- `Sources/NIOSSH/SSHMessages.swift`
- `Sources/NIOSSH/SSHPacketParser.swift`
- `Sources/NIOSSH/SSHPacketSerializer.swift`
- `Sources/NIOSSH/SSHServerConfiguration.swift`
- `Sources/NIOSSH/User Authentication/ClientUserAuthenticationDelegate.swift`
- `Sources/NIOSSH/User Authentication/UserAuthenticationMethod.swift`
- `Sources/NIOSSH/User Authentication/UserAuthenticationStateMachine.swift`

`Sources/NIOSSH/NIOSSHError.swift` and `Sources/NIOSSHServer/main.swift` differ as well, but do
not carry that line yet.

Four files are new:

- `Sources/NIOSSH/_NIOSSHSendableMetatype.swift` is copied unchanged from
  apple/swift-nio-ssh 0.12.0 and later; its notice line records that.
- `Sources/NIOSSH/TransportProtection/AESCTR.swift` was written by Magrathean for Termex
  and says so in its header.
- `Sources/NIOSSH/Key Exchange/HybridKeyExchange.swift` and
  `Sources/NIOSSH/User Authentication/ClientUserAuthenticationOffers.swift` were written by
  Magrathean for Termex.

Some test files under `Tests/NIOSSHTests` are changed as well, and most of them carry the
same line.

## Resolved but not shipped

The Package.resolved files also pin these packages. None is linked into the app.

| Component | Version | Licence (SPDX) | Why it does not ship |
| --- | --- | --- | --- |
| swift-argument-parser | 1.8.2 | Apache-2.0 WITH Swift-exception | Used only by SwiftTerm's `termcast` command-line tool, which the app does not link |
| Swift System | 1.9.1 (1.8.1 in the SwiftTerm package) | Apache-2.0 WITH Swift-exception | Not used by the SwiftNIO, Swift Crypto or swift-nio-ssh products the app links; also a package-benchmark dependency |
| swift-docc-plugin | 1.5.0 | Apache-2.0 WITH Swift-exception | Documentation build plugin |
| swift-docc-symbolkit | 1.0.0 | Apache-2.0 WITH Swift-exception | Dependency of swift-docc-plugin |
| package-benchmark | 1.36.2 | Apache-2.0 | Used only by SwiftTerm's benchmark target |
| hdrhistogram-swift | 0.2.0 | Apache-2.0 | package-benchmark dependency |
| malloc-interposer | 1.4.0 | Apache-2.0 | package-benchmark dependency; it has its own NOTICE file |
| swift-numerics | 1.1.1 | Apache-2.0 WITH Swift-exception | hdrhistogram-swift dependency |
| TextTable | 0.0.2 | MIT (Copyright (c) 2016 Cristian Filipov) | package-benchmark dependency |

The package-benchmark group appears only in `Packages/SwiftTerm/Package.resolved` and the
SwiftTerm sample project's Package.resolved. SwiftTerm's manifest adds it only for the
`SwiftTermBenchmarks` target, and the app's own Package.resolved does not include it. The
SwiftTerm sample project under `Packages/SwiftTerm/TerminalApp` also pins Swift Crypto 4.5.2
and apple/swift-nio-ssh 0.15.0; that sample is not part of Termex.

## MoshCore binary targets

`Packages/MoshCore/Package.swift` declares two binary targets, with no licence or notice text
bundled in this checkout. `mosh` is fetched from a GitHub release URL and `Protobuf_C_` is kept
in this repository:

| Target | Source | Release | Recorded licence |
| --- | --- | --- | --- |
| `mosh` | https://github.com/blinksh/mosh-apple | `v1.4.0+blink-18.4.5` | GPL-3.0 |
| `Protobuf_C_` | https://github.com/blinksh/protobuf-apple | `v3.21.1`, iOS and macOS slices | BSD-3-Clause |

The `Protobuf_C_` licence was established from its source. The blinksh/protobuf-apple
repository at tag `v3.21.1` builds the framework from the CocoaPods pod `Protobuf-C++`,
version constraint `~> 3.21`, which is Google's Protocol Buffers C++ runtime. That pod
declares the BSD-3-Clause licence, and the Protocol Buffers licence reads "Copyright 2008
Google Inc. All rights reserved." The wrapper repository has no licence file. The headers
inside the framework define `GOOGLE_PROTOBUF_VERSION 3021009`, so the binary is Protocol
Buffers 3.21.9.

Since 23 December 2026 the framework is kept at `Packages/MoshCore/Protobuf_C_.xcframework`. It
holds the iOS device, iOS simulator and macOS slices of the upstream archive
`Protobuf_C_-static.xcframework.zip` (SHA-256 `a74e2389...377a`), without the debug symbols and
without two dangling symlinks in the macOS slice (`PrivateHeaders` and
`Versions/A/Headers/Headers`), which Xcode 27.3 refuses to extract. `Info.plist` lists only these
slices. The other 404 regular files are byte-identical to upstream.

This is a factual record of what the manifest declares and what the owner has confirmed
for `mosh`; it does not draw a conclusion about Termex's distribution obligations under
these licences. That review is separate, owner-led work.

## Upstream NOTICE files

The Apache-2.0 components below ship a NOTICE file. Each is reproduced verbatim from the
resolved release. swift-nio-ssh, Swift Atomics, Swift Collections, SshConfig and BoringSSL
have no NOTICE file at the resolved revision.

### SwiftNIO 2.106.1 — NOTICE.txt

```text

                            The SwiftNIO Project
                            ====================

Please visit the SwiftNIO web site for more information:

  * https://github.com/apple/swift-nio

Copyright 2017, 2018 The SwiftNIO Project

The SwiftNIO Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

Also, please refer to each LICENSE.<component>.txt file, which is located in
the 'license' directory of the distribution file, for the license terms of the
components that this product depends on.

-------------------------------------------------------------------------------

This product is heavily influenced by Netty.

  * LICENSE (Apache License 2.0):
    * https://github.com/netty/netty/blob/4.1/LICENSE.txt
  * HOMEPAGE:
    * https://netty.io

---

This product contains NodeJS's llhttp.

  * LICENSE (MIT):
    * https://github.com/nodejs/llhttp/blob/1e1c5b43326494e97cf8244ff57475eb72a1b62c/LICENSE-MIT
  * HOMEPAGE:
    * https://github.com/nodejs/llhttp

---

This product contains "cpp_magic.h" from Thomas Nixon & Jonathan Heathcote's uSHET

  * LICENSE (MIT):
    * https://github.com/18sg/uSHET/blob/c09e0acafd86720efe42dc15c63e0cc228244c32/lib/cpp_magic.h
  * HOMEPAGE:
    * https://github.com/18sg/uSHET

---

This product contains "sha1.c" and "sha1.h" from FreeBSD (Copyright (C) 1995, 1996, 1997, and 1998 WIDE Project)

  * LICENSE (BSD-3):
    * https://opensource.org/licenses/BSD-3-Clause
  * HOMEPAGE:
    * https://github.com/freebsd/freebsd-src

---

This product contains a derivation of Fabian Fett's 'Base64.swift'.

  * LICENSE (Apache License 2.0):
    * https://github.com/swift-extras/swift-extras-base64/blob/b8af49699d59ad065b801715a5009619100245ca/LICENSE
  * HOMEPAGE:
    * https://github.com/fabianfett/swift-base64-kit

---

This product contains a derivation of "XCTest+AsyncAwait.swift" & "StructuredConcurrencyHelpers" from AsyncHTTPClient.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/swift-server/async-http-client

---

This product contains a derivation of "_TinyArray.swift" from SwiftCertificates.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-certificates

---

This product contains a derivation of the mocking infrastructure from Swift System.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-system

---

This product contains a derivation of "TokenBucket.swift" from Swift Package Manager.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/swiftlang/swift-package-manager
```

### Swift Crypto 5.4.0 — NOTICE.txt

```text
                            The SwiftCrypto Project
                            =======================

Please visit the SwiftCrypto web site for more information:

  * https://github.com/apple/swift-crypto

Copyright 2019 The SwiftCrypto Project

The SwiftCrypto Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

Also, please refer to each LICENSE.<component>.txt file, which is located in
the 'license' directory of the distribution file, for the license terms of the
components that this product depends on.

-------------------------------------------------------------------------------

This product contains test vectors from Google's wycheproof project.

  * LICENSE (Apache License 2.0):
    * https://github.com/C2SP/wycheproof/blob/31387e2cd596587c859c611027b6a44d2e2b65ff/LICENSE
  * HOMEPAGE:
    * https://github.com/google/wycheproof

---

This product contains a derivation of various files from SwiftNIO.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-nio
```

### SwiftASN1 1.8.1 — NOTICE.txt

```text

                            The SwiftASN1 Project
                            =====================

Please visit the SwiftASN1 web site for more information:

  * https://github.com/apple/swift-asn1

Copyright 2022 The SwiftASN1 Project

The SwiftASN1 Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

Also, please refer to each LICENSE.txt file, which is located in
the 'license' directory of the distribution file, for the license terms of the
components that this product depends on.

---

This product contains derivations of various scripts from SwiftNIO.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-nio
    
---

This product contains derivations of various scripts from Swift OpenAPI Generator.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-openapi-generator
```

## Unicode License v3

This text applies to the Unicode Character Database tables in SwiftTerm listed above. It
is reproduced from https://www.unicode.org/license.txt.

```text
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```

## Distribution check

Before a distribution, capture the resolved revisions, retain the licence and notice
material required by each component, and check the final artefact. The licence texts for
SwiftTerm and swift-nio-ssh are in this repository; the other components' licence texts
are in their own repositories at the versions above and must travel with any distribution
where their licences require it.
