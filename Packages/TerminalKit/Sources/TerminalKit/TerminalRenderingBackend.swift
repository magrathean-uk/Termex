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

public struct TerminalRenderMetricsSnapshot: Equatable, Sendable {
    public var requestedBackend: TerminalRenderingBackend
    public var activeBackend: TerminalRenderingBackend
    public var totalBytesReceived: Int
    public var feedEventCount: Int
    public var lastFeedByteCount: Int
    public var lastFeedDuration: TimeInterval
    public var maxFeedDuration: TimeInterval
    public var droppedFeedBudgetCount: Int
    public var visibleColumns: Int?
    public var visibleRows: Int?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var visibleRange: ClosedRange<Int>?
    public var transcriptBytes: Int
    public var lastBackendErrorDescription: String?

    public var isMetalActive: Bool {
        activeBackend == .metalExperimental
    }

    public init(
        requestedBackend: TerminalRenderingBackend = .swiftTerm,
        activeBackend: TerminalRenderingBackend = .swiftTerm,
        totalBytesReceived: Int = 0,
        feedEventCount: Int = 0,
        lastFeedByteCount: Int = 0,
        lastFeedDuration: TimeInterval = 0,
        maxFeedDuration: TimeInterval = 0,
        droppedFeedBudgetCount: Int = 0,
        visibleColumns: Int? = nil,
        visibleRows: Int? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        visibleRange: ClosedRange<Int>? = nil,
        transcriptBytes: Int = 0,
        lastBackendErrorDescription: String? = nil
    ) {
        self.requestedBackend = requestedBackend
        self.activeBackend = activeBackend
        self.totalBytesReceived = totalBytesReceived
        self.feedEventCount = feedEventCount
        self.lastFeedByteCount = lastFeedByteCount
        self.lastFeedDuration = lastFeedDuration
        self.maxFeedDuration = maxFeedDuration
        self.droppedFeedBudgetCount = droppedFeedBudgetCount
        self.visibleColumns = visibleColumns
        self.visibleRows = visibleRows
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.visibleRange = visibleRange
        self.transcriptBytes = transcriptBytes
        self.lastBackendErrorDescription = lastBackendErrorDescription
    }

    public func recordingFeed(
        byteCount: Int,
        duration: TimeInterval,
        frameBudget: TimeInterval = 1.0 / 60.0
    ) -> TerminalRenderMetricsSnapshot {
        var copy = self
        copy.totalBytesReceived += byteCount
        copy.feedEventCount += 1
        copy.lastFeedByteCount = byteCount
        copy.lastFeedDuration = duration
        copy.maxFeedDuration = max(maxFeedDuration, duration)
        if duration > frameBudget {
            copy.droppedFeedBudgetCount += 1
        }
        return copy
    }

    public func updatingBackend(
        requested: TerminalRenderingBackend,
        active: TerminalRenderingBackend,
        errorDescription: String? = nil
    ) -> TerminalRenderMetricsSnapshot {
        var copy = self
        copy.requestedBackend = requested
        copy.activeBackend = active
        copy.lastBackendErrorDescription = errorDescription
        return copy
    }

    public func updatingSurface(
        columns: Int?,
        rows: Int?,
        pixelWidth: Int?,
        pixelHeight: Int?,
        visibleRange: ClosedRange<Int>?,
        transcriptBytes: Int
    ) -> TerminalRenderMetricsSnapshot {
        var copy = self
        copy.visibleColumns = columns
        copy.visibleRows = rows
        copy.pixelWidth = pixelWidth
        copy.pixelHeight = pixelHeight
        copy.visibleRange = visibleRange
        copy.transcriptBytes = transcriptBytes
        return copy
    }
}
