import Foundation
import MagratheanStats

/// Termex's anonymous usage statistics (magrathean-stats). Always on and anonymous; the only gate is Magrathean's
/// remote kill switch (G, 17 December 2026). There is no in-app setting.
/// Termex sends no crash reports: crashes stay in the on-device
/// MetricKit store (`CrashDiagnosticsStore`) and leave only in a diagnostics bundle the person shares.
enum TermexTelemetry {
    /// The Umami website for `termex` on data.magrathean.uk.
    static let websiteID = "af26ab77-f6fe-433d-99db-a2873dcf4c0e"

    /// Development builds and test runs send nothing: they would distort the small numbers. Without a
    /// start, every other call here does nothing.
    @MainActor
    static func start() {
        #if !DEBUG
        UsageTelemetry.start(.init(
            app: "termex",
            usage: .init(app: "termex", appName: "Termex", websiteID: websiteID)))
        #endif
    }

    /// Call when the app comes to the foreground: counts the day's `active` and sends a due batch.
    @MainActor
    static func sceneBecameActive() {
        UsageTelemetry.shared?.sceneBecameActive()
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
        UsageTelemetry.daily("servers", data)
    }

    /// `sftp`, `tmux`, `port_forward` or `snippets`.
    @MainActor
    static func feature(_ name: String) {
        guard !AppModeManager.isDemoModeEnabled() else { return }
        UsageTelemetry.event("feature", ["name": .string(name)])
    }

    @MainActor
    static func connection(ok: Bool) {
        UsageTelemetry.event("connection", ["result": ok ? "ok" : "failed"])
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
        UsageTelemetry.event("session", ["length": .string(length)])
    }
}
