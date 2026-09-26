# Licence and third-party notices

## Termex

The root [`LICENSE`](./LICENSE) is the controlling licence for Termex source.
It identifies the software as proprietary and preserves the rights granted by
third-party component licences. This notice is an inventory only. It does not
change the root licence or grant a licence to Termex.

Copyright © 2026 Magrathean UK Ltd. All rights reserved.

## In-tree third-party components

| Component | Licence | Licence text |
| --- | --- | --- |
| SwiftTerm (Miguel de Icaza / xterm.js lineage) | MIT | [`Packages/SwiftTerm/LICENSE`](./Packages/SwiftTerm/LICENSE) |
| swift-nio-ssh (Apple) | Apache-2.0 | [`Packages/swift-nio-ssh/LICENSE.txt`](./Packages/swift-nio-ssh/LICENSE.txt) |

`Packages/SSHCore/Sources/CBcrypt` also includes source-file copyright and
redistribution notices. Preserve those notices with that source.

> `SwiftTerm` carries a multi-origin MIT licence covering Miguel de Icaza, the xterm.js
> authors, SourceLair, and Christopher Jeffrey. The full copyright chain is in
> [`Packages/SwiftTerm/LICENSE`](./Packages/SwiftTerm/LICENSE).

## Declared dependencies

The following classifications preserve the existing Termex third-party notice.
The Swift package manifests and lockfiles identify the package revisions, but
they are not a substitute for the applicable licence and notice texts.

| Component | Existing notice classification | Manifest location |
| --- | --- | --- |
| swift-nio | Apache-2.0 | `Packages/SSHCore/Package.swift`, `Packages/AgentKit/Package.swift` |
| swift-crypto | Apache-2.0 | `Packages/SSHCore/Package.swift`, `Packages/AgentKit/Package.swift` |
| swift-atomics | Apache-2.0 | `Packages/swift-nio-ssh/Package.swift` |
| swift-docc-plugin | Apache-2.0 | `Packages/swift-nio-ssh/Package.swift`, `Packages/SwiftTerm/Package.swift` |
| swift-argument-parser | Apache-2.0 | `Packages/SwiftTerm/Package.swift` |
| package-benchmark | Apache-2.0 | `Packages/SwiftTerm/Package.swift` |
| SshConfig | Apache-2.0 | `Packages/ConfigKit/Package.swift` |

Current lockfiles also resolve `swift-asn1`, `swift-collections`,
`swift-system`, and `swift-docc-symbolkit`. Their licence texts and notice
requirements are not present in this checkout and must be collected from the
exact resolved releases before distribution.

`Packages/MoshCore/Package.swift` also declares binary targets from the
`blinksh/mosh-apple` and `blinksh/protobuf-apple` release URLs. This checkout
does not contain their licence or notice texts. Do not infer their terms from
the target names.

## Distribution check

Before a distribution, capture the resolved revisions, retain the licence and
notice material required by each component, and check the final artefact. The
in-tree SwiftTerm and swift-nio-ssh texts must travel with any distribution
where their licences require it. The existing notice summarizes the usual
redistribution requirements as retaining the MIT copyright and licence text,
and retaining the Apache-2.0 licence text plus any applicable NOTICE text. See
[licensing guidance](./docs/licensing.md) for the release review boundary and
[trademark statements](./TRADEMARKS.md) for the existing project statements.
