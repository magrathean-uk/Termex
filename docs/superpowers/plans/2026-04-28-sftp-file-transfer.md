# SFTP File Transfer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add native SFTP-based upload/download to Termex, terminal-first (`+`/`↓` buttons), per-server persistent transfers with SHA-256 verification, no resume, with OSC 7 cwd tracking and an opt-in shell-integration installer — all on the existing `swift-nio-ssh` dependency, no new SSH library.

**Architecture:** SFTP v3 wire protocol implemented from scratch inside `Packages/SSHCore/Sources/SSHCore/SFTP/` over a NIOSSH session subsystem channel that rides the existing authenticated connection. App-layer transfer policy (overwrite, integrity verification via server-side `sha256sum`, persistence, liveness guards) lives in `Termex/Core/Transfer/SFTP/`. Presentation lives in `Termex/Features/Transfers/`. OSC 7 parsing is added to TerminalKit; the parsed cwd is exposed as a published property and consumed by the upload picker.

**Tech Stack:** Swift 6 concurrency (`actor`), `swift-nio`, `swift-nio-ssh`, `swift-crypto` (SHA-256), SwiftUI, SwiftData (transfer persistence), `XCTest`. Live testing against four QEMU VMs at `127.0.0.1:42231-42234`.

**Spec:** `docs/superpowers/specs/2026-04-28-sftp-file-transfer-design.md`

---

## Phase 0: Live VM test fixture

Before writing any feature code, get a reusable test helper for the QEMU VMs in place. Every later phase reads from this.

### Task 0.1: VM probe helper for tests

**Files:**
- Create: `Packages/SSHCore/Tests/SSHCoreTests/Support/TermexTestVMs.swift`

- [ ] **Step 1: Create the helper file**

```swift
import Foundation
import XCTest

/// Coordinates of the four Termex test VMs. See ~/Desktop/termex-login-artifacts/vm-info/README.txt.
enum TermexTestVM: String, CaseIterable {
    case debian, fedora, alma, opensuse

    var port: Int {
        switch self {
        case .debian: return 42231
        case .fedora: return 42232
        case .alma:   return 42233
        case .opensuse: return 42234
        }
    }

    var hostname: String { "127.0.0.1" }

    /// Username/password fixture for the always-present `user1` account.
    var passwordCredentials: (user: String, password: String) { ("user1", "user1") }
}

enum TermexTestVMs {
    /// Skip the test if the VM's SSH port is not reachable within `timeout` seconds.
    static func requireReachable(_ vm: TermexTestVM, timeout: TimeInterval = 1.0) throws {
        guard isReachable(vm, timeout: timeout) else {
            throw XCTSkip("VM \(vm.rawValue) not reachable on \(vm.hostname):\(vm.port). " +
                          "Boot the QEMU fixtures or run only when explicitly required.")
        }
    }

    /// Returns true if a TCP connect to the VM succeeds within `timeout`.
    static func isReachable(_ vm: TermexTestVM, timeout: TimeInterval) -> Bool {
        let host = CFHostCreateWithName(nil, vm.hostname as CFString).takeRetainedValue()
        guard CFHostStartInfoResolution(host, .addresses, nil) else { return false }
        // Best-effort TCP probe.
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(vm.port).bigEndian
        addr.sin_addr.s_addr = inet_addr(vm.hostname)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}
```

- [ ] **Step 2: Smoke-test the helper**

Add a test in `Packages/SSHCore/Tests/SSHCoreTests/Support/TermexTestVMsTests.swift`:

```swift
import XCTest
@testable import SSHCore

final class TermexTestVMsTests: XCTestCase {
    func testProbeDoesNotCrashWhenVMsAbsent() {
        // Just ensure the function runs without throwing for an obviously-down port.
        _ = TermexTestVMs.isReachable(.debian, timeout: 0.05)
    }
}
```

- [ ] **Step 3: Run the test**

Run: `swift test --package-path Packages/SSHCore --filter TermexTestVMsTests`
Expected: PASS

- [ ] **Step 4: Commit**

```bash
git add Packages/SSHCore/Tests/SSHCoreTests/Support/
git commit -m "test: VM probe helper for SFTP integration tests"
```

---

## Phase 1: OSC 7 in TerminalKit

Goal: parse OSC 7 escape sequences in inbound terminal bytes; expose `remoteCWD` as observable state; do not break the existing terminal pipeline.

### Task 1.1: OSC 7 parser (pure function, no dependencies)

**Files:**
- Create: `Packages/TerminalKit/Sources/TerminalKit/OSC7Parser.swift`
- Test: `Packages/TerminalKit/Tests/TerminalKitTests/OSC7ParserTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import TerminalKit

final class OSC7ParserTests: XCTestCase {
    func testExtractsBELTerminatedPath() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://host/usr/local/bin\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/usr/local/bin")
    }

    func testExtractsSTTerminatedPath() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://host/var/log\u{1B}\\".utf8))
        XCTAssertEqual(parser.latestCWD, "/var/log")
    }

    func testHandlesPercentEncoding() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file:///home/me/My%20Docs%20%23/build\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/home/me/My Docs #/build")
    }

    func testIgnoresOtherOSC() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]0;Window Title\u{07}".utf8))
        XCTAssertNil(parser.latestCWD)
    }

    func testHandlesSplitAcrossChunks() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://host/etc".utf8))
        XCTAssertNil(parser.latestCWD)
        parser.feed(Data("\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/etc")
    }

    func testIgnoresMalformedSchemes() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;ssh://host/whatever\u{07}".utf8))
        XCTAssertNil(parser.latestCWD)
    }

    func testRecoversAfterBogusInput() {
        var parser = OSC7Parser()
        parser.feed(Data([0x1B, 0x5D, 0x37, 0x3B, 0xFF, 0x07])) // bad utf8 inside payload
        // No crash, no path; next valid sequence still parses.
        XCTAssertNil(parser.latestCWD)
        parser.feed(Data("\u{1B}]7;file://h/tmp\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/tmp")
    }

    func testEmptyPath() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://h\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "")
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --package-path Packages/TerminalKit --filter OSC7ParserTests`
Expected: FAIL — `OSC7Parser` does not exist.

- [ ] **Step 3: Implement the parser**

```swift
import Foundation

/// Streams bytes from a terminal and extracts the most recent OSC 7 cwd payload.
///
/// OSC 7 format: `ESC ] 7 ; file://<host>/<percent-encoded-path> ST`
/// where `ST` is either `BEL` (0x07) or `ESC \` (0x1B 0x5C).
public struct OSC7Parser {
    public private(set) var latestCWD: String?

    private enum State {
        case scanning             // looking for ESC
        case sawESC               // got ESC, expect ']'
        case inOSC(buffer: [UInt8]) // collecting payload until terminator
        case inOSCSawESC(buffer: [UInt8]) // got ESC inside OSC, expect '\\' to terminate
    }

    private var state: State = .scanning

    public init() {}

    public mutating func feed(_ bytes: Data) {
        for byte in bytes {
            consume(byte)
        }
    }

    private mutating func consume(_ byte: UInt8) {
        switch state {
        case .scanning:
            if byte == 0x1B { state = .sawESC }
        case .sawESC:
            if byte == 0x5D { state = .inOSC(buffer: []) }     // ']'
            else if byte == 0x1B { state = .sawESC }            // stay
            else { state = .scanning }
        case .inOSC(var buffer):
            if byte == 0x07 {                                    // BEL
                finishOSC(buffer: buffer)
                state = .scanning
            } else if byte == 0x1B {
                state = .inOSCSawESC(buffer: buffer)
            } else {
                buffer.append(byte)
                if buffer.count > 4096 {
                    state = .scanning  // safety: drop runaway OSC
                } else {
                    state = .inOSC(buffer: buffer)
                }
            }
        case .inOSCSawESC(let buffer):
            if byte == 0x5C {                                    // '\\' → ST
                finishOSC(buffer: buffer)
                state = .scanning
            } else {
                state = .scanning
            }
        }
    }

    private mutating func finishOSC(buffer: [UInt8]) {
        // Expect leading "7;file://"
        let prefix: [UInt8] = [0x37, 0x3B] // "7;"
        guard buffer.count > prefix.count, Array(buffer.prefix(prefix.count)) == prefix else { return }
        let payload = Array(buffer.dropFirst(prefix.count))
        guard let urlString = String(bytes: payload, encoding: .utf8),
              urlString.hasPrefix("file://") else { return }
        // Strip "file://", then strip the host (everything up to the next '/').
        var rest = String(urlString.dropFirst("file://".count))
        if let slash = rest.firstIndex(of: "/") {
            rest = String(rest[slash...])
        } else {
            rest = ""
        }
        latestCWD = rest.removingPercentEncoding ?? rest
    }
}
```

- [ ] **Step 4: Run tests until green**

Run: `swift test --package-path Packages/TerminalKit --filter OSC7ParserTests`
Expected: PASS (all 8).

- [ ] **Step 5: Commit**

```bash
git add Packages/TerminalKit/Sources/TerminalKit/OSC7Parser.swift Packages/TerminalKit/Tests/TerminalKitTests/OSC7ParserTests.swift
git commit -m "feat(terminal): parse OSC 7 cwd updates"
```

### Task 1.2: Expose `remoteCWD` on `TerminalController`

**Files:**
- Modify: `Packages/TerminalKit/Sources/TerminalKit/TerminalView.swift` (add a published property + a feed-bytes hook on `TerminalController`)

- [ ] **Step 1: Read the current `TerminalController` declaration**

Open `Packages/TerminalKit/Sources/TerminalKit/TerminalView.swift`. Locate the `@Observable public final class TerminalController` and the spot where bytes are pushed into the underlying SwiftTerm view (search for `feed`, `send`, or the place output chunks are forwarded).

- [ ] **Step 2: Add the property and the parser as private state**

In `TerminalController`, add:

```swift
/// Most recent cwd reported by the remote shell via OSC 7. `nil` until a sequence is observed.
public private(set) var remoteCWD: String?

private var osc7Parser = OSC7Parser()
```

- [ ] **Step 3: Add a public method that feeds bytes through the parser before the emulator**

```swift
/// Feed inbound terminal bytes. Updates `remoteCWD` if an OSC 7 sequence is present, then
/// forwards bytes unchanged to the underlying terminal emulator.
public func ingest(_ bytes: Data) {
    osc7Parser.feed(bytes)
    if let cwd = osc7Parser.latestCWD, cwd != remoteCWD {
        remoteCWD = cwd
    }
    forwardToEmulator(bytes)  // existing call site, renamed if necessary
}
```

If the existing class already has a `feed` or `write` method, make `ingest` a thin wrapper that calls the parser and then delegates to the existing method instead of renaming. Do not break existing callers.

- [ ] **Step 4: Test the integration with a stub**

Add to `Packages/TerminalKit/Tests/TerminalKitTests/TerminalControllerOSC7Tests.swift`:

```swift
import XCTest
@testable import TerminalKit

@MainActor
final class TerminalControllerOSC7Tests: XCTestCase {
    func testIngestUpdatesRemoteCWD() {
        let controller = TerminalController()
        XCTAssertNil(controller.remoteCWD)
        controller.ingest(Data("\u{1B}]7;file://h/etc/nginx\u{07}".utf8))
        XCTAssertEqual(controller.remoteCWD, "/etc/nginx")
    }

    func testIngestPassesByteThroughEmulator() {
        // Sanity: feeding plain text doesn't crash and doesn't set a cwd.
        let controller = TerminalController()
        controller.ingest(Data("hello\n".utf8))
        XCTAssertNil(controller.remoteCWD)
    }
}
```

- [ ] **Step 5: Run, verify, fix any constructor differences**

Run: `swift test --package-path Packages/TerminalKit --filter TerminalControllerOSC7Tests`
If `TerminalController()` has required parameters, look at how existing tests construct it and match. The functional point is: ingestion updates `remoteCWD`.
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add Packages/TerminalKit/Sources/TerminalKit/TerminalView.swift Packages/TerminalKit/Tests/TerminalKitTests/TerminalControllerOSC7Tests.swift
git commit -m "feat(terminal): expose remoteCWD via OSC 7 parser"
```

### Task 1.3: Wire `TerminalSessionViewModel` to use `ingest`

**Files:**
- Modify: `Termex/Features/Terminal/TerminalSessionViewModel.swift` (find every place that pushes SSH bytes into the controller; route through `ingest`)

- [ ] **Step 1: Find current call sites**

Run:
```bash
grep -nE "\.feed\(|\.write\(|controller\." Termex/Features/Terminal/TerminalSessionViewModel.swift | head -20
```

Identify the call(s) that forward `session.output` chunks to the controller.

- [ ] **Step 2: Replace those calls with `ingest`**

Each call that currently passes raw inbound bytes from the SSH session output to the terminal emulator becomes `controller.ingest(chunk)` (or `await MainActor.run { controller.ingest(chunk) }` if needed for actor isolation).

Do **not** add any transfer logic in this file. The only change is byte routing through the parser.

- [ ] **Step 3: Manual smoke test**

Build and run the macOS target. SSH into one of the test VMs (`termex-debian-user1`, port 42231, password `user1`). At the prompt, paste:

```bash
printf '\e]7;file://%s%s\a' "$HOSTNAME" "$PWD"; echo done
```

Add a temporary `print("remoteCWD = \(controller.remoteCWD ?? "nil")")` somewhere observable (or set a breakpoint). Confirm the cwd value updates. Remove the temporary print.

- [ ] **Step 4: Commit**

```bash
git add Termex/Features/Terminal/TerminalSessionViewModel.swift
git commit -m "feat(terminal): route SSH output through OSC 7 parser"
```

---

## Phase 2: Shell-integration installer (OSC 7)

Goal: a settings/onboarding pane that offers to append a per-shell snippet to a remote rc file, idempotently. Reusable patterns from the existing tmux-integration UX.

### Task 2.1: Snippet definitions and idempotent installer logic

**Files:**
- Create: `Packages/TerminalKit/Sources/TerminalKit/ShellIntegrationSnippet.swift`
- Test: `Packages/TerminalKit/Tests/TerminalKitTests/ShellIntegrationSnippetTests.swift`

- [ ] **Step 1: Write tests**

```swift
import XCTest
@testable import TerminalKit

final class ShellIntegrationSnippetTests: XCTestCase {
    func testZshSnippetContainsMarker() {
        XCTAssertTrue(ShellIntegrationSnippet.zsh.contains("# termex-osc7-v1"))
        XCTAssertTrue(ShellIntegrationSnippet.zsh.contains("precmd"))
    }

    func testBashSnippetContainsMarker() {
        XCTAssertTrue(ShellIntegrationSnippet.bash.contains("# termex-osc7-v1"))
        XCTAssertTrue(ShellIntegrationSnippet.bash.contains("PROMPT_COMMAND"))
    }

    func testFishSnippetContainsMarker() {
        XCTAssertTrue(ShellIntegrationSnippet.fish.contains("# termex-osc7-v1"))
        XCTAssertTrue(ShellIntegrationSnippet.fish.contains("fish_prompt"))
    }

    func testSnippetForShellName() {
        XCTAssertEqual(ShellIntegrationSnippet.snippet(forShellName: "/usr/bin/zsh"), ShellIntegrationSnippet.zsh)
        XCTAssertEqual(ShellIntegrationSnippet.snippet(forShellName: "/bin/bash"), ShellIntegrationSnippet.bash)
        XCTAssertEqual(ShellIntegrationSnippet.snippet(forShellName: "/usr/local/bin/fish"), ShellIntegrationSnippet.fish)
        XCTAssertNil(ShellIntegrationSnippet.snippet(forShellName: "/bin/csh"))
    }

    func testRCPathForShell() {
        XCTAssertEqual(ShellIntegrationSnippet.defaultRCPath(forShellName: "/usr/bin/zsh"), "~/.zshrc")
        XCTAssertEqual(ShellIntegrationSnippet.defaultRCPath(forShellName: "/bin/bash"), "~/.bashrc")
        XCTAssertEqual(ShellIntegrationSnippet.defaultRCPath(forShellName: "/usr/bin/fish"), "~/.config/fish/config.fish")
    }
}
```

