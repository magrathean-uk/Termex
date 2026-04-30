#if os(macOS) || os(iOS) || os(visionOS)
/// Controls how the Metal renderer builds and caches GPU buffers each frame.
///
/// The buffering mode affects the trade-off between memory usage and redraw
/// performance. You can change this at any time via
/// ``TerminalView/metalBufferingMode``.
public enum MetalBufferingMode: Equatable, Sendable {
    /// Chooses per-row caching for small updates and aggregated frame buffers
    /// when most visible rows are dirty.
    case adaptive

    /// Each terminal row's vertex data is cached independently and reused across
    /// frames. Only rows marked dirty are rebuilt, making this the best choice
    /// for typical interactive use where only a few rows change per frame.
    case perRowPersistent

    /// All visible rows are aggregated into a single buffer every frame.
    /// This avoids per-row bookkeeping and may be preferable for workloads
    /// that redraw most of the screen each frame (for example, full-screen
    /// TUI applications).
    case perFrameAggregated
}

/// Last completed Metal frame counters. Hosts can read this for diagnostics
/// without changing the terminal API surface.
public struct MetalRenderStats: Equatable, Sendable {
    public let rowsRebuilt: Int
    public let rowsCached: Int
    public let backgroundQuadCount: Int
    public let glyphQuadCount: Int
    public let bufferingMode: MetalBufferingMode

    public init(
        rowsRebuilt: Int = 0,
        rowsCached: Int = 0,
        backgroundQuadCount: Int = 0,
        glyphQuadCount: Int = 0,
        bufferingMode: MetalBufferingMode = .perRowPersistent
    ) {
        self.rowsRebuilt = rowsRebuilt
        self.rowsCached = rowsCached
        self.backgroundQuadCount = backgroundQuadCount
        self.glyphQuadCount = glyphQuadCount
        self.bufferingMode = bufferingMode
    }
}
#endif
