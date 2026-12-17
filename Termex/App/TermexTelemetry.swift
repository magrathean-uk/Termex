import Foundation
import MagratheanTelemetry

/// Termex's crash reports and usage statistics (magrathean-telemetry). Nothing is sent unless "Share anonymous
/// usage and crash data" is on in Settings and the remote kill switch allows it.
enum TermexTelemetry {
    /// GlitchTip project `termex` on crash.magrathean.uk. A DSN is a public client key: it only lets the app submit.
    static let crashDSN = "https://cd19e25cf606486880fe006d3a8f71a4@crash.magrathean.uk/2"

    /// The Umami website for `termex` on data.magrathean.uk.
    static let websiteID = "af26ab77-f6fe-433d-99db-a2873dcf4c0e"

    @MainActor
    static func start() {
        removeRetiredCrashStore()
        Telemetry.start(.init(
            app: "termex", crashDSN: crashDSN,
            usage: .init(app: "termex", appName: "Termex", websiteID: websiteID)))
    }

    /// Call when the app comes to the foreground: counts the day's `active` and sends a due batch.
    @MainActor
    static func sceneBecameActive() {
        Telemetry.shared?.sceneBecameActive()
    }

    // MARK: Usage events (catalogue: stats-collector/catalogue.yaml)

    /// The setup once a day: how many servers (bucketed) and the auth mix. Never names, hosts, users or keys.
    @MainActor
    static func recordSetup(authModes: [String]) {
        let modes = Set(authModes.compactMap { mode -> String? in
            switch mode {
            case "password": "password"
            case "key": "key"
            default: nil
            }
        })
        var data: [String: UsageValue] = ["count": .string(UsageReporter.sizeBucket(authModes.count))]
        if modes.count == 1, let only = modes.first { data["auth"] = .string(only) } else if modes.count > 1 { data["auth"] = "mixed" }
        Telemetry.daily("servers", data)
    }

    /// `sftp`, `tmux`, `port_forward` or `snippets`.
    @MainActor
    static func feature(_ name: String) {
        guard !AppModeManager.isDemoModeEnabled() else { return }
        Telemetry.event("feature", ["name": .string(name)])
    }

    @MainActor
    static func connection(ok: Bool) {
        Telemetry.event("connection", ["result": ok ? "ok" : "failed"])
    }

    /// Session length, bucketed.
    @MainActor
    static func session(lasted seconds: TimeInterval) {
        let length = switch seconds {
        case ..<60: "<1m"
        case ..<600: "1-10m"
        case ..<3600: "10-60m"
        default: ">1h"
        }
        Telemetry.event("session", ["length": .string(length)])
    }

    /// Before the crash backend, development builds kept MetricKit payloads in Application Support. Nothing reads
    /// them any more, so they are deleted once.
    private static func removeRetiredCrashStore() {
        let flag = "magrathean.telemetry.retiredCrashStoreRemoved"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: support.appendingPathComponent("CrashDiagnostics", isDirectory: true))
        }
        UserDefaults.standard.removeObject(forKey: "termex.crashDiagnostics")
        UserDefaults.standard.set(true, forKey: flag)
    }
}