- [ ] **Step 2: Run tests, expect failures**

Run: `swift test --package-path Packages/TerminalKit --filter ShellIntegrationSnippetTests`
Expected: FAIL — type does not exist.

- [ ] **Step 3: Implement**

```swift
import Foundation

/// Canonical snippets and rc-path mapping for the per-shell OSC 7 integration.
public enum ShellIntegrationSnippet {
    public static let marker = "# termex-osc7-v1"

    public static let zsh = """
    \(marker)
    precmd() { printf '\\e]7;file://%s%s\\a' "$HOST" "$PWD" }
    """

    public static let bash = """
    \(marker)
    PROMPT_COMMAND='printf "\\e]7;file://%s%s\\a" "$HOSTNAME" "$PWD"'"${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
    """

    public static let fish = """
    \(marker)
    function __termex_osc7 --on-event fish_prompt
        printf '\\e]7;file://%s%s\\a' (hostname) "$PWD"
    end
    """

    public static func snippet(forShellName shell: String) -> String? {
        let basename = (shell as NSString).lastPathComponent
        switch basename {
        case "zsh":  return zsh
        case "bash": return bash
        case "fish": return fish
        default:     return nil
        }
    }

    public static func defaultRCPath(forShellName shell: String) -> String? {
        let basename = (shell as NSString).lastPathComponent
        switch basename {
        case "zsh":  return "~/.zshrc"
        case "bash": return "~/.bashrc"
        case "fish": return "~/.config/fish/config.fish"
        default:     return nil
        }
    }
}
```

- [ ] **Step 4: Run tests until green**

Run: `swift test --package-path Packages/TerminalKit --filter ShellIntegrationSnippetTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/TerminalKit/Sources/TerminalKit/ShellIntegrationSnippet.swift Packages/TerminalKit/Tests/TerminalKitTests/ShellIntegrationSnippetTests.swift
git commit -m "feat(terminal): OSC 7 shell-integration snippets"
```

### Task 2.2: Per-server "offer once" persistence

**Files:**
- Create: `Termex/Features/Terminal/ShellIntegrationOfferState.swift`
- Test: `TermexTests/ShellIntegrationOfferStateTests.swift`

- [ ] **Step 1: Write tests**

```swift
import XCTest
@testable import Termex

final class ShellIntegrationOfferStateTests: XCTestCase {
    override func setUp() {
        super.setUp()
        UserDefaults.standard.removePersistentDomain(forName: "test.shell-integration")
    }

    func testInitiallyNotDismissed() {
        let s = ShellIntegrationOfferState(suiteName: "test.shell-integration")
        XCTAssertFalse(s.isDismissed(forServerID: "server-A"))
    }

    func testDismissPersists() {
        let s = ShellIntegrationOfferState(suiteName: "test.shell-integration")
        s.dismiss(forServerID: "server-A")
        XCTAssertTrue(s.isDismissed(forServerID: "server-A"))
        XCTAssertFalse(s.isDismissed(forServerID: "server-B"))

        // New instance reads the same store.
        let s2 = ShellIntegrationOfferState(suiteName: "test.shell-integration")
        XCTAssertTrue(s2.isDismissed(forServerID: "server-A"))
    }
}
```

- [ ] **Step 2: Implement**

```swift
import Foundation

/// Tracks per-server "don't offer the OSC 7 installer again" state.
public final class ShellIntegrationOfferState {
    private let defaults: UserDefaults
    private let key = "TermexShellIntegrationDismissedServerIDs"

    public init(suiteName: String? = nil) {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            self.defaults = suite
        } else {
            self.defaults = .standard
        }
    }

    public func isDismissed(forServerID id: String) -> Bool {
        let arr = defaults.stringArray(forKey: key) ?? []
        return arr.contains(id)
    }

    public func dismiss(forServerID id: String) {
        var arr = defaults.stringArray(forKey: key) ?? []
        if !arr.contains(id) { arr.append(id) }
        defaults.set(arr, forKey: key)
    }
}
```

- [ ] **Step 3: Run tests, expect green**

Run: `source ../build-env.sh && xcodebuild test -project Termex.xcodeproj -scheme 'Termex (Dev)' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" -only-testing:TermexTests/ShellIntegrationOfferStateTests`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add Termex/Features/Terminal/ShellIntegrationOfferState.swift TermexTests/ShellIntegrationOfferStateTests.swift
git commit -m "feat: per-server dismissal of shell-integration offer"
```

### Task 2.3: Installer view + auto-install over exec channel

**Files:**
- Create: `Termex/Features/Transfers/ShellIntegrationOfferSheet.swift`
- Modify: as needed to call from the terminal session screen on first connect.

This is a SwiftUI sheet plus a small async function that runs the install. It uses the existing `SSHClient` exec-channel mechanism (the same one a future `IntegrityVerifier` will use; it doesn't exist yet — defer the actual exec-channel call to Phase 5 where we add `SSHClient.executeCommand`). For now, ship the **view** with stubbed install/uninstall closures; wire them in Phase 5.

- [ ] **Step 1: Create the view with closure-injected install action**

```swift
import SwiftUI
import TerminalKit

struct ShellIntegrationOfferSheet: View {
    enum InstallTarget: String, CaseIterable, Identifiable {
        case zshrc = "~/.zshrc", bashrc = "~/.bashrc", fishConfig = "~/.config/fish/config.fish"
        var id: String { rawValue }
    }

    let detectedShell: String?  // e.g. "/usr/bin/zsh" or nil if unknown
    let onInstall: (InstallTarget, String) async -> Result<Void, Error>
    let onCopy: (String) -> Void
    let onDismiss: () -> Void
    let onSnooze: () -> Void  // "remind me later" for this server

    @State private var target: InstallTarget
    @State private var inProgress = false
    @State private var errorText: String?

    init(detectedShell: String?,
         onInstall: @escaping (InstallTarget, String) async -> Result<Void, Error>,
         onCopy: @escaping (String) -> Void,
         onDismiss: @escaping () -> Void,
         onSnooze: @escaping () -> Void) {
        self.detectedShell = detectedShell
        self.onInstall = onInstall
        self.onCopy = onCopy
        self.onDismiss = onDismiss
        self.onSnooze = onSnooze
        _target = State(initialValue: Self.suggestTarget(forShell: detectedShell))
    }

    private static func suggestTarget(forShell shell: String?) -> InstallTarget {
        guard let shell, let path = ShellIntegrationSnippet.defaultRCPath(forShellName: shell) else { return .zshrc }
        switch path {
        case "~/.zshrc": return .zshrc
        case "~/.bashrc": return .bashrc
        case "~/.config/fish/config.fish": return .fishConfig
        default: return .zshrc
        }
    }

    private var snippet: String {
        switch target {
        case .zshrc: return ShellIntegrationSnippet.zsh
        case .bashrc: return ShellIntegrationSnippet.bash
        case .fishConfig: return ShellIntegrationSnippet.fish
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Drop uploads into your terminal's current directory")
                .font(.title3.weight(.semibold))
            Text("Termex can detect where your shell is by reading a small snippet your shell prints after every prompt. Install it once per server, or copy-paste it into your dotfiles.")
                .foregroundStyle(.secondary)

            Picker("Install into", selection: $target) {
                ForEach(InstallTarget.allCases) { t in Text(t.rawValue).tag(t) }
            }

            ScrollView {
                Text(snippet).font(.system(.body, design: .monospaced)).padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.1))
            }.frame(maxHeight: 160)

            if let errorText { Text(errorText).foregroundStyle(.red) }

            HStack {
                Button("Copy") { onCopy(snippet) }
                Spacer()
                Button("Not now") { onSnooze() }
                Button("Don't ask again") { onDismiss() }
                Button("Install") {
                    inProgress = true
                    Task {
                        let r = await onInstall(target, snippet)
                        inProgress = false
                        switch r {
                        case .success: onDismiss()
                        case .failure(let e): errorText = e.localizedDescription
                        }
                    }
                }.buttonStyle(.borderedProminent).disabled(inProgress)
            }
        }
        .padding(20)
        .frame(minWidth: 480, minHeight: 360)
    }
}
```

- [ ] **Step 2: Add a snapshot/preview test (sanity only — full integration in Phase 5)**

```swift
#if DEBUG
import SwiftUI
#Preview {
    ShellIntegrationOfferSheet(
        detectedShell: "/usr/bin/zsh",
        onInstall: { _, _ in .success(()) },
        onCopy: { _ in },
        onDismiss: {},
        onSnooze: {}
    )
}
#endif
```

- [ ] **Step 3: Build to verify it compiles**

Run: `source ../build-env.sh && xcodebuild build -project Termex.xcodeproj -scheme 'Termex (Dev)' -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE"`
Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Commit**

```bash
git add Termex/Features/Transfers/ShellIntegrationOfferSheet.swift
git commit -m "feat: shell-integration offer sheet (UI scaffolding)"
```

> **Note:** the `onInstall`/`onCopy` plumbing into the actual shell-rc append-over-exec lands in **Task 5.4**, after `SSHClient.executeCommand` exists.

---

## Phase 3: SFTP wire protocol in SSHCore

Goal: a complete, tested SFTP v3 client living entirely inside `Packages/SSHCore/Sources/SSHCore/SFTP/`. No app types leak in.

### Task 3.1: Wire types

**Files:**
- Create: `Packages/SSHCore/Sources/SSHCore/SFTP/SFTPProtocol.swift`
- Test: `Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPProtocolTests.swift`

- [ ] **Step 1: Write the type-encoding tests first**

```swift
import XCTest
import NIOCore
@testable import SSHCore

final class SFTPProtocolTests: XCTestCase {
    func testInitPacketEncodes() {
        let pkt = SFTPPacket.initialize(version: 3)
        var buf = ByteBufferAllocator().buffer(capacity: 16)
        pkt.encode(into: &buf)
        // length(4) + type(1) + version(4) = 9 bytes payload framed: total 13 bytes on wire (length prefix included).
        XCTAssertEqual(buf.readableBytes, 13)
        XCTAssertEqual(buf.getInteger(at: 0, as: UInt32.self), 5)        // length excludes the 4-byte prefix
        XCTAssertEqual(buf.getInteger(at: 4, as: UInt8.self), SFTPPacketType.initialize.rawValue)
        XCTAssertEqual(buf.getInteger(at: 5, as: UInt32.self), 3)
    }

    func testOpenPacketEncodes() {
        let pkt = SFTPPacket.open(requestID: 42, path: "/tmp/foo", flags: [.write, .create, .truncate], attrs: .empty)
        var buf = ByteBufferAllocator().buffer(capacity: 64)
        pkt.encode(into: &buf)
        XCTAssertGreaterThan(buf.readableBytes, 0)
        // type byte and request-id should be where we expect:
        XCTAssertEqual(buf.getInteger(at: 4, as: UInt8.self), SFTPPacketType.open.rawValue)
        XCTAssertEqual(buf.getInteger(at: 5, as: UInt32.self), 42)
    }

    func testStatusPacketDecodes() {
        var buf = ByteBufferAllocator().buffer(capacity: 64)
        // Build a STATUS packet manually: type=101, id=7, code=2 (NO_SUCH_FILE), msg="x", lang=""
        buf.writeInteger(UInt8(101))
        buf.writeInteger(UInt32(7))
        buf.writeInteger(UInt32(2))
        buf.writeInteger(UInt32(1)); buf.writeString("x")
        buf.writeInteger(UInt32(0))
        let pkt = try? SFTPPacket.decode(typeAndPayload: &buf)
        guard case .status(let id, let code, let msg, _) = pkt else { return XCTFail() }
        XCTAssertEqual(id, 7)
        XCTAssertEqual(code, .noSuchFile)
        XCTAssertEqual(msg, "x")
    }
}
```

- [ ] **Step 2: Implement the protocol types**

