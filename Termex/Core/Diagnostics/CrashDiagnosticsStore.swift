import Foundation
import MetricKit
import os

/// On-device MetricKit subscriber. MetricKit is OS-delivered and never leaves
/// the device, so it satisfies the post-mortem crash/hang/jetsam gap while
/// honoring the no-external-telemetry invariant. Payloads are delivered by the
/// OS at most ~once/24h on a later launch — this is for field triage via the
/// shared diagnostics bundle, not live debugging.
final class CrashDiagnosticsStore: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CrashDiagnosticsStore()

    private static let storageKey = "termex.crashDiagnostics"
    private static let maxPayloads = 20
    private let queue = DispatchQueue(label: "com.magrathean.Termex.CrashDiagnosticsStore", qos: .utility)
    private let logger = Logger(subsystem: "com.magrathean.Termex", category: "CrashDiagnostics")

    private override init() {
        super.init()
    }

    func start() {
        MXMetricManager.shared.add(self)
    }

    /// Redacted JSON blobs of the most recent diagnostic payloads, for folding
    /// into the diagnostics archive.
    func storedPayloadJSON() -> [Data] {
        queue.sync {
            (UserDefaults.standard.array(forKey: Self.storageKey) as? [Data]) ?? []
        }
    }

    func clear() {
        queue.sync {
            UserDefaults.standard.removeObject(forKey: Self.storageKey)
        }
    }

    // MARK: - MXMetricManagerSubscriber

    func didReceive(_ payloads: [MXMetricPayload]) {
        // Metrics (not diagnostics) — not retained; nothing to do.
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let blobs = payloads.map { $0.jsonRepresentation() }
        queue.async {
            var stored = (UserDefaults.standard.array(forKey: Self.storageKey) as? [Data]) ?? []
            stored.append(contentsOf: blobs)
            if stored.count > Self.maxPayloads {
                stored.removeFirst(stored.count - Self.maxPayloads)
            }
            UserDefaults.standard.set(stored, forKey: Self.storageKey)
            self.logger.notice("Stored \(blobs.count) MetricKit diagnostic payload(s)")
        }
    }
}
