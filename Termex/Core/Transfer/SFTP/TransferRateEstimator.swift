import Foundation

/// Exponentially-weighted throughput estimate for a transfer, used to show a
/// live "MB/s · ~2 min left" readout. Pure and deterministic (caller supplies
/// timestamps) so it is unit-tested without timing flakiness.
struct TransferRateEstimator {
    /// Smoothing factor in (0, 1]; higher reacts faster to recent samples.
    private let alpha: Double
    private var smoothedBytesPerSecond: Double = 0
    private var lastBytes: UInt64?
    private var lastTime: TimeInterval?
    private var firstTime: TimeInterval?
    private var sampleCount = 0

    /// An estimate is only meaningful after this many samples over this long.
    static let minimumEtaSamples = 4
    static let minimumEtaDuration: TimeInterval = 2

    init(alpha: Double = 0.3) {
        self.alpha = min(max(alpha, 0.01), 1)
    }

    /// Feed a progress sample; returns the smoothed bytes/sec.
    @discardableResult
    mutating func update(bytes: UInt64, at time: TimeInterval) -> Double {
        if firstTime == nil { firstTime = time }
        sampleCount += 1
        defer {
            lastBytes = bytes
            lastTime = time
        }
        guard let lastBytes, let lastTime else { return smoothedBytesPerSecond }
        let dt = time - lastTime
        guard dt > 0, bytes >= lastBytes else { return smoothedBytesPerSecond }
        let instantaneous = Double(bytes - lastBytes) / dt
        if smoothedBytesPerSecond == 0 {
            smoothedBytesPerSecond = instantaneous
        } else {
            smoothedBytesPerSecond = alpha * instantaneous + (1 - alpha) * smoothedBytesPerSecond
        }
        return smoothedBytesPerSecond
    }

    var bytesPerSecond: Double { smoothedBytesPerSecond }

    /// Seconds remaining to reach `total`, or nil if rate is unknown/zero.
    func eta(bytesTransferred: UInt64, bytesTotal: UInt64) -> TimeInterval? {
        guard smoothedBytesPerSecond > 0, bytesTotal > bytesTransferred,
              sampleCount >= Self.minimumEtaSamples,
              let firstTime, let lastTime, lastTime - firstTime >= Self.minimumEtaDuration else { return nil }
        return Double(bytesTotal - bytesTransferred) / smoothedBytesPerSecond
    }

    /// Reference wrapper so a `@Sendable` progress closure can carry estimator
    /// state across calls. Progress samples for one transfer arrive serially
    /// from its read/write loop; a lock guards against any incidental overlap.
    final class RateBox: @unchecked Sendable {
        private let lock = NSLock()
        private var estimator = TransferRateEstimator()

        func update(bytes: UInt64, at time: TimeInterval) -> Double {
            lock.lock(); defer { lock.unlock() }
            return estimator.update(bytes: bytes, at: time)
        }

        func eta(bytesTransferred: UInt64, bytesTotal: UInt64) -> TimeInterval? {
            lock.lock(); defer { lock.unlock() }
            return estimator.eta(bytesTransferred: bytesTransferred, bytesTotal: bytesTotal)
        }
    }

    /// "1.2 MB/s · ~2 min left" style summary.
    static func summary(bytesPerSecond: Double, eta: TimeInterval?) -> String {
        guard bytesPerSecond > 0 else { return "" }
        let rate = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
        guard let eta, eta.isFinite, eta >= 0 else { return rate }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = eta >= 60 ? [.hour, .minute] : [.second]
        formatter.maximumUnitCount = 1
        let etaText = formatter.string(from: max(eta, 1)) ?? ""
        return etaText.isEmpty ? rate : "\(rate) · \(etaText) left"
    }
}