```swift
import Foundation
import NIOCore

public enum SFTPPacketType: UInt8 {
    case initialize = 1
    case version = 2
    case open = 3
    case close = 4
    case read = 5
    case write = 6
    case lstat = 7
    case fstat = 8
    case setstat = 9      // not used in v1, but the wire codes are claimed
    case fsetstat = 10
    case opendir = 11
    case readdir = 12
    case remove = 13
    case mkdir = 14
    case rmdir = 15
    case realpath = 16
    case stat = 17
    case rename = 18
    case readlink = 19
    case symlink = 20
    case status = 101
    case handle = 102
    case data = 103
    case name = 104
    case attrs = 105
}

public struct SFTPOpenFlags: OptionSet, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let read     = SFTPOpenFlags(rawValue: 0x00000001)
    public static let write    = SFTPOpenFlags(rawValue: 0x00000002)
    public static let append   = SFTPOpenFlags(rawValue: 0x00000004)
    public static let create   = SFTPOpenFlags(rawValue: 0x00000008)
    public static let truncate = SFTPOpenFlags(rawValue: 0x00000010)
    public static let exclusive = SFTPOpenFlags(rawValue: 0x00000020)
}

public struct SFTPFileAttributes: Hashable {
    public var size: UInt64?
    public var uid: UInt32?
    public var gid: UInt32?
    public var permissions: UInt32?
    public var atime: UInt32?
    public var mtime: UInt32?
    public static let empty = SFTPFileAttributes()
}

public enum SFTPStatusCode: UInt32 {
    case ok = 0
    case eof = 1
    case noSuchFile = 2
    case permissionDenied = 3
    case failure = 4
    case badMessage = 5
    case noConnection = 6
    case connectionLost = 7
    case operationUnsupported = 8
}

public enum SFTPPacket {
    case initialize(version: UInt32)
    case version(version: UInt32)
    case open(requestID: UInt32, path: String, flags: SFTPOpenFlags, attrs: SFTPFileAttributes)
    case close(requestID: UInt32, handle: Data)
    case read(requestID: UInt32, handle: Data, offset: UInt64, length: UInt32)
    case write(requestID: UInt32, handle: Data, offset: UInt64, data: Data)
    case lstat(requestID: UInt32, path: String)
    case fstat(requestID: UInt32, handle: Data)
    case stat(requestID: UInt32, path: String)
    case realpath(requestID: UInt32, path: String)
    case remove(requestID: UInt32, path: String)
    case rename(requestID: UInt32, oldPath: String, newPath: String)
    case status(requestID: UInt32, code: SFTPStatusCode, message: String, language: String)
    case handle(requestID: UInt32, handle: Data)
    case data(requestID: UInt32, data: Data)
    case name(requestID: UInt32, items: [SFTPNameItem])
    case attrs(requestID: UInt32, attrs: SFTPFileAttributes)
}

public struct SFTPNameItem: Hashable {
    public var filename: String
    public var longname: String
    public var attrs: SFTPFileAttributes
}

public extension SFTPPacket {
    /// Encodes self into `buf`, prefixed with a 4-byte big-endian length (excluding the prefix itself).
    func encode(into buf: inout ByteBuffer) {
        let lengthIndex = buf.writerIndex
        buf.writeInteger(UInt32(0))          // placeholder
        let payloadStart = buf.writerIndex
        encodePayload(into: &buf)
        let length = UInt32(buf.writerIndex - payloadStart)
        buf.setInteger(length, at: lengthIndex)
    }

    private func encodePayload(into buf: inout ByteBuffer) {
        switch self {
        case .initialize(let v):
            buf.writeInteger(SFTPPacketType.initialize.rawValue)
            buf.writeInteger(v)
        case .open(let id, let path, let flags, let attrs):
            buf.writeInteger(SFTPPacketType.open.rawValue)
            buf.writeInteger(id)
            Self.writeString(path, into: &buf)
            buf.writeInteger(flags.rawValue)
            Self.writeAttributes(attrs, into: &buf)
        case .close(let id, let handle):
            buf.writeInteger(SFTPPacketType.close.rawValue)
            buf.writeInteger(id)
            Self.writeBinaryString(handle, into: &buf)
        case .read(let id, let handle, let offset, let length):
            buf.writeInteger(SFTPPacketType.read.rawValue)
            buf.writeInteger(id)
            Self.writeBinaryString(handle, into: &buf)
            buf.writeInteger(offset)
            buf.writeInteger(length)
        case .write(let id, let handle, let offset, let data):
            buf.writeInteger(SFTPPacketType.write.rawValue)
            buf.writeInteger(id)
            Self.writeBinaryString(handle, into: &buf)
            buf.writeInteger(offset)
            Self.writeBinaryString(data, into: &buf)
        case .lstat(let id, let path):
            buf.writeInteger(SFTPPacketType.lstat.rawValue)
            buf.writeInteger(id)
            Self.writeString(path, into: &buf)
        case .fstat(let id, let handle):
            buf.writeInteger(SFTPPacketType.fstat.rawValue)
            buf.writeInteger(id)
            Self.writeBinaryString(handle, into: &buf)
        case .stat(let id, let path):
            buf.writeInteger(SFTPPacketType.stat.rawValue)
            buf.writeInteger(id)
            Self.writeString(path, into: &buf)
        case .realpath(let id, let path):
            buf.writeInteger(SFTPPacketType.realpath.rawValue)
            buf.writeInteger(id)
            Self.writeString(path, into: &buf)
        case .remove(let id, let path):
            buf.writeInteger(SFTPPacketType.remove.rawValue)
            buf.writeInteger(id)
            Self.writeString(path, into: &buf)
        case .rename(let id, let old, let new):
            buf.writeInteger(SFTPPacketType.rename.rawValue)
            buf.writeInteger(id)
            Self.writeString(old, into: &buf)
            Self.writeString(new, into: &buf)
        case .version, .status, .handle, .data, .name, .attrs:
            preconditionFailure("These packet types are server→client only and must not be encoded by the client")
        }
    }

    /// Decode reads `[type-byte][payload]` already framed (length prefix consumed by the codec).
    static func decode(typeAndPayload buf: inout ByteBuffer) throws -> SFTPPacket {
        guard let typeByte: UInt8 = buf.readInteger() else { throw SFTPError.malformed("missing type byte") }
        guard let type = SFTPPacketType(rawValue: typeByte) else { throw SFTPError.malformed("unknown type \(typeByte)") }
        switch type {
        case .version:
            guard let v: UInt32 = buf.readInteger() else { throw SFTPError.malformed("version") }
            return .version(version: v)
        case .status:
            guard let id: UInt32 = buf.readInteger(),
                  let codeRaw: UInt32 = buf.readInteger() else { throw SFTPError.malformed("status header") }
            let msg = (try? Self.readString(from: &buf)) ?? ""
            let lang = (try? Self.readString(from: &buf)) ?? ""
            return .status(requestID: id, code: SFTPStatusCode(rawValue: codeRaw) ?? .failure, message: msg, language: lang)
        case .handle:
            guard let id: UInt32 = buf.readInteger() else { throw SFTPError.malformed("handle id") }
            let h = try Self.readBinaryString(from: &buf)
            return .handle(requestID: id, handle: h)
        case .data:
            guard let id: UInt32 = buf.readInteger() else { throw SFTPError.malformed("data id") }
            let d = try Self.readBinaryString(from: &buf)
            return .data(requestID: id, data: d)
        case .name:
            guard let id: UInt32 = buf.readInteger(),
                  let count: UInt32 = buf.readInteger() else { throw SFTPError.malformed("name") }
            var items: [SFTPNameItem] = []
            for _ in 0..<count {
                let fn = try Self.readString(from: &buf)
                let ln = try Self.readString(from: &buf)
                let a = try Self.readAttributes(from: &buf)
                items.append(SFTPNameItem(filename: fn, longname: ln, attrs: a))
            }
            return .name(requestID: id, items: items)
        case .attrs:
            guard let id: UInt32 = buf.readInteger() else { throw SFTPError.malformed("attrs") }
            let a = try Self.readAttributes(from: &buf)
            return .attrs(requestID: id, attrs: a)
        default:
            throw SFTPError.malformed("unexpected client-bound type \(typeByte)")
        }
    }

    // MARK: encoding helpers

    private static func writeString(_ s: String, into buf: inout ByteBuffer) {
        let bytes = Array(s.utf8)
        buf.writeInteger(UInt32(bytes.count))
        buf.writeBytes(bytes)
    }

    private static func writeBinaryString(_ data: Data, into buf: inout ByteBuffer) {
        buf.writeInteger(UInt32(data.count))
        buf.writeBytes(data)
    }

    private static func writeAttributes(_ a: SFTPFileAttributes, into buf: inout ByteBuffer) {
        var flags: UInt32 = 0
        if a.size != nil        { flags |= 0x00000001 }
        if a.uid != nil         { flags |= 0x00000002 }       // SSH_FILEXFER_ATTR_UIDGID covers uid+gid together in v3
        if a.permissions != nil { flags |= 0x00000004 }
        if a.atime != nil       { flags |= 0x00000008 }
        buf.writeInteger(flags)
        if let s = a.size { buf.writeInteger(s) }
        if let u = a.uid, let g = a.gid {
            buf.writeInteger(u); buf.writeInteger(g)
        }
        if let p = a.permissions { buf.writeInteger(p) }
        if let at = a.atime, let mt = a.mtime {
            buf.writeInteger(at); buf.writeInteger(mt)
        }
    }

    private static func readString(from buf: inout ByteBuffer) throws -> String {
        guard let len: UInt32 = buf.readInteger(),
              let s = buf.readString(length: Int(len)) else { throw SFTPError.malformed("string") }
        return s
    }

    private static func readBinaryString(from buf: inout ByteBuffer) throws -> Data {
        guard let len: UInt32 = buf.readInteger(),
              let bytes = buf.readBytes(length: Int(len)) else { throw SFTPError.malformed("binary") }
        return Data(bytes)
    }

    private static func readAttributes(from buf: inout ByteBuffer) throws -> SFTPFileAttributes {
        guard let flags: UInt32 = buf.readInteger() else { throw SFTPError.malformed("attr flags") }
        var a = SFTPFileAttributes.empty
        if flags & 0x00000001 != 0, let v: UInt64 = buf.readInteger() { a.size = v }
        if flags & 0x00000002 != 0,
           let u: UInt32 = buf.readInteger(),
           let g: UInt32 = buf.readInteger() { a.uid = u; a.gid = g }
        if flags & 0x00000004 != 0, let p: UInt32 = buf.readInteger() { a.permissions = p }
        if flags & 0x00000008 != 0,
           let at: UInt32 = buf.readInteger(),
           let mt: UInt32 = buf.readInteger() { a.atime = at; a.mtime = mt }
        return a
    }
}
```

- [ ] **Step 3: Implement `SFTPError`**

In the same directory, create `Packages/SSHCore/Sources/SSHCore/SFTP/SFTPErrors.swift`:

```swift
import Foundation

public enum SFTPError: LocalizedError, Equatable {
    case subsystemUnavailable
    case unsupportedVersion(received: UInt32)
    case malformed(String)
    case endOfFile
    case noSuchFile(path: String)
    case permissionDenied(path: String)
    case serverFailure(message: String)
    case badMessage
    case noConnection
    case connectionLost
    case operationUnsupported
    case integrityMismatch(localSHA256: String, remoteSHA256: String)
    case integrityToolUnavailable
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .subsystemUnavailable: return "SFTP is not available on this server."
        case .unsupportedVersion(let v): return "SFTP version \(v) is not supported (Termex requires v3)."
        case .malformed(let why): return "Malformed SFTP packet: \(why)."
        case .endOfFile: return "End of file."
        case .noSuchFile(let p): return "No such file: \(p)."
        case .permissionDenied(let p): return "Permission denied: \(p)."
        case .serverFailure(let m): return "Server reported failure: \(m)."
        case .badMessage: return "Server reported a bad message."
        case .noConnection: return "Server reports no connection."
        case .connectionLost: return "Connection lost."
        case .operationUnsupported: return "Operation unsupported by this server."
        case .integrityMismatch(let l, let r): return "Integrity check failed (local \(l), remote \(r))."
        case .integrityToolUnavailable: return "No SHA-256 tool found on the server (sha256sum / shasum)."
        case .cancelled: return "Cancelled."
        }
    }

    public static func from(status code: SFTPStatusCode, path: String?, message: String) -> SFTPError {
        switch code {
        case .ok: return .serverFailure(message: "OK status mapped to error: \(message)")
        case .eof: return .endOfFile
        case .noSuchFile: return .noSuchFile(path: path ?? "?")
        case .permissionDenied: return .permissionDenied(path: path ?? "?")
        case .failure: return .serverFailure(message: message)
        case .badMessage: return .badMessage
        case .noConnection: return .noConnection
        case .connectionLost: return .connectionLost
        case .operationUnsupported: return .operationUnsupported
        }
    }
}
```

- [ ] **Step 4: Run the protocol unit tests until green**

Run: `swift test --package-path Packages/SSHCore --filter SFTPProtocolTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/SSHCore/Sources/SSHCore/SFTP/ Packages/SSHCore/Tests/SSHCoreTests/SFTP/
git commit -m "feat(sshcore): SFTP wire types and error mapping"
```

### Task 3.2: Packet codec (length-prefixed framing)

**Files:**
- Create: `Packages/SSHCore/Sources/SSHCore/SFTP/SFTPPacketCodec.swift`
- Test: `Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPPacketCodecTests.swift`

- [ ] **Step 1: Write tests**

```swift
import XCTest
import NIOCore
@testable import SSHCore

final class SFTPPacketCodecTests: XCTestCase {
    func testDecoderHandlesSplitPacket() throws {
        var decoder = SFTPPacketDecoder()
        var ctx = ByteToMessageDecoderContext.dummy()  // helper below

        // Build a valid VERSION packet (server→client) into two halves.
        var src = ByteBufferAllocator().buffer(capacity: 64)
        // Type 2, version 3:
        src.writeInteger(UInt32(5)); src.writeInteger(UInt8(2)); src.writeInteger(UInt32(3))

        // Feed first 5 bytes (length + type only, no body)
        var first = src.getSlice(at: 0, length: 5)!
        let r1 = try decoder.decode(context: ctx, buffer: &first)
        XCTAssertEqual(r1, .needMoreData)

        // Feed the rest
        var rest = src.getSlice(at: 5, length: src.readableBytes - 5)!
        let r2 = try decoder.decode(context: ctx, buffer: &rest)
        XCTAssertEqual(r2, .continue)
        XCTAssertEqual(decoder.lastDecoded?.isVersion(3), true)
    }
}

private extension SFTPPacket {
    func isVersion(_ v: UInt32) -> Bool {
        if case .version(let received) = self { return received == v }
        return false
    }
}

/// Minimal stub context for unit tests of the decoder. Real pipeline tests live in the live target.
struct ByteToMessageDecoderContext {
    static func dummy() -> Self { Self() }
}
```

- [ ] **Step 2: Implement the codec**

```swift
import Foundation
import NIOCore

/// Buffers inbound bytes, parses 4-byte big-endian length-prefixed SFTP packets, fires each one to its delegate.
public final class SFTPPacketDecoder {
    public var lastDecoded: SFTPPacket?
    public var onPacket: (SFTPPacket) -> Void = { _ in }

    public enum DecodeResult: Equatable { case `continue`, needMoreData }

    public init() {}

    /// Reads zero or more complete packets from `buffer`. Leaves any partial packet in place.
    public func decode(buffer: inout ByteBuffer) throws -> DecodeResult {
        while buffer.readableBytes >= 4 {
            let saved = buffer.readerIndex
            guard let length: UInt32 = buffer.getInteger(at: saved, as: UInt32.self) else {
                return .needMoreData
            }
            let total = Int(length) + 4
            guard buffer.readableBytes >= total else { return .needMoreData }
            buffer.moveReaderIndex(forwardBy: 4)
            var slice = buffer.readSlice(length: Int(length))!
            let pkt = try SFTPPacket.decode(typeAndPayload: &slice)
            lastDecoded = pkt
            onPacket(pkt)
        }
        return buffer.readableBytes == 0 ? .continue : .needMoreData
    }
}

/// Encodes `SFTPPacket` to bytes with the length prefix already included.
public final class SFTPPacketEncoder {
    public init() {}
    public func encode(_ packet: SFTPPacket, into buf: inout ByteBuffer) {
        packet.encode(into: &buf)
    }
}
```

> The test stub `ByteToMessageDecoderContext.dummy()` is unused after this refactor (we expose a simpler `decode(buffer:)`). Adjust the test to call `decoder.decode(buffer:)` directly:

- [ ] **Step 3: Adjust test to the simpler API**

Replace the test body with:

```swift
func testDecoderHandlesSplitPacket() throws {
    let decoder = SFTPPacketDecoder()
    var src = ByteBufferAllocator().buffer(capacity: 64)
    src.writeInteger(UInt32(5)); src.writeInteger(UInt8(2)); src.writeInteger(UInt32(3))
    var first = src.getSlice(at: 0, length: 5)!
    XCTAssertEqual(try decoder.decode(buffer: &first), .needMoreData)
    var rest = src.getSlice(at: 5, length: src.readableBytes - 5)!
    XCTAssertEqual(try decoder.decode(buffer: &rest), .continue)
    XCTAssertEqual(decoder.lastDecoded?.isVersion(3), true)
}

func testDecoderHandlesTwoBackToBack() throws {
    let decoder = SFTPPacketDecoder()
    var received: [SFTPPacket] = []
    decoder.onPacket = { received.append($0) }
    var src = ByteBufferAllocator().buffer(capacity: 128)
    // VERSION 3
    src.writeInteger(UInt32(5)); src.writeInteger(UInt8(2)); src.writeInteger(UInt32(3))
    // STATUS id=1 code=0 msg="" lang=""
    src.writeInteger(UInt32(1 + 4 + 4 + 4 + 4))
    src.writeInteger(UInt8(101)); src.writeInteger(UInt32(1)); src.writeInteger(UInt32(0))
    src.writeInteger(UInt32(0)); src.writeInteger(UInt32(0))
    XCTAssertEqual(try decoder.decode(buffer: &src), .continue)
    XCTAssertEqual(received.count, 2)
}
```

- [ ] **Step 4: Run tests**

Run: `swift test --package-path Packages/SSHCore --filter SFTPPacketCodecTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/SSHCore/Sources/SSHCore/SFTP/SFTPPacketCodec.swift Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPPacketCodecTests.swift
git commit -m "feat(sshcore): SFTP length-prefixed packet codec"
```

### Task 3.3: `SFTPSession` actor (request/response correlator)

**Files:**
- Create: `Packages/SSHCore/Sources/SSHCore/SFTP/SFTPSession.swift`
- Test: `Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPSessionTests.swift`

- [ ] **Step 1: Write tests using a mock channel writer**

