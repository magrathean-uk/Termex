# License — Termex

## This Project

Termex is **proprietary software** owned by Magrathean UK Ltd.

> See [`LICENSE`](./LICENSE) for the full proprietary licence text.
> Copyright © 2026 Magrathean UK Ltd. All rights reserved.

This file (`LICENSE.md`) is the **third-party notice and component inventory** for Termex. It does not grant any licence to the Termex source itself; the Termex source is governed exclusively by [`LICENSE`](./LICENSE).

---

## Third-Party Dependencies

Termex is a Swift SSH terminal application. It vendored copies of `swift-nio-ssh`
(Apache-2.0) and `SwiftTerm` (MIT) under `Packages/`, and pulls several Apple
open-source packages via SPM.

### Apple SPM packages

Declared in `Packages/SSHCore/Package.swift` and `Packages/AgentKit/Package.swift`:

| Package | License | Declared in |
|---------|---------|-------------|
| `swift-nio` (apple) | Apache-2.0 | `Packages/SSHCore/Package.swift`, `Packages/AgentKit/Package.swift` |
| `swift-crypto` (apple) | Apache-2.0 | `Packages/SSHCore/Package.swift`, `Packages/AgentKit/Package.swift` |

Declared in `Packages/swift-nio-ssh/Package.swift` (SPDX: Apache-2.0):

| Package | License | Declared in |
|---------|---------|-------------|
| `swift-atomics` (apple) | Apache-2.0 | `Packages/swift-nio-ssh/Package.swift` |
| `swift-docc-plugin` (apple) | Apache-2.0 | `Packages/swift-nio-ssh/Package.swift` |

Declared in `Packages/SwiftTerm/Package.swift`:

| Package | License | Declared in |
|---------|---------|-------------|
| `swift-argument-parser` (apple) | Apache-2.0 | `Packages/SwiftTerm/Package.swift` |
| `swift-docc-plugin` (apple) | Apache-2.0 | `Packages/SwiftTerm/Package.swift` |
| `package-benchmark` (ordo-one) | Apache-2.0 | `Packages/SwiftTerm/Package.swift` |

Declared in `Packages/ConfigKit/Package.swift`:

| Package | License | Declared in |
|---------|---------|-------------|
| `SshConfig` (xxlabaza) | Apache-2.0 | `Packages/ConfigKit/Package.swift` |

### Vendored packages (source included in this repo)

| Package | License | Location |
|---------|---------|----------|
| `SwiftTerm` (Miguel de Icaza / xterm.js lineage) | **MIT** | `Packages/SwiftTerm/LICENSE` |
| `swift-nio-ssh` (Apple) | Apache-2.0 | `Packages/swift-nio-ssh/LICENSE.txt` (SPDX: Apache-2.0) |

> `SwiftTerm` carries a multi-origin MIT licence covering Miguel de Icaza, the xterm.js
> authors, SourceLair, and Christopher Jeffrey. The full copyright chain is in
> `Packages/SwiftTerm/LICENSE`.

---

## License Obligations Summary

| License | Action required on redistribution |
|---------|-----------------------------------|
| MIT | Retain copyright notice and licence text (see `Packages/SwiftTerm/LICENSE`) |
| Apache-2.0 | Retain NOTICE file (if any) and licence text |
