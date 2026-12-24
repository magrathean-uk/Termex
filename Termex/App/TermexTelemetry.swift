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

    /// Call each time the app comes to the foreground, the first time after launch included: counts the day's `active`
    /// and sends a due batch. `start` does neither.
    @MainActor
    static func sceneBecameActive() {
        UsageTelemetry.shared?.sceneBecameActive()
    }

    // MARK: Usage events (catalogue: stats-collector/catalogue.yaml)
    // The package drops a text value that is not one short token (`A-Z a-z 0-9 < > + _ -`, at most 32 characters)
    // without a word, so every value is built here, where TermexTelemetryTests checks it.

    /// The setup once a day: how many servers (bucketed) and the auth mix. Never names, hosts, users or keys.
    @MainActor
    static func recordSetup(authModes: [String]) {
        UsageTelemetry.daily("servers", setupData(authModes: authModes))
    }

    static func setupData(authModes: [String]) -> [String: UsageValue] {
        let modes = Set(authModes.compactMap { mode -> String? in
            switch mode {
            case "password": "password"
            case "key": "key"
            default: nil
            }
        })
        var data: [String: UsageValue] = ["count": .string(UsageReporter.sizeBucket(authModes.count))]
        if modes.count == 1, let only = modes.first { data["auth"] = .string(only) } else if modes.count > 1 { data["auth"] = "mixed" }
        return data
    }

    enum Feature: String, CaseIterable {
        case sftp, tmux, snippets
        case portForward = "port_forward"

        var data: [String: UsageValue] { ["name": .string(rawValue)] }
    }

    @MainActor
    static func feature(_ feature: Feature) {
        guard !AppModeManager.isDemoModeEnabled() else { return }
        UsageTelemetry.event("feature", feature.data)
    }

    @MainActor
    static func connection(ok: Bool) {
        UsageTelemetry.event("connection", connectionData(ok: ok))
    }

    static func connectionData(ok: Bool) -> [String: UsageValue] {
        ["result": ok ? "ok" : "failed"]
    }

    static let connectionFailed = "connection_failed"

    /// One failed connection, counted per day.
    @MainActor
    static func connectionError() {
        UsageTelemetry.count(.error, connectionFailed)
    }

    /// Session length, bucketed.
    @MainActor
    static func session(lasted seconds: TimeInterval) {
        UsageTelemetry.event("session", sessionData(lasted: seconds))
    }

    static func sessionData(lasted seconds: TimeInterval) -> [String: UsageValue] {
        let length = switch seconds {
        case ..<60: "<1m"
        case ..<600: "1-10m"
        case ..<3600: "10-60m"
        default: ">1h"
        }
        return ["length": .string(length)]
    }
}