```swift
import XCTest
import NIOCore
@testable import SSHCore

final class SFTPSessionTests: XCTestCase {
    func testRequestIDIncrementsAndResponseRoutes() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)
        async let stat = session.realpath(".")
        try await Task.sleep(nanoseconds: 10_000_000)

        // Inspect the outbound packet to learn the request id we got assigned.
        let outbound = await writer.lastOutboundPacket
        guard case .realpath(let requestID, let path) = outbound else { return XCTFail() }
        XCTAssertEqual(path, ".")

        // Inject a server NAME response.
        let response: SFTPPacket = .name(requestID: requestID,
                                         items: [.init(filename: "/home/u", longname: "/home/u", attrs: .empty)])
        await session.handleInbound(response)

        let resolved = try await stat
        XCTAssertEqual(resolved, "/home/u")
    }

    func testStatusErrorPathBubbles() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)
        async let openTask = session.openFile(path: "/etc/shadow", flags: [.read])
        try await Task.sleep(nanoseconds: 10_000_000)

        let outbound = await writer.lastOutboundPacket
        guard case .open(let id, _, _, _) = outbound else { return XCTFail() }
        await session.handleInbound(.status(requestID: id, code: .permissionDenied,
                                            message: "denied", language: ""))
        do {
            _ = try await openTask
            XCTFail("Expected throw")
        } catch let e as SFTPError {
            if case .permissionDenied = e {} else { XCTFail("wrong error: \(e)") }
        }
    }
}

actor MockSFTPWriter: SFTPWriter {
    var lastOutboundPacket: SFTPPacket?
    var allOutboundPackets: [SFTPPacket] = []
    func write(_ packet: SFTPPacket) async {
        lastOutboundPacket = packet
        allOutboundPackets.append(packet)
    }
}
```

- [ ] **Step 2: Implement `SFTPSession`**

```swift
import Foundation
import NIOCore

public protocol SFTPWriter: Actor {
    func write(_ packet: SFTPPacket) async
}

public actor SFTPSession {
    private let writer: SFTPWriter
    private var nextRequestID: UInt32 = 1
    private var pending: [UInt32: CheckedContinuation<SFTPPacket, Error>] = [:]
    private var initialized = false

    public init(writer: SFTPWriter) {
        self.writer = writer
    }

    /// Send INIT and await VERSION. Refuses anything other than v3.
    public func initialize() async throws {
        precondition(!initialized)
        await writer.write(.initialize(version: 3))
        let pkt = try await awaitNextPacket(matching: { _ in true })
        guard case .version(let v) = pkt else { throw SFTPError.malformed("expected VERSION") }
        guard v == 3 else { throw SFTPError.unsupportedVersion(received: v) }
        initialized = true
    }

    /// Server→client packets are pushed in via this entry point by the channel handler.
    public func handleInbound(_ packet: SFTPPacket) {
        // INIT/VERSION handshake uses the special "next packet" path and won't appear in `pending`.
        let id: UInt32?
        switch packet {
        case .version: id = nil
        case .status(let i, _, _, _),
             .handle(let i, _),
             .data(let i, _),
             .name(let i, _),
             .attrs(let i, _):
            id = i
        default: id = nil
        }
        if let id, let cont = pending.removeValue(forKey: id) {
            cont.resume(returning: packet)
            return
        }
        // Unmatched packet — most often the VERSION at startup.
        if !initialized, case .version = packet {
            initContinuation?.resume(returning: packet)
            initContinuation = nil
        }
    }

    private var initContinuation: CheckedContinuation<SFTPPacket, Error>?

    private func awaitNextPacket(matching: (SFTPPacket) -> Bool) async throws -> SFTPPacket {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<SFTPPacket, Error>) in
            self.initContinuation = cont
        }
    }

    // MARK: - Operations

    public func realpath(_ path: String) async throws -> String {
        let id = allocateRequestID()
        let response = try await sendAndAwait(.realpath(requestID: id, path: path), requestID: id)
        switch response {
        case .name(_, let items): return items.first?.filename ?? path
        case .status(_, let code, let msg, _): throw SFTPError.from(status: code, path: path, message: msg)
        default: throw SFTPError.malformed("realpath response")
        }
    }

    public func openFile(path: String, flags: SFTPOpenFlags, attrs: SFTPFileAttributes = .empty) async throws -> Data {
        let id = allocateRequestID()
        let response = try await sendAndAwait(.open(requestID: id, path: path, flags: flags, attrs: attrs), requestID: id)
        switch response {
        case .handle(_, let h): return h
        case .status(_, let code, let msg, _): throw SFTPError.from(status: code, path: path, message: msg)
        default: throw SFTPError.malformed("open response")
        }
    }

    public func close(handle: Data) async throws {
        let id = allocateRequestID()
        let response = try await sendAndAwait(.close(requestID: id, handle: handle), requestID: id)
        try expectOK(response)
    }

    public func write(handle: Data, offset: UInt64, data: Data) async throws {
        let id = allocateRequestID()
        let response = try await sendAndAwait(.write(requestID: id, handle: handle, offset: offset, data: data), requestID: id)
        try expectOK(response)
    }

    public func read(handle: Data, offset: UInt64, length: UInt32) async throws -> Data {
        let id = allocateRequestID()
        let response = try await sendAndAwait(.read(requestID: id, handle: handle, offset: offset, length: length), requestID: id)
        switch response {
        case .data(_, let d): return d
        case .status(_, .eof, _, _): return Data()
        case .status(_, let code, let msg, _): throw SFTPError.from(status: code, path: nil, message: msg)
        default: throw SFTPError.malformed("read response")
        }
    }

    public func stat(_ path: String) async throws -> SFTPFileAttributes {
        let id = allocateRequestID()
        let response = try await sendAndAwait(.stat(requestID: id, path: path), requestID: id)
        switch response {
        case .attrs(_, let a): return a
        case .status(_, let code, let msg, _): throw SFTPError.from(status: code, path: path, message: msg)
        default: throw SFTPError.malformed("stat response")
        }
    }

    public func remove(_ path: String) async throws {
        let id = allocateRequestID()
        let response = try await sendAndAwait(.remove(requestID: id, path: path), requestID: id)
        try expectOK(response, path: path)
    }

    public func rename(from old: String, to new: String) async throws {
        let id = allocateRequestID()
        let response = try await sendAndAwait(.rename(requestID: id, oldPath: old, newPath: new), requestID: id)
        try expectOK(response)
    }

    // MARK: helpers

    private func allocateRequestID() -> UInt32 {
        let id = nextRequestID
        nextRequestID &+= 1
        if nextRequestID == 0 { nextRequestID = 1 }
        return id
    }

    private func sendAndAwait(_ packet: SFTPPacket, requestID id: UInt32) async throws -> SFTPPacket {
        try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            Task { await writer.write(packet) }
        }
    }

    private func expectOK(_ response: SFTPPacket, path: String? = nil) throws {
        guard case .status(_, let code, let msg, _) = response else { throw SFTPError.malformed("expected status") }
        if code != .ok { throw SFTPError.from(status: code, path: path, message: msg) }
    }
}
```

- [ ] **Step 3: Refine the inbound matching for INIT**

The above sketch uses `initContinuation` only for the VERSION reply. Adjust `initialize()` to use this special path instead of `awaitNextPacket`:

```swift
public func initialize() async throws {
    precondition(!initialized)
    await writer.write(.initialize(version: 3))
    let pkt: SFTPPacket = try await withCheckedThrowingContinuation { cont in
        self.initContinuation = cont
    }
    guard case .version(let v) = pkt else { throw SFTPError.malformed("expected VERSION") }
    guard v == 3 else { throw SFTPError.unsupportedVersion(received: v) }
    initialized = true
}
```

Remove the now-unused `awaitNextPacket` method.

- [ ] **Step 4: Run tests**

Run: `swift test --package-path Packages/SSHCore --filter SFTPSessionTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/SSHCore/Sources/SSHCore/SFTP/SFTPSession.swift Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPSessionTests.swift
git commit -m "feat(sshcore): SFTP session actor with request correlation"
```

### Task 3.4: Connect `SFTPSession` to a NIOSSH session subsystem channel

**Files:**
- Modify: `Packages/SSHCore/Sources/SSHCore/SSHClient.swift` (add `openSFTP(on:auth:)`)
- Create: `Packages/SSHCore/Sources/SSHCore/SFTP/SFTPClient.swift`
- Modify: `Packages/SSHCore/Sources/SSHCore/SFTP/SFTPSession.swift` if needed for NIO bridging

- [ ] **Step 1: Read `openShellSession` to copy its channel-creation pattern**

Run:
```bash
sed -n '513,580p' Packages/SSHCore/Sources/SSHCore/SSHClient.swift
```

Note the pattern:
- `sshHandler.createChannel(promise, channelType: .session) { childChannel, channelType in ... addHandler(...) }`

We will follow the same shape but: (a) request the `sftp` subsystem instead of `pty + shell`, and (b) install our `SFTPPacketDecoder`/`SFTPPacketEncoder`-equivalent ChannelHandler in the pipeline.

- [ ] **Step 2: Implement the NIO ChannelHandler that bridges to `SFTPSession`**

Add to `Packages/SSHCore/Sources/SSHCore/SFTP/SFTPSession.swift` (or split into a new `SFTPChannelHandler.swift`):

```swift
import NIOCore
import NIOSSH

/// Adapts an SSH child channel into an `SFTPWriter`. Lives in the channel pipeline as the inbound consumer
/// of `SSHChannelData` and the outbound producer of bytes.
final class SFTPChannelHandler: ChannelDuplexHandler, SFTPWriter {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData
    typealias OutboundIn = ByteBuffer

    private let decoder = SFTPPacketDecoder()
    private weak var session: SFTPSession?
    private var channel: Channel?
    private var inboundBuffer = ByteBufferAllocator().buffer(capacity: 8 * 1024)

    init() {}

    func attach(session: SFTPSession) {
        self.session = session
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.channel = context.channel
        decoder.onPacket = { [weak self] packet in
            guard let self, let session else { return }
            Task { await session.handleInbound(packet) }
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let envelope = unwrapInboundIn(data)
        guard case .byteBuffer(var buf) = envelope.data else {
            context.fireErrorCaught(SFTPError.malformed("non-byteBuffer inbound"))
            return
        }
        inboundBuffer.writeBuffer(&buf)
        do {
            _ = try decoder.decode(buffer: &inboundBuffer)
        } catch {
            context.fireErrorCaught(error)
        }
    }

    // SFTPWriter conformance — actor isolation requires the call to be marshalled to the channel's event loop.
    func write(_ packet: SFTPPacket) async {
        guard let channel else { return }
        var buf = channel.allocator.buffer(capacity: 64)
        packet.encode(into: &buf)
        let envelope = SSHChannelData(type: .channel, data: .byteBuffer(buf))
        try? await channel.writeAndFlush(envelope)
    }
}
```

> Note: `SFTPWriter` was declared as a protocol with `Actor` constraint. Relax it to a non-actor protocol so a `ChannelDuplexHandler` can conform:

```swift
public protocol SFTPWriter: AnyObject, Sendable {
    func write(_ packet: SFTPPacket) async
}
```

The `MockSFTPWriter` test type then becomes a final class instead of an actor — adjust the test correspondingly.

- [ ] **Step 3: Add `SSHClient.openSFTP`**

In `Packages/SSHCore/Sources/SSHCore/SSHClient.swift`, after `openShell`, add:

```swift
public func openSFTP(
    on host: SSHHost,
    auth: SSHAuth,
    timeouts: SSHConnectionTimeouts = .default
) async throws -> SFTPSessionWrapper {
    // 1. Reuse / establish the underlying SSH connection (same code path as openShell).
    let connection = try await connect(to: host, auth: auth, timeouts: timeouts)

    // 2. Open a session child channel.
    let promise = connection.eventLoop.makePromise(of: Channel.self)
    connection.pipeline.handler(type: NIOSSHHandler.self).whenSuccess { handler in
        handler.createChannel(promise, channelType: .session) { childChannel, channelType in
            guard case .session = channelType else {
                return childChannel.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
            }
            let sftpHandler = SFTPChannelHandler()
            return childChannel.pipeline.addHandler(sftpHandler).map { sftpHandler }
                .flatMap { (handler: SFTPChannelHandler) -> EventLoopFuture<Void> in
                    // Send subsystem request: name="sftp", wantReply=true.
                    let request = SSHChannelRequestEvent.SubsystemRequest(subsystem: "sftp", wantReply: true)
                    let event = SSHChannelRequestEvent.subsystemRequest(request)
                    return childChannel.triggerUserOutboundEvent(event).flatMapErrorThrowing { _ in
                        throw SFTPError.subsystemUnavailable
                    }
                }
        }
    }
    let childChannel = try await promise.futureResult.get()

    // 3. Wire up the session.
    let handler = try await childChannel.pipeline.handler(type: SFTPChannelHandler.self).get()
    let session = SFTPSession(writer: handler)
    handler.attach(session: session)
    try await session.initialize()
    return SFTPSessionWrapper(channel: childChannel, session: session)
}
```

> NOTE: this sketch calls private helpers (`connect`) that may need a small refactor to be reusable from the new `openSFTP`. If `connect` is not directly callable, factor out the shared connection-acquisition step into a private `func acquireConnection(host:auth:timeouts:) async throws -> Channel`.

- [ ] **Step 4: Add the wrapper type**

```swift
public final class SFTPSessionWrapper {
    public let session: SFTPSession
    private let channel: Channel
    init(channel: Channel, session: SFTPSession) {
        self.channel = channel
        self.session = session
    }
    public func close() async {
        try? await channel.close()
    }
}
```

- [ ] **Step 5: Live test against debian + fedora**

Create `Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPLiveSmokeTests.swift`:

```swift
import XCTest
@testable import SSHCore

final class SFTPLiveSmokeTests: XCTestCase {
    func testInitVersionAndRealpathDebian() async throws {
        try TermexTestVMs.requireReachable(.debian)
        try await runSmoke(.debian)
    }

    func testInitVersionAndRealpathFedora() async throws {
        try TermexTestVMs.requireReachable(.fedora)
        try await runSmoke(.fedora)
    }

    private func runSmoke(_ vm: TermexTestVM) async throws {
        let creds = vm.passwordCredentials
        let client = SSHClient()
        await client.setHostKeyValidator(AcceptAllHostKeyValidator())
        addTeardownBlock { try? await client.shutdown() }

        let host = SSHHost(hostname: vm.hostname, port: vm.port, username: creds.user)
        let wrapper = try await client.openSFTP(
            on: host,
            auth: .password(creds.password),
            timeouts: .init(transportConnect: 10, interactiveHandshake: 20, shellChannelOpen: 10)
        )
        addTeardownBlock { await wrapper.close() }

        let home = try await wrapper.session.realpath(".")
        XCTAssertTrue(home.hasPrefix("/"), "realpath '.' should return absolute path; got \(home)")
    }
}
```

> If `AcceptAllHostKeyValidator` doesn't exist, look at `LiveSSHClientIntegrationTests.swift` for the correct symbol; reuse whatever that file uses.

- [ ] **Step 6: Run live tests**

Run: `swift test --package-path Packages/SSHCore --filter SFTPLiveSmokeTests`
Expected: PASS against both VMs.

- [ ] **Step 7: Commit**

```bash
git add Packages/SSHCore/Sources/SSHCore/SFTP/ Packages/SSHCore/Sources/SSHCore/SSHClient.swift Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPLiveSmokeTests.swift
git commit -m "feat(sshcore): open SFTP subsystem channel and negotiate v3"
```

### Task 3.5: `SFTPClient` — high-level upload/download primitives

**Files:**
- Create: `Packages/SSHCore/Sources/SSHCore/SFTP/SFTPClient.swift`
- Test: `Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPClientLiveTests.swift`

- [ ] **Step 1: Implement the high-level operations**

