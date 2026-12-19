import Foundation

public enum TerminalRenderingBackend: String, CaseIterable, Sendable {
    case swiftTerm
    case metalExperimental

    public static let productDefault: TerminalRenderingBackend = .metalExperimental
    public static let environmentKey = "TERMEX_TERMINAL_RENDERER"
    public static let userDefaultsKey = "terminalRenderingBackend"

    public var displayName: String {
        switch self {
        case .metalExperimental: return "Metal (GPU)"
        case .swiftTerm: return "Compatibility"
        }
    }

    public var detail: String {
        switch self {
        case .metalExperimental:
            return "GPU terminal drawing for smoother high-output sessions. Falls back automatically if Metal is unavailable."
        case .swiftTerm:
            return "CPU renderer for devices or cases where GPU drawing has problems."
        }
    }

    public var accessibilityIdentifierSuffix: String {
        switch self {
        case .metalExperimental: return "metal"
        case .swiftTerm: return "swiftTerm"
        }
    }

    public static func resolved(rawValue: String?) -> TerminalRenderingBackend {
        guard let rawValue else { return .swiftTerm }
        let normalized = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        switch normalized {
        case "metal", "gpu", "metalexperimental", "metal-experimental", "metal_experimental":
            return .metalExperimental
        case "swiftterm", "swift-term", "coregraphics", "core-graphics":
            return .swiftTerm
        default:
            return TerminalRenderingBackend(rawValue: rawValue) ?? .swiftTerm
        }
    }

    public static func resolvedDefault(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> TerminalRenderingBackend {
        if let rawValue = environment[environmentKey] {
            return resolved(rawValue: rawValue)
        }
        guard let storedValue = defaults.string(forKey: userDefaultsKey) else {
            return productDefault
        }
        return resolved(rawValue: storedValue)
    }
}

/// Evidence that frames reached the display. A fast feed is not evidence of this.
public enum TerminalFrameDeliveryEvidence: Equatable, Sendable {
    /// The active renderer gives no presentation evidence (or none has arrived yet).
    case unavailable
    /// Frames the Metal renderer confirmed as presented.
    case presented(count: UInt64)
    /// The simulator only reports scheduling; this is not confirmed presentation.
    case simulatorScheduled(count: UInt64)
}

/// Whether surface measurements describe the surface on screen now.
public enum TerminalSurfaceObservation: Equatable, Sendable {
    /// Nothing has been measured.
    case unavailable
    /// Measured from the live surface.
    case current
    /// Last measured before the surface went away.
    case historical
}

public enum TerminalSurfaceGeometry {
    /// Converts a UIKit length in points to physical pixels. Nil for empty or invalid input.
    public static func physicalPixels(points: Double, scale: Double) -> Int? {
        guard points.isFinite, scale.isFinite, points > 0, scale > 0 else { return nil }
        let value = (points * scale).rounded()
        guard value >= 1, value < Double(Int.max) else { return nil }
        return Int(value)
    }
}

public struct TerminalRenderMetricsSnapshot: Equatable, Sendable {
    /// Terminal processing times (decode, transcript, emulator feed) above this are counted as slow.
    /// This is not a frame budget: drawing and presentation happen later.
    public static let slowProcessingThreshold: TimeInterval = 1.0 / 60.0

    public var requestedBackend: TerminalRenderingBackend
    public var activeBackend: TerminalRenderingBackend
    public var totalBytesReceived: Int
    public var feedEventCount: Int
    public var lastFeedByteCount: Int
    /// Terminal processing time of the last feed.
    public var lastFeedDuration: TimeInterval
    public var maxFeedDuration: TimeInterval
    /// Feeds whose processing took longer than `slowProcessingThreshold`.
    public var slowProcessingCount: Int
    public var frameDelivery: TerminalFrameDeliveryEvidence
    public var surfaceObservation: TerminalSurfaceObservation
    public var visibleColumns: Int?
    public var visibleRows: Int?
    /// Physical pixels (points x display scale).
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var visibleRange: ClosedRange<Int>?
    public var transcriptBytes: Int
    public var lastBackendErrorDescription: String?
    /// Metal-only counters. Nil when the active backend is not Metal or nothing was observed.
    public var rowsRebuilt: Int?
    public var rowsCached: Int?
    public var backgroundQuadCount: Int?
    public var glyphQuadCount: Int?
    public var activeBufferingMode: String?

    public var isMetalActive: Bool {
        activeBackend == .metalExperimental
    }

    public var processingSummary: String {
        guard feedEventCount > 0 else { return "Unavailable (no output yet)" }
        let last = Self.milliseconds(lastFeedDuration)
        let maximum = Self.milliseconds(maxFeedDuration)
        let limit = Self.milliseconds(Self.slowProcessingThreshold)
        return "Last \(last), longest \(maximum), \(slowProcessingCount) over \(limit)"
    }

    public var frameDeliverySummary: String {
        switch frameDelivery {
        case .unavailable:
            return "Unavailable"
        case .presented(let count):
            return "\(count) frames presented"
        case .simulatorScheduled(let count):
            return "\(count) frames scheduled (simulator, not confirmed presentation)"
        }
    }

    public var surfaceSummary: String {
        guard let columns = visibleColumns, let rows = visibleRows else { return "Unavailable" }
        let grid = "\(columns) × \(rows)"
        switch surfaceObservation {
        case .unavailable: return "Unavailable"
        case .current: return grid
        case .historical: return "\(grid) (last known)"
        }
    }

