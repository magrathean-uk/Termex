# Third-party notices

The required attribution for third-party material Termex ships is in
[NOTICE](../../NOTICE). This page adds the fuller dependency inventory and the release
review boundary from [licensing guidance](licensing.md).

## In-tree components

| Component | Licence | Licence text |
| --- | --- | --- |
| SwiftTerm (Miguel de Icaza / xterm.js lineage) | MIT | `Packages/SwiftTerm/LICENSE` |
| swift-nio-ssh (Apple) | Apache-2.0 | `Packages/swift-nio-ssh/LICENSE.txt` |

`Packages/SSHCore/Sources/CBcrypt` also includes source-file copyright and redistribution
notices; preserve those notices with that source.

## Declared package dependencies

| Component | Existing notice classification | Manifest location |
| --- | --- | --- |
| swift-nio | Apache-2.0 | `Packages/SSHCore/Package.swift`, `Packages/AgentKit/Package.swift` |
| swift-crypto | Apache-2.0 | `Packages/SSHCore/Package.swift`, `Packages/AgentKit/Package.swift` |
| swift-atomics | Apache-2.0 | `Packages/swift-nio-ssh/Package.swift` |
| swift-docc-plugin | Apache-2.0 | `Packages/swift-nio-ssh/Package.swift`, `Packages/SwiftTerm/Package.swift` |
| swift-argument-parser | Apache-2.0 | `Packages/SwiftTerm/Package.swift` |
| package-benchmark | Apache-2.0 | `Packages/SwiftTerm/Package.swift` |
| SshConfig | Apache-2.0 | `Packages/ConfigKit/Package.swift` |

Current lockfiles also resolve `swift-asn1`, `swift-collections`, `swift-system` and
`swift-docc-symbolkit`. Their licence texts and notice requirements are not present in this
checkout and must be collected from the exact resolved releases before distribution.

## MoshCore binary targets

`Packages/MoshCore/Package.swift` declares two binary targets fetched from GitHub release
URLs, with no licence or notice text bundled in this checkout:

| Target | Source | Release | Recorded licence |
| --- | --- | --- | --- |
| `mosh` | https://github.com/blinksh/mosh-apple | `v1.4.0+blink-18.4.5` | GPL-3.0 |
| `Protobuf_C_` | https://github.com/blinksh/protobuf-apple | `v3.21.1` | Not yet confirmed in this checkout |

This is a factual record of what the manifest declares and what the owner has confirmed
for `mosh`; it does not draw a conclusion about Termex's distribution obligations under
these licences. That review is separate, owner-led work.

## Distribution check

Before a distribution, capture the resolved revisions, retain the licence and notice
material required by each component, and check the final artefact. The in-tree SwiftTerm
and swift-nio-ssh texts must travel with any distribution where their licences require it.