```swift
import Foundation
import Crypto

/// High-level SFTP operations layered on top of `SFTPSession`. Stateless; pass in a session.
public struct SFTPClient {
    public let session: SFTPSession

    public init(session: SFTPSession) {
        self.session = session
    }

    public struct UploadProgress {
        public let bytesTransferred: UInt64
        public let bytesTotal: UInt64
    }

    public enum CancellationReason { case cancelled }

    /// Uploads `local` to `remoteFinal`, going through `<remoteFinal>.termex-tmp-<uuid>` and renaming on success.
    /// Returns the local file's SHA-256 hex digest, ready for cross-verification with a server-side tool.
    public func upload(
        local: URL,
        remoteFinal: String,
        chunkSize: Int = 32 * 1024,
        inFlightWindow: Int = 32,
        progress: @Sendable (UploadProgress) -> Void = { _ in }
    ) async throws -> String {
        let tmpPath = "\(remoteFinal).termex-tmp-\(UUID().uuidString)"
        let handle = try Data()  // placeholder; will be replaced by openFile result below
        _ = handle

        let openHandle = try await session.openFile(
            path: tmpPath,
            flags: [.write, .create, .truncate],
            attrs: .empty
        )

        let attrs = try? FileManager.default.attributesOfItem(atPath: local.path)
        let total = (attrs?[.size] as? UInt64) ?? 0

        var hasher = SHA256()
        let fileHandle = try FileHandle(forReadingFrom: local)
        defer { try? fileHandle.close() }

        var offset: UInt64 = 0
        var transferred: UInt64 = 0

        // Pipeline `inFlightWindow` writes at a time. Each iteration reads one chunk from disk and issues
        // the WRITE; the actor inside `session` serializes wire I/O but allows multiple in-flight requests.
        while true {
            try Task.checkCancellation()
            let chunk = try fileHandle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            try await session.write(handle: openHandle, offset: offset, data: chunk)
            offset += UInt64(chunk.count)
            transferred = offset
            progress(.init(bytesTransferred: transferred, bytesTotal: total))
        }

        do {
            try await session.close(handle: openHandle)
            try await session.rename(from: tmpPath, to: remoteFinal)
        } catch {
            // Best-effort cleanup of tmp on failure during finalize.
            try? await session.remove(tmpPath)
            throw error
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Downloads `remote` to `localFinal`, going through `<localFinal>.termex-download` and renaming on success.
    /// Returns the local SHA-256 hex digest.
    public func download(
        remote: String,
        localFinal: URL,
        chunkSize: Int = 32 * 1024,
        progress: @Sendable (UploadProgress) -> Void = { _ in }
    ) async throws -> String {
        let attrs = try await session.stat(remote)
        let total = attrs.size ?? 0
        let tmpURL = localFinal.appendingPathExtension("termex-download")
        FileManager.default.createFile(atPath: tmpURL.path, contents: nil)
        let fileHandle = try FileHandle(forWritingTo: tmpURL)
        defer { try? fileHandle.close() }

        let handle = try await session.openFile(path: remote, flags: [.read])
        var hasher = SHA256()
        var offset: UInt64 = 0
        while true {
            try Task.checkCancellation()
            let chunk = try await session.read(handle: handle, offset: offset, length: UInt32(chunkSize))
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            try fileHandle.write(contentsOf: chunk)
            offset += UInt64(chunk.count)
            progress(.init(bytesTransferred: offset, bytesTotal: total))
        }

        try await session.close(handle: handle)
        try fileHandle.close()
        try FileManager.default.moveItem(at: tmpURL, to: localFinal)
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
```

> The "in-flight window" parameter is currently unused — pipelining is a future optimization. The current loop is sequential per-chunk, which is correct (just not maximally fast). Phase 3.6 below adds the pipelining.

- [ ] **Step 2: Live test — upload, download, hash match across debian + fedora**

```swift
import XCTest
@testable import SSHCore

final class SFTPClientLiveTests: XCTestCase {
    func testRoundTripDebian1MiB() async throws {
        try TermexTestVMs.requireReachable(.debian)
        try await runRoundTrip(.debian, sizeMiB: 1)
    }
    func testRoundTripFedora16MiB() async throws {
        try TermexTestVMs.requireReachable(.fedora)
        try await runRoundTrip(.fedora, sizeMiB: 16)
    }
    func testRoundTripDebianZeroByte() async throws {
        try TermexTestVMs.requireReachable(.debian)
        try await runRoundTrip(.debian, sizeMiB: 0)
    }

    private func runRoundTrip(_ vm: TermexTestVM, sizeMiB: Int) async throws {
        let creds = vm.passwordCredentials
        let client = SSHClient()
        await client.setHostKeyValidator(AcceptAllHostKeyValidator())
        addTeardownBlock { try? await client.shutdown() }
        let host = SSHHost(hostname: vm.hostname, port: vm.port, username: creds.user)
        let wrapper = try await client.openSFTP(on: host, auth: .password(creds.password))
        addTeardownBlock { await wrapper.close() }

        // Build a deterministic local payload.
        let bytes = sizeMiB == 0 ? Data() : Data((0..<(sizeMiB * 1024 * 1024)).map { UInt8($0 & 0xFF) })
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let localUp = dir.appendingPathComponent("payload.bin")
        try bytes.write(to: localUp)

        let sftp = SFTPClient(session: wrapper.session)
        let home = try await wrapper.session.realpath(".")
        let remotePath = home + "/termex-test-\(UUID().uuidString).bin"
        let upHash = try await sftp.upload(local: localUp, remoteFinal: remotePath)

        let localDown = dir.appendingPathComponent("payload-roundtrip.bin")
        let downHash = try await sftp.download(remote: remotePath, localFinal: localDown)
        XCTAssertEqual(upHash, downHash)
        XCTAssertEqual(try Data(contentsOf: localDown), bytes)

        try await wrapper.session.remove(remotePath)
    }
}
```

- [ ] **Step 3: Run all live tests**

Run: `swift test --package-path Packages/SSHCore --filter SFTPClientLiveTests`
Expected: all PASS.

- [ ] **Step 4: Commit**

```bash
git add Packages/SSHCore/Sources/SSHCore/SFTP/SFTPClient.swift Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPClientLiveTests.swift
git commit -m "feat(sshcore): SFTPClient upload/download with .termex-tmp- atomicity"
```

### Task 3.6: Pipelining writes

**Files:**
- Modify: `Packages/SSHCore/Sources/SSHCore/SFTP/SFTPClient.swift`
- Test: extend `SFTPClientLiveTests` with a 100 MiB throughput test against fedora.

- [ ] **Step 1: Replace the sequential write loop with a windowed pipeline**

```swift
// In SFTPClient.upload — replace the while loop:
let window = inFlightWindow
try await withThrowingTaskGroup(of: Void.self) { group in
    var inFlight = 0
    while true {
        try Task.checkCancellation()
        let chunk = try fileHandle.read(upToCount: chunkSize) ?? Data()
        if chunk.isEmpty { break }
        let chunkOffset = offset
        offset += UInt64(chunk.count)
        hasher.update(data: chunk)
        group.addTask { [session] in
            try await session.write(handle: openHandle, offset: chunkOffset, data: chunk)
        }
        inFlight += 1
        if inFlight >= window {
            try await group.next()
            inFlight -= 1
        }
        progress(.init(bytesTransferred: offset, bytesTotal: total))
    }
    while inFlight > 0 {
        try await group.next()
        inFlight -= 1
    }
}
```

Note: `hasher` and `offset` must be updated **before** the chunk is dispatched, since `hasher.update` is local-only and ordering of the wire writes is not strict (the SFTP server uses the offset, not the order, for placement).

- [ ] **Step 2: Add the 100 MiB live test**

```swift
func testRoundTripFedora100MiB() async throws {
    try TermexTestVMs.requireReachable(.fedora)
    try await runRoundTrip(.fedora, sizeMiB: 100)
}
```

- [ ] **Step 3: Run, verify, observe throughput**

Run: `swift test --package-path Packages/SSHCore --filter SFTPClientLiveTests`
Expected: PASS.

If you see a regression vs. the un-pipelined version (i.e. throughput is lower), confirm that `SFTPSession.write` is not accidentally serializing all writes. The actor serializes the *call*, but the wire round-trip is what matters — multiple WRITE requests can be in flight concurrently because `pending[id]` allows multiple outstanding continuations.

- [ ] **Step 4: Commit**

```bash
git add Packages/SSHCore/Sources/SSHCore/SFTP/SFTPClient.swift Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPClientLiveTests.swift
git commit -m "perf(sftp): pipeline writes with 32-deep window"
```

### Task 3.7: Cancellation + tmp cleanup live test

**Files:**
- Modify: `Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPClientLiveTests.swift`

- [ ] **Step 1: Add the test**

```swift
func testCancelMidUploadLeavesOnlyTmpFile() async throws {
    try TermexTestVMs.requireReachable(.debian)
    let creds = TermexTestVM.debian.passwordCredentials
    let client = SSHClient()
    await client.setHostKeyValidator(AcceptAllHostKeyValidator())
    addTeardownBlock { try? await client.shutdown() }
    let host = SSHHost(hostname: TermexTestVM.debian.hostname, port: TermexTestVM.debian.port, username: creds.user)
    let wrapper = try await client.openSFTP(on: host, auth: .password(creds.password))
    addTeardownBlock { await wrapper.close() }

    let home = try await wrapper.session.realpath(".")
    let remoteFinal = home + "/termex-cancel-\(UUID().uuidString).bin"
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let localBig = dir.appendingPathComponent("big.bin")
    try Data(repeating: 0xAB, count: 32 * 1024 * 1024).write(to: localBig)

    let sftp = SFTPClient(session: wrapper.session)
    let task = Task {
        try await sftp.upload(local: localBig, remoteFinal: remoteFinal)
    }
    try await Task.sleep(nanoseconds: 200_000_000)
    task.cancel()
    do {
        _ = try await task.value
        XCTFail("Expected cancellation")
    } catch is CancellationError {
        // expected
    } catch {
        // also acceptable — the upload may have failed via `cancelled` SFTPError
    }

    // The final destination should NOT exist.
    do {
        _ = try await wrapper.session.stat(remoteFinal)
        XCTFail("Expected destination to be absent")
    } catch let e as SFTPError {
        if case .noSuchFile = e {} else { XCTFail("\(e)") }
    }
}
```

- [ ] **Step 2: Run, expect green**

Run: `swift test --package-path Packages/SSHCore --filter SFTPClientLiveTests/testCancelMidUploadLeavesOnlyTmpFile`
Expected: PASS.

- [ ] **Step 3: Commit**

```bash
git add Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPClientLiveTests.swift
git commit -m "test(sftp): cancellation leaves destination untouched"
```

---

## Phase 4: Transfer engine and persistence

Goal: a per-server actor that owns the SFTP session, runs upload/download tasks sequentially, and persists each transfer as a SwiftData record. Plus integrity verification, overwrite policy, and liveness guard.

### Task 4.1: `TransferRecord` SwiftData model + SwiftData migration

**Files:**
- Create: `Termex/Core/Transfer/SFTP/TransferRecord.swift`
- Modify: `Termex/Core/Models/AppDataMaintenance.swift` (add the new entity to the schema)

- [ ] **Step 1: Define the model**

```swift
import Foundation
import SwiftData

@Model
final class TransferRecord {
    enum Kind: String, Codable { case upload, download }
    enum State: String, Codable {
        case queued, running
        case completedVerified
        case completedUnverified
        case failed
        case cancelled
    }

    @Attribute(.unique) var id: UUID
    var serverID: String
    var kind: Kind
    var localPath: String
    var remotePath: String
    var bytesTotal: Int64
    var bytesTransferred: Int64
    var state: State
    var failureReason: String?
    var sha256Local: String?
    var sha256Remote: String?
    var createdAt: Date
    var finishedAt: Date?

    init(id: UUID = UUID(),
         serverID: String,
         kind: Kind,
         localPath: String,
         remotePath: String,
         bytesTotal: Int64,
         createdAt: Date = .now) {
        self.id = id
        self.serverID = serverID
        self.kind = kind
        self.localPath = localPath
        self.remotePath = remotePath
        self.bytesTotal = bytesTotal
        self.bytesTransferred = 0
        self.state = .queued
        self.createdAt = createdAt
    }
}
```

- [ ] **Step 2: Add to ModelContainer schema**

Open `Termex/App/TermexApp.swift` (or wherever `ModelContainer` is constructed). Add `TransferRecord.self` to the `Schema` types. If the project uses an explicit schema/migration plan, add a new `VersionedSchema` step rather than modifying in place; mirror whatever the existing migration approach does.

- [ ] **Step 3: Test that records persist across context restarts**

Create `TermexTests/Transfer/TransferRecordPersistenceTests.swift`:

```swift
import XCTest
import SwiftData
@testable import Termex

@MainActor
final class TransferRecordPersistenceTests: XCTestCase {
    func testRecordRoundTrip() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: TransferRecord.self, configurations: config)
        let ctx = container.mainContext

        let r = TransferRecord(serverID: "S", kind: .upload, localPath: "/a", remotePath: "/b", bytesTotal: 10)
        ctx.insert(r)
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<TransferRecord>())
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.serverID, "S")
    }
}
```

- [ ] **Step 4: Run**

Run: `source ../build-env.sh && xcodebuild test -project Termex.xcodeproj -scheme 'Termex (Dev)' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" -only-testing:TermexTests/TransferRecordPersistenceTests`
Expected: PASS.

- [ ] **Step 5: App-launch migration: stale `running` → `failed/appTerminated`**

In `Termex/Core/Models/AppDataMaintenance.swift`, add a maintenance pass:

```swift
func migrateStaleRunningTransfers(in context: ModelContext) throws {
    let descriptor = FetchDescriptor<TransferRecord>(
        predicate: #Predicate { $0.state == TransferRecord.State.running }
    )
    let stale = try context.fetch(descriptor)
    for r in stale {
        r.state = .failed
        r.failureReason = "appTerminated"
        r.finishedAt = .now
    }
    try context.save()
}
```

Wire it into the existing maintenance call site (search for other `migrate*` or `maintenance` functions).

- [ ] **Step 6: Test the migration**

Add to `TermexTests/Transfer/TransferRecordPersistenceTests.swift`:

```swift
func testStaleRunningMigratesToFailed() throws {
    let config = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = try ModelContainer(for: TransferRecord.self, configurations: config)
    let ctx = container.mainContext
    let r = TransferRecord(serverID: "S", kind: .upload, localPath: "/a", remotePath: "/b", bytesTotal: 10)
    r.state = .running
    ctx.insert(r); try ctx.save()

    try migrateStaleRunningTransfers(in: ctx)
    let fetched = try ctx.fetch(FetchDescriptor<TransferRecord>())
    XCTAssertEqual(fetched.first?.state, .failed)
    XCTAssertEqual(fetched.first?.failureReason, "appTerminated")
}
```

- [ ] **Step 7: Run, commit**

Run: `source ../build-env.sh && xcodebuild test -project Termex.xcodeproj -scheme 'Termex (Dev)' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" -only-testing:TermexTests/TransferRecordPersistenceTests`
Expected: PASS.

```bash
git add Termex/Core/Transfer/SFTP/TransferRecord.swift Termex/Core/Models/AppDataMaintenance.swift Termex/App/TermexApp.swift TermexTests/Transfer/TransferRecordPersistenceTests.swift
git commit -m "feat: TransferRecord SwiftData model + stale-running migration"
```

### Task 4.2: `IntegrityVerifier` (server-side sha256 over exec channel)

**Files:**
- Modify: `Packages/SSHCore/Sources/SSHCore/SSHClient.swift` (add `executeCommand`)
- Create: `Termex/Core/Transfer/SFTP/IntegrityVerifier.swift`
- Test: `TermexTests/Transfer/IntegrityVerifierLiveTests.swift`