    public var pixelSummary: String {
        guard let width = pixelWidth, let height = pixelHeight else { return "Unavailable" }
        let size = "\(width) × \(height) px"
        return surfaceObservation == .historical ? "\(size) (last known)" : size
    }

    private static func milliseconds(_ interval: TimeInterval) -> String {
        String(format: "%.1f ms", interval * 1000)
    }

    public init(
        requestedBackend: TerminalRenderingBackend = .swiftTerm,
        activeBackend: TerminalRenderingBackend = .swiftTerm,
        totalBytesReceived: Int = 0,
        feedEventCount: Int = 0,
        lastFeedByteCount: Int = 0,
        lastFeedDuration: TimeInterval = 0,
        maxFeedDuration: TimeInterval = 0,
        slowProcessingCount: Int = 0,
        frameDelivery: TerminalFrameDeliveryEvidence = .unavailable,
        surfaceObservation: TerminalSurfaceObservation = .unavailable,
        visibleColumns: Int? = nil,
        visibleRows: Int? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        visibleRange: ClosedRange<Int>? = nil,
        transcriptBytes: Int = 0,
        lastBackendErrorDescription: String? = nil,
        rowsRebuilt: Int? = nil,
        rowsCached: Int? = nil,
        backgroundQuadCount: Int? = nil,
        glyphQuadCount: Int? = nil,
        activeBufferingMode: String? = nil
    ) {
        self.requestedBackend = requestedBackend
        self.activeBackend = activeBackend
        self.totalBytesReceived = totalBytesReceived
        self.feedEventCount = feedEventCount
        self.lastFeedByteCount = lastFeedByteCount
        self.lastFeedDuration = lastFeedDuration
        self.maxFeedDuration = maxFeedDuration
        self.slowProcessingCount = slowProcessingCount
        self.frameDelivery = frameDelivery
        self.surfaceObservation = surfaceObservation
        self.visibleColumns = visibleColumns
        self.visibleRows = visibleRows
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.visibleRange = visibleRange
        self.transcriptBytes = transcriptBytes
        self.lastBackendErrorDescription = lastBackendErrorDescription
        self.rowsRebuilt = rowsRebuilt
        self.rowsCached = rowsCached
        self.backgroundQuadCount = backgroundQuadCount
        self.glyphQuadCount = glyphQuadCount
        self.activeBufferingMode = activeBufferingMode
    }

    public func recordingFeed(
        byteCount: Int,
        duration: TimeInterval,
        slowThreshold: TimeInterval = TerminalRenderMetricsSnapshot.slowProcessingThreshold
    ) -> TerminalRenderMetricsSnapshot {
        var copy = self
        copy.totalBytesReceived += byteCount
        copy.feedEventCount += 1
        copy.lastFeedByteCount = byteCount
        copy.lastFeedDuration = duration
        copy.maxFeedDuration = max(maxFeedDuration, duration)
        if duration > slowThreshold {
            copy.slowProcessingCount += 1
        }
        return copy
    }

    /// Switching backend drops evidence and counters that belong to the previous one.
    public func updatingBackend(
        requested: TerminalRenderingBackend,
        active: TerminalRenderingBackend,
        errorDescription: String? = nil
    ) -> TerminalRenderMetricsSnapshot {
        var copy = self
        copy.requestedBackend = requested
        if active != activeBackend {
            copy.clearMetalData()
        }
        copy.activeBackend = active
        copy.lastBackendErrorDescription = errorDescription
        return copy
    }

    /// Records presentation evidence from the active Metal renderer. Ignored for other backends.
    public func recordingFrameDelivery(_ evidence: TerminalFrameDeliveryEvidence) -> TerminalRenderMetricsSnapshot {
        var copy = self
        copy.frameDelivery = isMetalActive ? evidence : .unavailable
        return copy
    }

    /// Marks the surface as gone. Last measurements are kept but flagged historical.
    public func markingSurfaceGone() -> TerminalRenderMetricsSnapshot {
        var copy = self
        copy.surfaceObservation = visibleColumns == nil && pixelWidth == nil ? .unavailable : .historical
        return copy
    }

    public func updatingSurface(
        columns: Int?,
        rows: Int?,
        pixelWidth: Int?,
        pixelHeight: Int?,
        visibleRange: ClosedRange<Int>?,
        transcriptBytes: Int,
        rowsRebuilt: Int? = nil,
        rowsCached: Int? = nil,
        backgroundQuadCount: Int? = nil,
        glyphQuadCount: Int? = nil,
        activeBufferingMode: String? = nil
    ) -> TerminalRenderMetricsSnapshot {
        var copy = self
        copy.visibleColumns = columns
        copy.visibleRows = rows
        copy.pixelWidth = pixelWidth
        copy.pixelHeight = pixelHeight
        copy.surfaceObservation = (columns != nil && rows != nil) || pixelWidth != nil ? .current : .unavailable
        copy.visibleRange = visibleRange
        copy.transcriptBytes = transcriptBytes
        if isMetalActive {
            copy.rowsRebuilt = rowsRebuilt
            copy.rowsCached = rowsCached
            copy.backgroundQuadCount = backgroundQuadCount
            copy.glyphQuadCount = glyphQuadCount
            copy.activeBufferingMode = activeBufferingMode
        } else {
            copy.clearMetalData()
        }
        return copy
    }

    private mutating func clearMetalData() {
        frameDelivery = .unavailable
        rowsRebuilt = nil
        rowsCached = nil
        backgroundQuadCount = nil
        glyphQuadCount = nil
        activeBufferingMode = nil
    }
}
