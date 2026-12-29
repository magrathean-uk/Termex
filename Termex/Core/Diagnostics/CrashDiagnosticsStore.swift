import Foundation
import MetricKit
import os

/// On-device MetricKit subscriber for crashes, hangs and memory terminations.
/// The payloads stay on the device unless the user shares the diagnostics
/// bundle; no crash service receives them. Payloads are delivered by the
/// OS at most ~once/24h on a later launch — this is for field triage via the
/// shared diagnostics bundle, not live debugging.
final class CrashDiagnosticsStore: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CrashDiagnosticsStore()

    private static let storageKey = "termex.crashDiagnostics"
    private static let maxPayloads = 20
    private let queue = DispatchQueue(label: "com.magrathean.Termex.CrashDiagnosticsStore", qos: .utility)
    private let logger = Logger(subsystem: "com.magrathean.Termex", category: "CrashDiagnostics")

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
    }

    func start() {
        MXMetricManager.shared.add(self)
    }

    /// The most recent diagnostic payloads as JSON, not redacted. The diagnostics
    /// archive redacts them when it takes them in.
    func storedPayloadJSON() -> [Data] {
        queue.sync {
            (self.defaults.array(forKey: Self.storageKey) as? [Data]) ?? []
        }
    }

    func clear() {
        queue.sync {
            self.defaults.removeObject(forKey: Self.storageKey)
        }
    }

    // MARK: - MXMetricManagerSubscriber

    func didReceive(_ payloads: [MXMetricPayload]) {
        // Metrics (not diagnostics) — not retained; nothing to do.
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let blobs = payloads.map { $0.jsonRepresentation() }
        queue.async {
            var stored = (self.defaults.array(forKey: Self.storageKey) as? [Data]) ?? []
            stored.append(contentsOf: blobs)
            if stored.count > Self.maxPayloads {
                stored.removeFirst(stored.count - Self.maxPayloads)
            }
            self.defaults.set(stored, forKey: Self.storageKey)
            self.logger.notice("Stored \(blobs.count) MetricKit diagnostic payload(s)")
        }
    }
}