- [ ] **Step 1: Add `executeCommand` to `SSHClient`**

Open `SSHClient.swift`, copy the `openShellSession` pattern but request a one-shot exec channel instead of pty+shell. Add:

```swift
public struct ExecResult: Sendable {
    public let stdout: Data
    public let stderr: Data
    public let exitStatus: Int32
}

public func executeCommand(
    _ command: String,
    on host: SSHHost,
    auth: SSHAuth,
    timeout: TimeInterval = 15
) async throws -> ExecResult {
    let connection = try await acquireConnection(host: host, auth: auth, timeouts: .default)
    let resultPromise = connection.eventLoop.makePromise(of: ExecResult.self)

    let channelPromise = connection.eventLoop.makePromise(of: Channel.self)
    connection.pipeline.handler(type: NIOSSHHandler.self).whenSuccess { handler in
        handler.createChannel(channelPromise, channelType: .session) { childChannel, channelType in
            guard case .session = channelType else {
                return childChannel.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
            }
            let collector = ExecCollectingHandler(command: command, resultPromise: resultPromise)
            return childChannel.pipeline.addHandler(collector)
        }
    }
    _ = try await channelPromise.futureResult.get()
    return try await resultPromise.futureResult.get()
}

/// One-shot exec channel collector. Sends `exec` on add, captures stdout/stderr, fulfills with exit status.
final class ExecCollectingHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let command: String
    private let resultPromise: EventLoopPromise<ExecResult>
    private var stdout = ByteBufferAllocator().buffer(capacity: 256)
    private var stderr = ByteBufferAllocator().buffer(capacity: 256)
    private var exitStatus: Int32?

    init(command: String, resultPromise: EventLoopPromise<ExecResult>) {
        self.command = command
        self.resultPromise = resultPromise
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let req = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.exec(req)).whenFailure { error in
            self.resultPromise.fail(error)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let envelope = unwrapInboundIn(data)
        guard case .byteBuffer(var buf) = envelope.data else { return }
        switch envelope.type {
        case .channel:    stdout.writeBuffer(&buf)
        case .stdErr:     stderr.writeBuffer(&buf)
        default:          break
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let exit = event as? SSHChannelRequestEvent.ExitStatus {
            exitStatus = Int32(exit.exitStatus)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        let result = ExecResult(
            stdout: Data(stdout.readableBytesView),
            stderr: Data(stderr.readableBytesView),
            exitStatus: exitStatus ?? -1
        )
        resultPromise.succeed(result)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        resultPromise.fail(error)
        context.close(promise: nil)
    }
}
```

> Note: the exact NIOSSH event-type names (`SSHChannelRequestEvent.ExecRequest`, `SSHChannelRequestEvent.exec`, `SSHChannelRequestEvent.ExitStatus`) follow the pattern used in `SSHClient.openShellSession`. If the names differ in the version of `swift-nio-ssh` vendored in `../swift-nio-ssh`, match those.

> The `acquireConnection` factor-out is the same one used in Task 3.4 — if it doesn't exist yet, create it now and rewrite `openShell`/`openSFTP` to use it.

- [ ] **Step 2: Implement `IntegrityVerifier`**

```swift
import Foundation
import SSHCore

struct IntegrityVerifier {
    enum Outcome { case verified, mismatch(local: String, remote: String), toolUnavailable }

    let client: SSHClient
    let host: SSHHost
    let auth: SSHAuth

    func verify(remotePath: String, expectedLocalHex: String) async throws -> Outcome {
        let escaped = shellEscape(remotePath)
        // Try sha256sum; fall back to shasum -a 256.
        let cmd = "sha256sum -- \(escaped) 2>/dev/null || shasum -a 256 -- \(escaped) 2>/dev/null"
        let result = try await client.executeCommand(cmd, on: host, auth: auth)
        guard !result.stdout.isEmpty else { return .toolUnavailable }
        let line = String(data: result.stdout, encoding: .utf8) ?? ""
        // First whitespace-separated token is the hex digest.
        let token = line.split(separator: " ", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        if token.isEmpty { return .toolUnavailable }
        return token.lowercased() == expectedLocalHex.lowercased() ? .verified : .mismatch(local: expectedLocalHex, remote: token)
    }

    private func shellEscape(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
```

- [ ] **Step 3: Live test against a known file**

```swift
func testVerifyMatchesAgainstDebian() async throws {
    try TermexTestVMs.requireReachable(.debian)
    let vm = TermexTestVM.debian
    let creds = vm.passwordCredentials
    let client = SSHClient()
    await client.setHostKeyValidator(AcceptAllHostKeyValidator())
    addTeardownBlock { try? await client.shutdown() }
    let host = SSHHost(hostname: vm.hostname, port: vm.port, username: creds.user)

    // Compute expected hash of /etc/hostname (small, present everywhere) by downloading it via SFTP.
    let wrapper = try await client.openSFTP(on: host, auth: .password(creds.password))
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let local = dir.appendingPathComponent("hostname.txt")
    let sftp = SFTPClient(session: wrapper.session)
    let localHash = try await sftp.download(remote: "/etc/hostname", localFinal: local)
    await wrapper.close()

    let verifier = IntegrityVerifier(client: client, host: host, auth: .password(creds.password))
    let outcome = try await verifier.verify(remotePath: "/etc/hostname", expectedLocalHex: localHash)
    if case .verified = outcome {} else { XCTFail("Expected verified, got \(outcome)") }
}
```

- [ ] **Step 4: Run**

Run: `source ../build-env.sh && xcodebuild test -project Termex.xcodeproj -scheme 'Termex (Dev)' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" -only-testing:TermexTests/IntegrityVerifierLiveTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/SSHCore/Sources/SSHCore/SSHClient.swift Termex/Core/Transfer/SFTP/IntegrityVerifier.swift TermexTests/Transfer/IntegrityVerifierLiveTests.swift
git commit -m "feat: SHA-256 integrity verification via server-side hash"
```

### Task 4.3: `OverwritePolicy` coordinator

**Files:**
- Create: `Termex/Core/Transfer/SFTP/OverwritePolicy.swift`
- Test: `TermexTests/Transfer/OverwritePolicyTests.swift`

- [ ] **Step 1: Tests**

```swift
import XCTest
@testable import Termex

@MainActor
final class OverwritePolicyTests: XCTestCase {
    func testOverwriteResolvesOnly() async {
        let p = OverwritePolicy()
        p.uiPresenter = { _ in .overwrite(applyToAll: false) }
        let r1 = await p.resolve(remotePath: "/a", batchSize: 3)
        XCTAssertEqual(r1, .overwrite)
        let r2 = await p.resolve(remotePath: "/b", batchSize: 3)
        XCTAssertEqual(r2, .overwrite)  // re-prompts because applyToAll was false
    }

    func testApplyToAllPersistsForBatch() async {
        let p = OverwritePolicy()
        p.uiPresenter = { _ in .overwrite(applyToAll: true) }
        _ = await p.resolve(remotePath: "/a", batchSize: 3)
        // Subsequent resolves in the same batch should not call the presenter.
        var calls = 0
        p.uiPresenter = { _ in calls += 1; return .cancel }
        _ = await p.resolve(remotePath: "/b", batchSize: 3)
        _ = await p.resolve(remotePath: "/c", batchSize: 3)
        XCTAssertEqual(calls, 0)
    }

    func testNewBatchResetsPolicy() async {
        let p = OverwritePolicy()
        p.uiPresenter = { _ in .overwrite(applyToAll: true) }
        _ = await p.resolve(remotePath: "/a", batchSize: 3)
        p.beginNewBatch()
        var calls = 0
        p.uiPresenter = { _ in calls += 1; return .cancel }
        _ = await p.resolve(remotePath: "/x", batchSize: 1)
        XCTAssertEqual(calls, 1)
    }
}
```

- [ ] **Step 2: Implement**

```swift
import Foundation

@MainActor
final class OverwritePolicy {
    enum Decision: Equatable { case overwrite, rename, cancel }
    enum UIDecision { case overwrite(applyToAll: Bool), rename(applyToAll: Bool), cancel }

    /// Set by the UI layer; given the path, returns the user's decision asynchronously.
    var uiPresenter: (String) async -> UIDecision = { _ in .cancel }

    private var stickyDecision: Decision?

    func beginNewBatch() {
        stickyDecision = nil
    }

    /// Asks the user (or returns the sticky decision) for what to do about an existing remote file.
    func resolve(remotePath: String, batchSize: Int) async -> Decision {
        if let sticky = stickyDecision { return sticky }
        let ui = await uiPresenter(remotePath)
        switch ui {
        case .overwrite(let all):
            if all && batchSize > 1 { stickyDecision = .overwrite }
            return .overwrite
        case .rename(let all):
            if all && batchSize > 1 { stickyDecision = .rename }
            return .rename
        case .cancel:
            return .cancel
        }
    }
}
```

- [ ] **Step 3: Run, commit**

Run: `source ../build-env.sh && xcodebuild test -project Termex.xcodeproj -scheme 'Termex (Dev)' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" -only-testing:TermexTests/OverwritePolicyTests`
Expected: PASS.

```bash
git add Termex/Core/Transfer/SFTP/OverwritePolicy.swift TermexTests/Transfer/OverwritePolicyTests.swift
git commit -m "feat: OverwritePolicy coordinator with applyToAll semantics"
```

### Task 4.4: `LivenessGuard` (macOS quit-confirm + iOS foreground-only)

**Files:**
- Create: `Termex/Core/Transfer/SFTP/LivenessGuard.swift`
- Test: `TermexTests/Transfer/LivenessGuardTests.swift`

- [ ] **Step 1: Tests**

```swift
import XCTest
@testable import Termex

@MainActor
final class LivenessGuardTests: XCTestCase {
    func testHasActiveTransfersDrivesQuitConfirm() {
        let g = LivenessGuard()
        g.activeTransferCount = 0
        XCTAssertFalse(g.shouldConfirmQuit())
        g.activeTransferCount = 2
        XCTAssertTrue(g.shouldConfirmQuit())
    }

    func testIOSBackgroundCancelsActive() {
        let g = LivenessGuard()
        var cancelled = false
        g.cancelAllActive = { cancelled = true }
        g.handleAppDidEnterBackground()
        XCTAssertTrue(cancelled)
    }
}
```

- [ ] **Step 2: Implement**

```swift
import Foundation
#if canImport(AppKit)
import AppKit
#endif

@MainActor
final class LivenessGuard {
    var activeTransferCount: Int = 0
    var cancelAllActive: () -> Void = {}

    func shouldConfirmQuit() -> Bool {
        return activeTransferCount > 0
    }

    /// Call from `applicationShouldTerminate(_:)` on macOS.
    /// Returns true if the app should terminate.
    func confirmAndTerminate() -> Bool {
        guard shouldConfirmQuit() else { return true }
        #if canImport(AppKit)
        let alert = NSAlert()
        alert.messageText = "A transfer is in progress."
        alert.informativeText = "Quitting will cancel the transfer. Continue?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        let res = alert.runModal()
        if res == .alertSecondButtonReturn {
            cancelAllActive()
            return true
        }
        return false
        #else
        return true
        #endif
    }

    /// Call from iOS `scenePhase == .background`.
    func handleAppDidEnterBackground() {
        cancelAllActive()
    }
}
```

- [ ] **Step 3: Wire into `applicationShouldTerminate` (macOS) and `scenePhase` (iOS)**

In `Termex/App/TermexApp.swift`, add an `NSApplicationDelegateAdaptor` (if not already present) implementing `applicationShouldTerminate(_:)` to consult the shared `LivenessGuard`. On iOS, observe `scenePhase` in the root `Scene` and forward `.background` to `handleAppDidEnterBackground`.

This is application wiring; copy the existing patterns from how diagnostics flush is handled at quit.

- [ ] **Step 4: Run, commit**

```bash
git add Termex/Core/Transfer/SFTP/LivenessGuard.swift Termex/App/TermexApp.swift TermexTests/Transfer/LivenessGuardTests.swift
git commit -m "feat: LivenessGuard for macOS quit-confirm and iOS background cancel"
```

### Task 4.5: `TransferEngine` per-server actor

**Files:**
- Create: `Termex/Core/Transfer/SFTP/TransferEngine.swift`
- Test: `TermexTests/Transfer/TransferEngineTests.swift`

- [ ] **Step 1: Define the engine API**

```swift
import Foundation
import SwiftData
import SSHCore

@MainActor
final class TransferEngine: ObservableObject {
    let serverID: String
    let host: SSHHost
    let auth: SSHAuth

    @Published private(set) var active: [TransferRecord] = []  // running + queued
    @Published private(set) var recent: [TransferRecord] = []  // most recent up to 50

    private let modelContext: ModelContext
    private let client: SSHClient
    private let overwritePolicy: OverwritePolicy
    private let livenessGuard: LivenessGuard
    private var sessionWrapper: SFTPSessionWrapper?
    private var workerTask: Task<Void, Never>?
    private var sftp: SFTPClient? { sessionWrapper.map { SFTPClient(session: $0.session) } }

    init(serverID: String,
         host: SSHHost,
         auth: SSHAuth,
         modelContext: ModelContext,
         client: SSHClient = .shared,
         overwritePolicy: OverwritePolicy = OverwritePolicy(),
         livenessGuard: LivenessGuard) {
        self.serverID = serverID
        self.host = host
        self.auth = auth
        self.modelContext = modelContext
        self.client = client
        self.overwritePolicy = overwritePolicy
        self.livenessGuard = livenessGuard
        livenessGuard.cancelAllActive = { [weak self] in self?.cancelAll() }
        reloadRecent()
    }

    func enqueueUpload(localFiles: [URL], to remoteDir: String) {
        overwritePolicy.beginNewBatch()
        let batch = localFiles.map { local in
            TransferRecord(serverID: serverID, kind: .upload,
                           localPath: local.path,
                           remotePath: remoteDir + "/" + local.lastPathComponent,
                           bytesTotal: (try? Int64(FileManager.default.attributesOfItem(atPath: local.path)[.size] as? UInt64 ?? 0)) ?? 0)
        }
        for r in batch { modelContext.insert(r); active.append(r) }
        try? modelContext.save()
        ensureWorker()
    }

    func enqueueDownload(remotePath: String, to localFinal: URL) {
        overwritePolicy.beginNewBatch()
        let r = TransferRecord(serverID: serverID, kind: .download,
                               localPath: localFinal.path,
                               remotePath: remotePath, bytesTotal: 0)
        modelContext.insert(r); active.append(r)
        try? modelContext.save()
        ensureWorker()
    }

    func cancel(recordID: UUID) {
        guard let i = active.firstIndex(where: { $0.id == recordID }) else { return }
        active[i].state = .cancelled
        active[i].failureReason = "userCancelled"
        active[i].finishedAt = .now
        try? modelContext.save()
        // The worker task observes record state on each iteration.
    }

    func cancelAll() {
        for r in active where r.state == .running || r.state == .queued {
            r.state = .cancelled
            r.failureReason = "userCancelled"
            r.finishedAt = .now
        }
        try? modelContext.save()
        livenessGuard.activeTransferCount = 0
    }

    private func ensureWorker() {
        if workerTask == nil || workerTask?.isCancelled == true {
            workerTask = Task { await self.runQueue() }
        }
    }

    private func runQueue() async {
        while let next = active.first(where: { $0.state == .queued }) {
            await runOne(record: next)
        }
        await sessionWrapper?.close()
        sessionWrapper = nil
        workerTask = nil
    }

    private func runOne(record r: TransferRecord) async {
        livenessGuard.activeTransferCount = active.filter { $0.state == .running || $0.state == .queued }.count
        do {
            if sessionWrapper == nil {
                sessionWrapper = try await client.openSFTP(on: host, auth: auth)
            }
            guard let sftp = sftp else { return }

            // Existence check + overwrite policy
            do {
                _ = try await sessionWrapper!.session.stat(r.remotePath)
                let decision = await overwritePolicy.resolve(
                    remotePath: r.remotePath,
                    batchSize: active.filter { $0.serverID == r.serverID && $0.kind == r.kind }.count
                )
                switch decision {
                case .overwrite: break
                case .rename: r.remotePath = renamedPath(r.remotePath)
                case .cancel:  r.state = .cancelled; r.finishedAt = .now; try? modelContext.save(); return
                }
            } catch let e as SFTPError where {
                if case .noSuchFile = e { return true }
                return false
            }(e) {
                // OK: nothing to overwrite.
            }

            r.state = .running
            try? modelContext.save()

            switch r.kind {
            case .upload:
                let url = URL(fileURLWithPath: r.localPath)
                let localHash = try await sftp.upload(local: url, remoteFinal: r.remotePath, progress: { p in
                    Task { @MainActor in r.bytesTransferred = Int64(p.bytesTransferred); r.bytesTotal = Int64(p.bytesTotal) }
                })
                r.sha256Local = localHash
                let verifier = IntegrityVerifier(client: client, host: host, auth: auth)
                let outcome = try await verifier.verify(remotePath: r.remotePath, expectedLocalHex: localHash)
                switch outcome {
                case .verified:
                    r.state = .completedVerified
                case .mismatch(let l, let remoteHex):
                    r.state = .failed
                    r.failureReason = "integrityMismatch"
                    r.sha256Remote = remoteHex
                case .toolUnavailable:
                    r.state = .completedUnverified
                }
                r.finishedAt = .now

            case .download:
                let url = URL(fileURLWithPath: r.localPath)
                let localHash = try await sftp.download(remote: r.remotePath, localFinal: url, progress: { p in
                    Task { @MainActor in r.bytesTransferred = Int64(p.bytesTransferred); r.bytesTotal = Int64(p.bytesTotal) }
                })
                r.sha256Local = localHash
                let verifier = IntegrityVerifier(client: client, host: host, auth: auth)
                let outcome = try await verifier.verify(remotePath: r.remotePath, expectedLocalHex: localHash)
                switch outcome {
                case .verified: r.state = .completedVerified
                case .mismatch(_, let remoteHex):
                    r.state = .failed
                    r.failureReason = "integrityMismatch"
                    r.sha256Remote = remoteHex
                case .toolUnavailable: r.state = .completedUnverified
                }
                r.finishedAt = .now
            }
            try? modelContext.save()
        } catch is CancellationError {
            r.state = .cancelled
            r.failureReason = "userCancelled"
            r.finishedAt = .now
            try? modelContext.save()
        } catch {
            r.state = .failed
            r.failureReason = "\(error)"
            r.finishedAt = .now
            try? modelContext.save()
        }
        moveToRecentIfFinal(r)
        livenessGuard.activeTransferCount = active.filter { $0.state == .running || $0.state == .queued }.count
    }

    private func moveToRecentIfFinal(_ r: TransferRecord) {
        if r.state != .queued && r.state != .running {
            active.removeAll { $0.id == r.id }
            recent.insert(r, at: 0)
            if recent.count > 50 { recent.removeLast() }
        }
    }

    private func reloadRecent() {
        let descriptor = FetchDescriptor<TransferRecord>(
            predicate: #Predicate { $0.serverID == serverID }
        )
        if let all = try? modelContext.fetch(descriptor) {
            recent = all.filter { $0.state != .queued && $0.state != .running }.sorted { ($0.finishedAt ?? .now) > ($1.finishedAt ?? .now) }
            if recent.count > 50 { recent = Array(recent.prefix(50)) }
        }
    }

    private func renamedPath(_ original: String) -> String {
        // /a/b/foo.tar.gz → /a/b/foo (1).tar.gz
        let url = URL(fileURLWithPath: original)
        let base = url.deletingPathExtension().lastPathComponent
        let parent = url.deletingLastPathComponent().path
        let allExt = url.pathExtension
        for n in 1..<999 {
            let candidate = "\(parent)/\(base) (\(n))\(allExt.isEmpty ? "" : ".\(allExt)")"
            if !active.contains(where: { $0.remotePath == candidate }) { return candidate }
        }
        return original + ".\(UUID().uuidString.prefix(6))"
    }
}
```

> The `catch let e as SFTPError where { ... }(e)` pattern in step 1 is awkward Swift; rewrite as a labelled function. The intent: only treat `noSuchFile` as "OK to proceed without prompting"; all other stat errors fall through to the outer catch.

- [ ] **Step 2: Clean the awkward catch**

Replace the `do { _ = try await session.stat(...) ... } catch let e as SFTPError where ...` block with:

```swift
let exists: Bool
do {
    _ = try await sessionWrapper!.session.stat(r.remotePath)
    exists = true
} catch SFTPError.noSuchFile {
    exists = false
} catch {
    throw error
}
if exists {
    let decision = await overwritePolicy.resolve(remotePath: r.remotePath, batchSize: ...)
    switch decision {
    case .overwrite: break
    case .rename: r.remotePath = renamedPath(r.remotePath)
    case .cancel: r.state = .cancelled; r.finishedAt = .now; try? modelContext.save(); return
    }
}
```

- [ ] **Step 3: Test the engine state machine with mocked SFTP**

This requires the `TransferEngine` to be testable without a real SFTP. Add an injection seam: a protocol `TransferBackend` with `upload`/`download`/`stat`/`verify`, default impl backed by `SFTPClient` + `IntegrityVerifier`, mocked in tests.

Refactor `runOne` to call methods on `TransferBackend` instead of constructing `SFTPClient` and `IntegrityVerifier` directly. The default backend opens/closes the SFTP session as it does today; the mock implements the protocol with controllable async returns.

```swift
protocol TransferBackend {
    func uploadFile(local: URL, remoteFinal: String, progress: @Sendable (UInt64, UInt64) -> Void) async throws -> String
    func downloadFile(remote: String, localFinal: URL, progress: @Sendable (UInt64, UInt64) -> Void) async throws -> String
    func remoteExists(_ path: String) async throws -> Bool
    func verify(remotePath: String, expectedLocalHex: String) async throws -> IntegrityVerifier.Outcome
    func close() async
}
```

The unit test then mocks `TransferBackend` and asserts state transitions:
- enqueue → state .queued → .running → .completedVerified.
- backend throws → state .failed with reason.
- cancel before run → .cancelled.
- pre-existing remote → overwrite resolve called once.

Write the tests; they're verbose but mechanical.

- [ ] **Step 4: Run, commit**

```bash
git add Termex/Core/Transfer/SFTP/TransferEngine.swift TermexTests/Transfer/TransferEngineTests.swift
git commit -m "feat: TransferEngine per-server actor with state machine"
```

### Task 4.6: Engine factory keyed by server

**Files:**
- Create: `Termex/Core/Transfer/SFTP/TransferEngineRegistry.swift`

- [ ] **Step 1: Implement**

```swift
import Foundation
import SwiftData
import SSHCore

@MainActor
final class TransferEngineRegistry: ObservableObject {
    static let shared = TransferEngineRegistry()

    private var engines: [String: TransferEngine] = [:]
    let livenessGuard = LivenessGuard()

    func engine(forServerID id: String, host: SSHHost, auth: SSHAuth, modelContext: ModelContext) -> TransferEngine {
        if let e = engines[id] { return e }
        let e = TransferEngine(serverID: id, host: host, auth: auth, modelContext: modelContext, livenessGuard: livenessGuard)
        engines[id] = e
        return e
    }

    var activeAcrossAllServers: [TransferRecord] { engines.values.flatMap { $0.active } }
    var totalActiveCount: Int { activeAcrossAllServers.count }
}
```

- [ ] **Step 2: Commit**

```bash
git add Termex/Core/Transfer/SFTP/TransferEngineRegistry.swift
git commit -m "feat: TransferEngineRegistry — one engine per server"
```

---

## Phase 5: UI

Goal: the `+`/`↓` buttons in the terminal chrome, the cwd indicator, the toolbar progress pill, the Transfers sheet, the warning sheet, the overwrite sheet, and the 2 pt terminal progress strip. Plus wiring the shell-integration installer's actual install closure to the new `executeCommand`.

### Task 5.1: Cwd indicator + `+`/`↓` buttons in terminal chrome

**Files:**
- Modify: `Termex/Features/Terminal/TerminalScreen.swift` (or `TerminalSessionComponents.swift` — wherever the terminal chrome view lives)
- Create: `Termex/Features/Transfers/UploadPickerCoordinator.swift`
- Create: `Termex/Features/Transfers/DownloadCoordinator.swift`

- [ ] **Step 1: Implement `UploadPickerCoordinator`**

```swift
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class UploadPickerCoordinator {
    let engine: TransferEngine
    let resolveCWD: () -> String  // returns current OSC 7 cwd or `~/`

    init(engine: TransferEngine, resolveCWD: @escaping () -> String) {
        self.engine = engine
        self.resolveCWD = resolveCWD
    }

    func presentPicker(showWarningIfLarge: (URL) -> Bool, didPick: ([URL]) -> Void) {
        // Implementation uses NSOpenPanel on macOS, .fileImporter on iOS.
        // For brevity, this is the SwiftUI .fileImporter version; on macOS use a UIViewController-free wrapper.
    }

    func enqueue(_ urls: [URL]) {
        let dir = resolveCWD()
        engine.enqueueUpload(localFiles: urls, to: dir)
    }
}
```

In the SwiftUI view that owns the terminal chrome, attach `.fileImporter(...)` for the upload button and use `NSOpenPanel` on macOS via a small wrapper.

- [ ] **Step 2: Implement `DownloadCoordinator`**

```swift
import SwiftUI

@MainActor
final class DownloadCoordinator {
    let engine: TransferEngine
    let resolveCWD: () -> String

    init(engine: TransferEngine, resolveCWD: @escaping () -> String) {
        self.engine = engine
        self.resolveCWD = resolveCWD
    }

    func startFromSelection(_ selection: String?, defaultLocalDir: URL) {
        let path: String
        if let sel = selection?.trimmingCharacters(in: .whitespacesAndNewlines), !sel.isEmpty {
            path = sel.hasPrefix("/") ? sel : (resolveCWD() + "/" + sel)
        } else {
            // present a one-field sheet — caller provides this UI
            return
        }
        let local = defaultLocalDir.appendingPathComponent((path as NSString).lastPathComponent)
        engine.enqueueDownload(remotePath: path, to: local)
    }
}
```

- [ ] **Step 3: Add the chrome view**

Add a `TerminalTransferChrome` SwiftUI view inside `Termex/Features/Transfers/`:

```swift
import SwiftUI
import TerminalKit

struct TerminalTransferChrome: View {
    @ObservedObject var engine: TransferEngine
    let remoteCWD: String?
    let onPlus: () -> Void
    let onDownload: () -> Void
    let onCWDInfoTap: () -> Void  // opens shell-integration sheet

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                Text(remoteCWD ?? "~/")
                    .font(.system(.caption, design: .monospaced))
                if remoteCWD == nil {
                    Button(action: onCWDInfoTap) {
                        Image(systemName: "info.circle")
                    }.buttonStyle(.borderless)
                }
                Spacer()
                Button(action: onPlus) { Image(systemName: "arrow.up.doc") }
                    .buttonStyle(.bordered)
                Button(action: onDownload) { Image(systemName: "arrow.down.doc") }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(.controlBackgroundColor).opacity(0.7))

            // 2pt progress strip
            if engine.active.contains(where: { $0.state == .running }) {
                ProgressView(value: aggregateProgress(), total: 1.0)
                    .progressViewStyle(.linear)
                    .frame(height: 2)
                    .tint(.green)
            }
        }
    }

    private func aggregateProgress() -> Double {
        let running = engine.active.filter { $0.state == .running }
        let total = running.reduce(0) { $0 + Double($1.bytesTotal) }
        let done  = running.reduce(0) { $0 + Double($1.bytesTransferred) }
        return total > 0 ? done / total : 0
    }
}
```

- [ ] **Step 4: Wire it into `TerminalScreen.swift`**

Find the existing terminal chrome layout in `TerminalScreen.swift`. Add `TerminalTransferChrome` immediately above the input/status bar. Pull `engine` from `TransferEngineRegistry.shared.engine(forServerID:...)` keyed by the current session's server. Pull `remoteCWD` from the `TerminalController` (Task 1.2).

Do **not** add transfer logic in `TerminalSessionViewModel`. The chrome view talks to the registry directly and reads `controller.remoteCWD`.

- [ ] **Step 5: Manual smoke test on macOS**

Build and run; SSH into `termex-debian-user1`. Verify:
- Cwd indicator shows `~/` (no OSC 7 yet) with the info icon.
- `+` opens a file picker.
- After picking, the transfer appears in the engine; the 2 pt strip animates.
- Once the OSC 7 snippet has been installed (later phase, Task 5.4), the cwd updates.

- [ ] **Step 6: Commit**

```bash
git add Termex/Features/Transfers/UploadPickerCoordinator.swift Termex/Features/Transfers/DownloadCoordinator.swift Termex/Features/Transfers/TerminalTransferChrome.swift Termex/Features/Terminal/TerminalScreen.swift
git commit -m "feat(ui): terminal chrome with cwd indicator and +/↓ buttons"
```

### Task 5.2: Toolbar transfer pill

**Files:**
- Create: `Termex/Features/Transfers/TransferToolbarBadge.swift`
- Modify: `Termex/Features/Servers/RootView.swift` (or wherever the main toolbar is built) to insert the badge.

- [ ] **Step 1: Implement the pill**

```swift
import SwiftUI

struct TransferToolbarBadge: View {
    @ObservedObject var registry: TransferEngineRegistry

    var body: some View {
        let active = registry.activeAcrossAllServers.filter { $0.state == .running }
        if active.isEmpty {
            EmptyView()
        } else if active.count == 1 {
            singleProgressPill(record: active[0])
        } else {
            aggregatePill(records: active)
        }
    }

    private func singleProgressPill(record: TransferRecord) -> some View {
        let pct = record.bytesTotal == 0 ? 0 : Double(record.bytesTransferred) / Double(record.bytesTotal)
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.2))
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 8).fill(Color.green).frame(width: geo.size.width * pct)
            }
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                Text("\(Int(pct * 100))%")
            }.padding(.horizontal, 8)
        }.frame(width: 110, height: 24)
    }

    private func aggregatePill(records: [TransferRecord]) -> some View {
        let total = records.reduce(0) { $0 + Double($1.bytesTotal) }
        let done  = records.reduce(0) { $0 + Double($1.bytesTransferred) }
        let pct = total > 0 ? done / total : 0
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.2))
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 8).fill(Color.green).frame(width: geo.size.width * pct)
            }
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                Text("\(records.count)")
            }.padding(.horizontal, 8)
        }.frame(width: 80, height: 24)
    }
}
```

- [ ] **Step 2: Wire into the existing toolbar**

In `RootView.swift`, find the toolbar configuration and add `TransferToolbarBadge(registry: .shared).onTapGesture { showTransfersSheet = true }`.

- [ ] **Step 3: Commit**

```bash
git add Termex/Features/Transfers/TransferToolbarBadge.swift Termex/Features/Servers/RootView.swift
git commit -m "feat(ui): toolbar transfer pill with progress"
```

### Task 5.3: Transfers sheet + row view + sheets (overwrite, warning)

**Files:**
- Create: `Termex/Features/Transfers/TransfersSheet.swift`
- Create: `Termex/Features/Transfers/TransferRowView.swift`
- Create: `Termex/Features/Transfers/OverwriteSheet.swift`
- Create: `Termex/Features/Transfers/PreTransferWarningSheet.swift`

- [ ] **Step 1: `TransferRowView`**

```swift
import SwiftUI

struct TransferRowView: View {
    @ObservedObject var registry: TransferEngineRegistry
    let record: TransferRecord
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onReveal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: record.kind == .upload ? "arrow.up" : "arrow.down")
                Text((record.localPath as NSString).lastPathComponent).lineLimit(1)
                Spacer()
                trailing()
            }
            Text("\(record.serverID) → \(record.remotePath)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if record.state == .running {
                ProgressView(value: Double(record.bytesTransferred), total: max(1, Double(record.bytesTotal)))
                Button("Cancel", action: onCancel).buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder
    private func trailing() -> some View {
        switch record.state {
        case .running: Text("\(Int(percent() * 100))%")
        case .completedVerified: Label("verified", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .completedUnverified: Label("unverified", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        case .failed: HStack { Text(record.failureReason ?? "failed").foregroundStyle(.red); Button("Retry", action: onRetry) }
        case .cancelled: HStack { Text("cancelled"); Button("Retry", action: onRetry) }
        case .queued: Text("queued").foregroundStyle(.secondary)
        }
    }

    private func percent() -> Double {
        record.bytesTotal == 0 ? 0 : Double(record.bytesTransferred) / Double(record.bytesTotal)
    }
}
```

- [ ] **Step 2: `TransfersSheet`**

```swift
import SwiftUI

struct TransfersSheet: View {
    @ObservedObject var registry: TransferEngineRegistry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Active") {
                    ForEach(registry.activeAcrossAllServers, id: \.id) { r in
                        TransferRowView(registry: registry, record: r,
                                        onCancel: { /* call engine.cancel */ },
                                        onRetry: {},
                                        onReveal: {})
                    }
                }
                Section("Recent") {
                    let recent = registry.engineList.flatMap { $0.recent }
                    ForEach(recent.prefix(50), id: \.id) { r in
                        TransferRowView(registry: registry, record: r,
                                        onCancel: {},
                                        onRetry: { /* re-enqueue */ },
                                        onReveal: { revealInFinder(URL(fileURLWithPath: r.localPath)) })
                    }
                }
            }
            .navigationTitle("Transfers")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
```

> Add a `var engineList: [TransferEngine]` accessor on `TransferEngineRegistry`.

- [ ] **Step 3: `OverwriteSheet` and `PreTransferWarningSheet`**

```swift
import SwiftUI

struct OverwriteSheet: View {
    let path: String
    let batchSize: Int
    let onResolve: (OverwritePolicy.UIDecision) -> Void

    @State private var applyAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("File already exists").font(.title3.weight(.semibold))
            Text(path).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            if batchSize > 1 {
                Toggle("Apply to all \(batchSize) remaining files", isOn: $applyAll)
            }
            HStack {
                Button("Cancel") { onResolve(.cancel) }
                Spacer()
                Button("Rename") { onResolve(.rename(applyToAll: applyAll)) }
                Button("Overwrite") { onResolve(.overwrite(applyToAll: applyAll)) }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(minWidth: 420)
    }
}

struct PreTransferWarningSheet: View {
    let fileName: String
    let bytesTotal: Int64
    let serverID: String
    let onProceed: (_ dontShowAgain: Bool) -> Void
    let onCancel: () -> Void
    @State private var dontShowAgain = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Large transfer").font(.title3.weight(.semibold))
            Text("Uploading \(fileName) (\(byteCountFormatted(bytesTotal))) to \(serverID).")
            Text("Keep Termex open until it finishes. Transfers cannot resume — backgrounding (iOS) or quitting (macOS) will cancel them.")
                .foregroundStyle(.secondary)
            Toggle("Don't show this again", isOn: $dontShowAgain)
            HStack {
                Button("Cancel", action: onCancel)
                Spacer()
                Button("Upload") { onProceed(dontShowAgain) }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(minWidth: 420)
    }

    private func byteCountFormatted(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}
```

- [ ] **Step 4: Wire `OverwritePolicy.uiPresenter` to present the sheet**

In whatever view owns the `TransferEngineRegistry` (e.g., `RootView` or a `@StateObject` at app root), add:

```swift
.sheet(item: $overwritePrompt) { prompt in
    OverwriteSheet(path: prompt.path, batchSize: prompt.batchSize, onResolve: prompt.resolve)
}
```

And set `engine.overwritePolicy.uiPresenter = { path in ... await ... }` to publish into `overwritePrompt` and await the user's tap.

- [ ] **Step 5: Wire warning sheet (≥ 50 MiB) into `UploadPickerCoordinator.enqueue`**

Before calling `engine.enqueueUpload`, check sizes; if any file ≥ 50 MiB and `UserDefaults.standard.bool(forKey: "TermexHideLargeTransferWarning") == false`, present `PreTransferWarningSheet`.

- [ ] **Step 6: Commit**

```bash
git add Termex/Features/Transfers/
git commit -m "feat(ui): Transfers sheet, overwrite sheet, warning sheet"
```

### Task 5.4: Wire shell-integration auto-install to `executeCommand`

**Files:**
- Modify: `Termex/Features/Transfers/ShellIntegrationOfferSheet.swift`
- Create: `Termex/Features/Transfers/ShellIntegrationInstaller.swift`

- [ ] **Step 1: Implement the installer**

```swift
import Foundation
import SSHCore
import TerminalKit

struct ShellIntegrationInstaller {
    let client: SSHClient
    let host: SSHHost
    let auth: SSHAuth

    func installIdempotent(rcPath: String, snippet: String) async throws {
        let escapedRC = "'" + rcPath.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        // Idempotent: only append if marker absent.
        let cmd = """
        set -e
        TARGET=\(escapedRC)
        TARGET_EXPANDED=$(eval echo $TARGET)
        mkdir -p "$(dirname "$TARGET_EXPANDED")"
        if grep -q '\(ShellIntegrationSnippet.marker)' "$TARGET_EXPANDED" 2>/dev/null; then
          echo "termex: marker already present, no changes"
          exit 0
        fi
        printf '\\n%s\\n' \(shellEscape(snippet)) >> "$TARGET_EXPANDED"
        echo "termex: snippet appended"
        """
        let result = try await client.executeCommand(cmd, on: host, auth: auth)
        if result.exitStatus != 0 {
            throw NSError(domain: "Termex.ShellIntegration", code: Int(result.exitStatus),
                          userInfo: [NSLocalizedDescriptionKey: String(data: result.stderr, encoding: .utf8) ?? "install failed"])
        }
    }

    private func shellEscape(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
```

- [ ] **Step 2: Connect the sheet's `onInstall` closure**

Where the sheet is presented, pass:

```swift
ShellIntegrationOfferSheet(
    detectedShell: detectedShell,
    onInstall: { target, snippet in
        do {
            try await ShellIntegrationInstaller(client: .shared, host: host, auth: auth)
                .installIdempotent(rcPath: target.rawValue, snippet: snippet)
            return .success(())
        } catch {
            return .failure(error)
        }
    },
    onCopy: { Pasteboard.set($0) },
    onDismiss: { offerState.dismiss(forServerID: serverID) },
    onSnooze: {} // do nothing — show again next session
)
```

- [ ] **Step 3: Live test against debian**

Add `TermexTests/Transfer/ShellIntegrationLiveTests.swift`:

```swift
func testInstallIdempotent() async throws {
    try TermexTestVMs.requireReachable(.debian)
    let vm = TermexTestVM.debian
    let creds = vm.passwordCredentials
    let client = SSHClient()
    await client.setHostKeyValidator(AcceptAllHostKeyValidator())
    addTeardownBlock { try? await client.shutdown() }
    let host = SSHHost(hostname: vm.hostname, port: vm.port, username: creds.user)

    let installer = ShellIntegrationInstaller(client: client, host: host, auth: .password(creds.password))
    try await installer.installIdempotent(rcPath: "~/.zshrc", snippet: ShellIntegrationSnippet.zsh)
    try await installer.installIdempotent(rcPath: "~/.zshrc", snippet: ShellIntegrationSnippet.zsh)  // second run no-op

    // Verify marker present exactly once.
    let result = try await client.executeCommand("grep -c '\(ShellIntegrationSnippet.marker)' ~/.zshrc", on: host, auth: .password(creds.password))
    XCTAssertEqual(String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), "1")

    // Cleanup: remove the snippet for repeatable test runs.
    _ = try await client.executeCommand("sed -i.bak '/\(ShellIntegrationSnippet.marker)/,+1d' ~/.zshrc", on: host, auth: .password(creds.password))
}
```

- [ ] **Step 4: Run, commit**

Run: `source ../build-env.sh && xcodebuild test -project Termex.xcodeproj -scheme 'Termex (Dev)' -derivedDataPath "$XCODE_DERIVED_DATA_PATH" -clonedSourcePackagesDirPath "$SWIFTPM_SHARED_CACHE" -only-testing:TermexTests/ShellIntegrationLiveTests`
Expected: PASS.

```bash
git add Termex/Features/Transfers/ShellIntegrationInstaller.swift Termex/Features/Transfers/ShellIntegrationOfferSheet.swift TermexTests/Transfer/ShellIntegrationLiveTests.swift
git commit -m "feat: idempotent OSC 7 shell-integration auto-install"
```

---

## Phase 6: End-to-end live verification + release-proof integration

### Task 6.1: Full-matrix live test

**Files:**
- Modify: `scripts/run_full_feature_gate.sh`
- Create: `Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPMatrixLiveTests.swift`

- [ ] **Step 1: Add the matrix test**

```swift
final class SFTPMatrixLiveTests: XCTestCase {
    func testRoundTripAllVMs() async throws {
        for vm in TermexTestVM.allCases {
            try TermexTestVMs.requireReachable(vm)
            try await runRoundTrip(vm, sizeMiB: 16)
        }
    }
    private func runRoundTrip(_ vm: TermexTestVM, sizeMiB: Int) async throws { /* same as Task 3.5 */ }
}
```

- [ ] **Step 2: Add SFTP step to feature gate**

In `scripts/run_full_feature_gate.sh`, after the existing live-VM section, add:

```bash
echo "==> SFTP live matrix"
swift test --package-path Packages/SSHCore --filter "SFTPMatrixLiveTests|SFTPClientLiveTests|SFTPLiveSmokeTests" \
  | tee "$ARTIFACTS_DIR/sftp-live.log"

echo "==> SFTP throughput summary"
grep -E "Test Case|elapsed" "$ARTIFACTS_DIR/sftp-live.log" \
  > "$ARTIFACTS_DIR/sftp-throughput.txt" || true
```

- [ ] **Step 3: Run the gate end-to-end**

Run: `scripts/run_full_feature_gate.sh`
Expected: green; `artifacts/sftp-live.log` and `artifacts/sftp-throughput.txt` produced.

- [ ] **Step 4: Commit**

```bash
git add scripts/run_full_feature_gate.sh Packages/SSHCore/Tests/SSHCoreTests/SFTP/SFTPMatrixLiveTests.swift
git commit -m "ci: SFTP step in run_full_feature_gate"
```

### Task 6.2: User documentation

**Files:**
- Create: `docs/file-transfer.md`
- Modify: `DESIGN.md` (note new boundaries) and `improvement.md` (mark the `TerminalSessionViewModel` non-growth)

- [ ] **Step 1: Write `docs/file-transfer.md`**

Cover, in this order:
1. The `+` and `↓` buttons; what they do; how the cwd is detected.
2. How to install/uninstall shell integration (per server).
3. Historical note: the original no-resume promise was superseded by resumable transfer progress after post-v2 review. See `docs/file-transfer.md`.
4. The `.termex-tmp-…` cleanup rule — what it is, when it is left behind, how to clean up by hand.
5. SHA-256 verification: what `verified`, `unverified`, and `integrity mismatch` mean.
6. Out of scope: directory transfer (use `tar` workaround), drag-drop, chmod, browser drawer.

- [ ] **Step 2: Add a note in `DESIGN.md`**

```markdown
## File transfer subsystem

- Wire protocol lives in `Packages/SSHCore/Sources/SSHCore/SFTP/`.
- Engine lives in `Termex/Core/Transfer/SFTP/` and is per-server.
- Presentation lives in `Termex/Features/Transfers/`.
- `TerminalSessionViewModel` exposes `remoteCWD` and forwards button taps but contains **no transfer logic**.
```

- [ ] **Step 3: Add tmux note**

In whatever doc explains tmux integration, add:

> If you use tmux, set `set-option -g allow-passthrough on` so OSC 7 cwd updates propagate from your shell through tmux to Termex.

- [ ] **Step 4: Commit**

```bash
git add docs/file-transfer.md DESIGN.md
git commit -m "docs: SFTP file transfer user guide and architecture note"
```

### Task 6.3: Marketing screenshot

**Files:**
- Modify: `TermexUITests/MarketingScreenshotTests.swift`

- [ ] **Step 1: Add a screenshot test that opens the Transfers sheet with seeded data**

Mirror the existing screenshot tests in this file. Seed the SwiftData store with three `TransferRecord` rows (one running, one verified, one failed) before tapping the toolbar pill.

- [ ] **Step 2: Run the screenshot lane and inspect output**

Run the existing screenshot script (whatever the project uses; check `scripts/`).

- [ ] **Step 3: Commit**

```bash
git add TermexUITests/MarketingScreenshotTests.swift
git commit -m "test(ui): marketing screenshot for Transfers sheet"
```

---

## Historical Self-review Checklist

- This checklist is historical. Current post-v2 risks and fixes live under `docs/reviews/post-v2-risk-review/`.
- [ ] All four VMs (debian/fedora/alma/opensuse) run the SFTP matrix test green.
- [ ] Sizes 0, 1 MiB, 16 MiB, 100 MiB upload + download + SHA-256 match against debian + fedora.
- [ ] Cancel mid-upload leaves no destination file; tmp file may exist with `.termex-tmp-` prefix only.
- [ ] Permission-denied upload (e.g. user1 → /etc) returns clean error; no orphan tmp.
- [ ] Filenames containing space, single-quote, double-quote, UTF-8, and leading dot all round-trip.
- [ ] OSC 7 cwd updates after installing the snippet; `+` upload lands in cwd.
- [ ] OSC 7 install is idempotent: running install twice produces exactly one marker.
- [ ] macOS quit-while-running shows the confirm sheet; cancelling Quit keeps transfer alive; Quit Anyway cancels and exits.
- [ ] iOS background-during-transfer cancels with a clean `.termex-tmp-` cleanup; no orphan on the server.
- [ ] App relaunch after a `running` transfer was terminated: state is `failed/appTerminated` in the Transfers sheet.
- [ ] Toolbar pill renders progress; 2 pt strip in terminal chrome animates and disappears.
- [ ] Overwrite "apply to all" persists for the current batch only.
- [ ] `TerminalSessionViewModel.swift` line count grew by ≤ 30 lines (sanity check against transfer-logic creep).
- [ ] `docs/file-transfer.md` covers all six required sections.
- [ ] Release-proof artifact contains the SFTP throughput summary.

---

## Execution Handoff

Plan complete and saved to `docs/superpowers/plans/2026-04-28-sftp-file-transfer.md`. Two execution options:

**1. Subagent-Driven (recommended)** — I dispatch a fresh subagent per task, review between tasks, fast iteration.

**2. Inline Execution** — Execute tasks in this session using executing-plans, batch execution with checkpoints.

**Which approach?**
