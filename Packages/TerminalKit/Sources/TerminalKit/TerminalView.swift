#if canImport(UIKit)
import Foundation
import Observation
import SwiftUI
import UIKit
import os
@preconcurrency import SwiftTerm

private let monospaceFallbackChain = ["Menlo", "SF Mono", "Courier New", "Courier"]
private let fontLogger = Logger(subsystem: "com.magrathean.Termex", category: "TerminalFont")
private let rendererLogger = Logger(subsystem: "com.magrathean.Termex", category: "TerminalRenderer")

/// Resolves a font name to a guaranteed monospace UIFont, walking a fallback chain.
private func resolveMonospaceFont(name: String, size: CGFloat) -> UIFont {
    if let builtin = TerminalBuiltinFont(rawValue: name) {
        return builtin.resolve(size: size)
    }
    if let font = UIFont(name: name, size: size) {
        return font
    }
    for fallback in monospaceFallbackChain {
        if let font = UIFont(name: fallback, size: size) {
            fontLogger.warning("Font '\(name)' unavailable, falling back to '\(fallback)'")
            return font
        }
    }
    return .monospacedSystemFont(ofSize: size, weight: .regular)
}

extension TerminalView: TerminalRenderLoop {
    public func setRenderingSuspended(_ suspended: Bool) {
        termexSetRenderingSuspended(suspended)
    }

    public func finalizeRendering() {
        updateUiClosed()
    }
}

/// Receives clipboard pastes separately from typed input, so the session can tell them apart.
@MainActor
protocol TerminalPasteReceiving: AnyObject {
    /// Returns true when the paste was sent to the session now (false: held or dropped).
    func receivePaste(_ paste: TerminalPaste) -> Bool
}

/// SwiftTerm's own `paste(_:)` sends the clipboard unfiltered, so a clipboard holding `ESC[201~`
/// ends the bracket early. Paste is the only place input is treated as a paste; everything else
/// (keys, typed text, terminal replies) reaches the delegate untouched. A delegate that implements
/// `TerminalPasteReceiving` (the `TerminalEmulatorView` coordinator) gets the paste as a paste;
/// any other delegate gets the sanitised, bracketed-if-needed bytes through `send`.
@MainActor
final class PasteSafeTerminalView: TerminalView {
    /// The pasteboard `paste(_:)` reads; nil means the general pasteboard. Tests set a named private one.
    var pasteboard: UIPasteboard?

    override func paste(_ sender: Any?) {
        // Same side effects as SwiftTerm's own paste (both are public via a vendored patch).
        disableSelectionPanGesture()
        guard let text = (pasteboard ?? .general).string else { return }
        let paste = TerminalPaste(text: text, bracketed: getTerminal().bracketedPasteMode)
        if let receiver = terminalDelegate as? TerminalPasteReceiving {
            let sentNow = receiver.receivePaste(paste)
            // What SwiftTerm's send(data:) does for pasted bytes: caret back into view (also when the
            // paste is held), and OSC 133 submission tracking for a paste that went out now (its encoded
            // bytes; an armed Alt's ESC prefix does not change what ends a line). A paste held
            // in Force Line Mode is registered on Enter, which goes through send(data:).
            noteUserInput(sent: sentNow ? paste.encoded[...] : nil)
        } else {
            send(data: paste.encoded[...])
        }
        queuePendingDisplay()
    }
}

public struct TranscriptSearchMatch: Identifiable, Hashable {
    public let lineIndex: Int
    public let preview: String

    public var id: Int { lineIndex }

    public init(lineIndex: Int, preview: String) {
        self.lineIndex = lineIndex
        self.preview = preview
    }
}

private struct TranscriptBuffer {
    private var chunks: [Data] = []
    private var startIndex = 0
    private(set) var byteCount = 0
    private let maxBytes: Int
    private let trimSlackBytes: Int

    init(maxBytes: Int, trimSlackBytes: Int) {
        self.maxBytes = maxBytes
        self.trimSlackBytes = trimSlackBytes
    }

    var isEmpty: Bool {
        byteCount == 0
    }

    var storedChunks: ArraySlice<Data> {
        chunks[startIndex...]
    }

    mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        chunks.append(data)
        byteCount += data.count
        trimIfNeeded()
    }

    mutating func removeAll(keepingCapacity: Bool) {
        chunks.removeAll(keepingCapacity: keepingCapacity)
        startIndex = 0
        byteCount = 0
    }

    func flattenedData() -> Data {
        var transcript = Data(capacity: byteCount)
        for chunk in storedChunks {
            transcript.append(chunk)
        }
        return transcript
    }

    private mutating func trimIfNeeded() {
        guard byteCount > maxBytes else { return }
        let retainedCount = maxBytes - trimSlackBytes
        while byteCount > retainedCount, startIndex < chunks.count {
            byteCount -= chunks[startIndex].count
            startIndex += 1
        }
        if startIndex > 128, startIndex * 2 > chunks.count {
            chunks.removeFirst(startIndex)
            startIndex = 0
        }
    }
}

private struct TerminalViewConfiguration {
    let delegateID: ObjectIdentifier
    let fontName: String
    let fontSize: CGFloat
    let foregroundColor: UIColor
    let backgroundColor: UIColor
    let rendererBackend: TerminalRenderingBackend
    let allowMouseReporting: Bool
    let optionAsMetaKey: Bool
    let allowClipboardWriting: Bool

    func matches(_ other: TerminalViewConfiguration) -> Bool {
        delegateID == other.delegateID &&
        fontName == other.fontName &&
        abs(fontSize - other.fontSize) < 0.01 &&
        foregroundColor.isEqual(other.foregroundColor) &&
        backgroundColor.isEqual(other.backgroundColor) &&
        rendererBackend == other.rendererBackend &&
        allowMouseReporting == other.allowMouseReporting &&
        optionAsMetaKey == other.optionAsMetaKey &&
        allowClipboardWriting == other.allowClipboardWriting
    }
}

@MainActor @Observable
public final class TerminalController {
    @ObservationIgnored
    fileprivate var terminalView: TerminalView?
    @ObservationIgnored
    private var transcript = TranscriptBuffer(maxBytes: 2 * 1024 * 1024, trimSlackBytes: 256 * 1024)
    @ObservationIgnored
    private let utf8Decoder = UTF8StreamDecoder()
    @ObservationIgnored
    private var lastAppliedConfiguration: TerminalViewConfiguration?
    @ObservationIgnored
    private var searchRefreshWorkItem: DispatchWorkItem?
    @ObservationIgnored
    private var pendingRendererActivationWorkItem: DispatchWorkItem?
    @ObservationIgnored
    private var pendingRendererActivationAttempts = 0
    @ObservationIgnored
    private var rendererTracker = TerminalRendererTracker()
    @ObservationIgnored
    private var rendererStatusObserver: NSObjectProtocol?
    /// The actual renderer state of this surface; the requested preference lives in Settings.
    public private(set) var rendererStatus = TerminalRendererStatus(requested: .swiftTerm, phase: .active, active: .swiftTerm)
    @ObservationIgnored
    private var isLiveSearchActive = false
    @ObservationIgnored
    private var osc7Parser = OSC7Parser()
    public private(set) var isKeyboardFocused = false
    /// Zoom for this terminal only. Nil means the saved default size applies.
    public var fontSizeOverride: Double?
    @ObservationIgnored
    private var resizeGate = TerminalResizeGate()
    @ObservationIgnored
    private var isZooming = false
    @ObservationIgnored
    private var resizeFlushWorkItem: DispatchWorkItem?
    @ObservationIgnored
    private var resizeDelivery: ((Int, Int) -> Void)?
    @ObservationIgnored
    private let surfaceLifecycle = TerminalSurfaceLifecycle()
    public var surfaceState: TerminalSurfaceState { surfaceLifecycle.state }
    public var surfaceCounters: TerminalSurfaceCounters { surfaceLifecycle.counters }
    /// Display-link ticks seen while the surface was suspended. Expected to stay zero.
    public var displayLinkTicksWhileSuspended: Int { terminalView?.termexTicksWhileSuspended ?? 0 }

    /// The surface is on screen (or not). Leaving only pauses recurring work; the emulator is kept.
    public func setSurfacePresented(_ presented: Bool) {
        surfaceLifecycle.setPresented(presented)
    }

    /// The app is active (or inactive/backgrounded).
    public func setSurfaceAppActive(_ active: Bool) {
        surfaceLifecycle.setAppActive(active)
    }

    /// Final close: releases the display link, timers, Metal renderer and view. Idempotent.
    /// Call only when the session is removed for good, never when merely navigating away.
    public func dispose() {
        guard surfaceLifecycle.dispose() else { return }
        reset()
    }
    public private(set) var remoteCWD: String?
    /// Counts OSC 7 reports (repeats included) and never goes backwards, even across `reset()`,
    /// so callers can tell whether the folder was reported again after some event.
    public var remoteCWDReportCount: Int { osc7ReportBase + osc7Parser.reportCount }
    @ObservationIgnored
    private var osc7ReportBase = 0
    @ObservationIgnored
    public private(set) var renderMetrics = TerminalRenderMetricsSnapshot()

    public private(set) var lastScrollPosition: Double = 1
    public private(set) var lastVisibleRange: ClosedRange<Int> = 0...0
    public private(set) var currentSearchQuery: String = ""
    public private(set) var currentSearchResults: [TranscriptSearchMatch] = []
    public private(set) var currentSearchIndex: Int = 0

    public init() {}

    public func ingest(bytes: ArraySlice<UInt8>) {
        osc7Parser.feed(Data(bytes))
        if let cwd = osc7Parser.latestCWD, cwd != remoteCWD {
            remoteCWD = cwd
        }
        forwardToEmulator(bytes: bytes)
    }

    public func ingest(_ data: Data) {
        let bytes = Array(data)
        ingest(bytes: bytes[bytes.startIndex...])
    }

    public func feed(bytes: ArraySlice<UInt8>) {
        ingest(bytes: bytes)
    }

    public func feed(_ data: Data) {
        ingest(data)
    }

    private func forwardToEmulator(bytes: ArraySlice<UInt8>) {
        let start = ProcessInfo.processInfo.systemUptime
        let validated = utf8Decoder.decode(bytes)
        let slice = validated[validated.startIndex...]
        appendToTranscript(slice)
        terminalView?.feed(byteArray: slice)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        renderMetrics = renderMetrics.recordingFeed(byteCount: slice.count, duration: elapsed)
        refreshSurfaceMetrics()
    }

    /// The size to draw with: this terminal's zoom, else the saved default.
    public func effectiveFontSize(default defaultSize: Double) -> Double {
        fontSizeOverride ?? defaultSize
    }

    /// Marks the start or end of a pinch. Ending delivers the final grid at once.
    public func setZooming(_ zooming: Bool) {
        isZooming = zooming
        if !zooming { flushPendingResize() }
    }

    /// Forget the grid the remote last received (after a reconnect).
    public func resetReportedGrid() {
        resizeFlushWorkItem?.cancel()
        resizeGate.reset()
    }

    fileprivate func reportGridChange(columns: Int, rows: Int, deliver: @escaping (Int, Int) -> Void) {
        resizeDelivery = deliver
        let now = ProcessInfo.processInfo.systemUptime
        if let grid = resizeGate.submit(.init(columns: columns, rows: rows), now: now, throttled: isZooming) {
            resizeFlushWorkItem?.cancel()
            deliver(grid.columns, grid.rows)
        } else if let delay = resizeGate.delayUntilFlush(now: now) {
            resizeFlushWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.flushPendingResize() }
            }
            resizeFlushWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func flushPendingResize() {
        resizeFlushWorkItem?.cancel()
        resizeFlushWorkItem = nil
        let now = ProcessInfo.processInfo.systemUptime
        if let grid = resizeGate.flush(now: now) {
            resizeDelivery?(grid.columns, grid.rows)
        }
    }

    public func updateFont(name: String, size: CGFloat) {
        terminalView?.font = resolveMonospaceFont(name: name, size: size)
    }

    @MainActor public var isFirstResponder: Bool {
        terminalView?.isFirstResponder ?? false
    }

    @MainActor public func becomeFirstResponder() {
        if terminalView?.isFirstResponder == true {
            terminalView?.reloadInputViews()
        } else {
            _ = terminalView?.becomeFirstResponder()
        }
        syncKeyboardFocus()
        syncKeyboardFocusSoon()
    }

    @MainActor public func resignFirstResponder() {
        _ = terminalView?.resignFirstResponder()
        syncKeyboardFocus()
        syncKeyboardFocusSoon()
    }

    /// Returns the current terminal dimensions (columns, rows) based on the view's frame and font.
    public var terminalSize: (columns: Int, rows: Int)? {
        guard let tv = terminalView else { return nil }
        let cols = tv.getTerminal().cols
        let rows = tv.getTerminal().rows
        guard cols > 0, rows > 0 else { return nil }
        return (cols, rows)
    }

    /// Returns the physical pixel dimensions of the terminal view: its frame in points times the
    /// surface's current display scale. Nil while the surface has no size or no known scale.
    public var pixelSize: (width: Int, height: Int)? {
        guard let tv = terminalView else { return nil }
        return Self.physicalPixelSize(of: tv)
    }

    private static func physicalPixelSize(of view: TerminalView) -> (width: Int, height: Int)? {
        let scale = view.window?.screen.scale ?? view.traitCollection.displayScale
        let frame = view.frame
        guard let width = TerminalSurfaceGeometry.physicalPixels(points: Double(frame.width), scale: Double(scale)),
              let height = TerminalSurfaceGeometry.physicalPixels(points: Double(frame.height), scale: Double(scale))
        else { return nil }
        return (width, height)
    }

    /// Tells SwiftTerm's OSC 133 prompt tracking that a line was submitted now. For an Enter key whose
    /// encoding its submission scanner does not recognise (kitty keypad Enter `CSI 57414 u`), sent after
    /// the key went through `send(data:)`. Moves the prompt toward submitted only, never toward armed.
    public func noteLineSubmitted() {
        terminalView?.noteUserInput(sent: [0x0D][...])
    }

    public var isBracketedPasteModeActive: Bool {
        terminalView?.getTerminal().bracketedPasteMode ?? false
    }

    public func transcriptData() -> Data {
        flattenedTranscriptData()
    }

    public func transcriptText() -> String {
        let transcript = flattenedTranscriptData()
        return String(data: transcript, encoding: .utf8) ?? String(decoding: transcript, as: UTF8.self)
    }

    public func exportTranscript() -> Data {
        flattenedTranscriptData()
    }

    public func search(for query: String) -> [TranscriptSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        isLiveSearchActive = !trimmed.isEmpty
        currentSearchQuery = trimmed
        searchRefreshWorkItem?.cancel()

        guard !trimmed.isEmpty else {
            currentSearchResults = []
            currentSearchIndex = 0
            return []
        }

        return updateSearchResults(for: trimmed)
    }

    private func updateSearchResults(for query: String) -> [TranscriptSearchMatch] {
        let lines = transcriptText().components(separatedBy: .newlines)
        let needle = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let results = lines.enumerated().compactMap { index, line -> TranscriptSearchMatch? in
            let haystack = line.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            guard haystack.contains(needle) else { return nil }
            return TranscriptSearchMatch(lineIndex: index, preview: line)
        }

        currentSearchResults = results
        currentSearchIndex = results.isEmpty ? 0 : min(currentSearchIndex, results.count - 1)
        return results
    }

    @discardableResult
    public func selectNextSearchResult() -> TranscriptSearchMatch? {
        guard !currentSearchResults.isEmpty else { return nil }
        currentSearchIndex = (currentSearchIndex + 1) % currentSearchResults.count
        return currentSearchResults[currentSearchIndex]
    }

    @discardableResult
    public func selectPreviousSearchResult() -> TranscriptSearchMatch? {
        guard !currentSearchResults.isEmpty else { return nil }
        currentSearchIndex = (currentSearchIndex - 1 + currentSearchResults.count) % currentSearchResults.count
        return currentSearchResults[currentSearchIndex]
    }

    @discardableResult
    public func selectCurrentSearchResult() -> TranscriptSearchMatch? {
        guard !currentSearchResults.isEmpty else { return nil }
        return currentSearchResults[currentSearchIndex]
    }

    @discardableResult
    public func selectSearchResult(at index: Int) -> TranscriptSearchMatch? {
        guard currentSearchResults.indices.contains(index) else { return nil }
        currentSearchIndex = index
        return currentSearchResults[index]
    }

    public func resetSearch() {
        searchRefreshWorkItem?.cancel()
        isLiveSearchActive = false
        currentSearchQuery = ""
        currentSearchResults = []
        currentSearchIndex = 0
    }

    public func suspendLiveSearch() {
        resetSearch()
    }

    fileprivate func updateScrollPosition(_ position: Double) {
        lastScrollPosition = position
    }

    fileprivate func updateVisibleRange(startY: Int, endY: Int) {
        let lower = min(startY, endY)
        let upper = max(startY, endY)
        lastVisibleRange = lower...upper
        refreshSurfaceMetrics()
    }

    func makeOrReuseView(
        delegate: TerminalViewDelegate,
        fontName: String,
        fontSize: CGFloat,
        foregroundColor: UIColor,
        backgroundColor: UIColor,
        rendererBackend: TerminalRenderingBackend,
        allowMouseReporting: Bool,
        optionAsMetaKey: Bool,
        allowClipboardWriting: Bool
    ) -> TerminalView {
        let view: TerminalView
        let isReusingExistingView: Bool
        if let existing = terminalView {
            if existing.superview != nil {
                existing.removeFromSuperview()
            }
            view = existing
            isReusingExistingView = true
        } else {
            view = PasteSafeTerminalView(frame: .zero)
            terminalView = view
            surfaceLifecycle.attach(view)
            observeRendererStatus(of: view)
            isReusingExistingView = false
        }

        configure(
            view: view,
            delegate: delegate,
            fontName: fontName,
            fontSize: fontSize,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor,
            rendererBackend: rendererBackend,
            allowMouseReporting: allowMouseReporting,
            optionAsMetaKey: optionAsMetaKey,
            allowClipboardWriting: allowClipboardWriting
        )

        if !isReusingExistingView, !transcript.isEmpty {
            for chunk in transcript.storedChunks where !chunk.isEmpty {
                let bytes = Array(chunk)
                view.feed(byteArray: bytes[bytes.startIndex...])
            }
        }

        return view
    }

    public func reset() {
        transcript.removeAll(keepingCapacity: true)
        searchRefreshWorkItem?.cancel()
        pendingRendererActivationWorkItem?.cancel()
        pendingRendererActivationAttempts = 0
        stopObservingRendererStatus()
        // A new surface is a new opportunity for Metal.
        rendererTracker = TerminalRendererTracker()
        rendererStatus = rendererTracker.status
        resetSearch()
        // Release the outgoing view's display link (it retains the view) before dropping it.
        terminalView?.finalizeRendering()
        terminalView?.removeFromSuperview()
        terminalView = nil
        osc7ReportBase += osc7Parser.reportCount
        osc7Parser = OSC7Parser()
        remoteCWD = nil
        lastAppliedConfiguration = nil
        isKeyboardFocused = false
        renderMetrics = TerminalRenderMetricsSnapshot()
    }

    fileprivate func configure(
        view: TerminalView,
        delegate: TerminalViewDelegate,
        fontName: String,
        fontSize: CGFloat,
        foregroundColor: UIColor,
        backgroundColor: UIColor,
        rendererBackend: TerminalRenderingBackend,
        allowMouseReporting: Bool,
        optionAsMetaKey: Bool,
        allowClipboardWriting: Bool
    ) {
        let configuration = TerminalViewConfiguration(
            delegateID: ObjectIdentifier(delegate as AnyObject),
            fontName: fontName,
            fontSize: fontSize,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor,
            rendererBackend: rendererBackend,
            allowMouseReporting: allowMouseReporting,
            optionAsMetaKey: optionAsMetaKey,
            allowClipboardWriting: allowClipboardWriting
        )

        if let lastAppliedConfiguration, lastAppliedConfiguration.matches(configuration) {
            isKeyboardFocused = view.isFirstResponder
            configureRenderingBackend(view: view, requestedBackend: rendererBackend)
            refreshSurfaceMetrics(for: view)
            return
        }

        view.terminalDelegate = delegate
        if !(view.backgroundColor?.isEqual(backgroundColor) ?? false) {
            view.backgroundColor = backgroundColor
        }
        if !view.nativeForegroundColor.isEqual(foregroundColor) {
            view.nativeForegroundColor = foregroundColor
        }
        if !view.isOpaque {
            view.isOpaque = true
        }
        view.allowMouseReporting = allowMouseReporting
        view.optionAsMetaKey = optionAsMetaKey

        let shouldUpdateFont =
            lastAppliedConfiguration?.fontName != configuration.fontName ||
            abs((lastAppliedConfiguration?.fontSize ?? -1) - configuration.fontSize) >= 0.01
        if shouldUpdateFont {
            view.font = resolveMonospaceFont(name: fontName, size: fontSize)
        }

        lastAppliedConfiguration = configuration
        isKeyboardFocused = view.isFirstResponder
        configureRenderingBackend(view: view, requestedBackend: rendererBackend)
        refreshSurfaceMetrics(for: view)
    }

    private func configureRenderingBackend(
        view: TerminalView,
        requestedBackend: TerminalRenderingBackend
    ) {
        // Idempotent: the tracker only asks for work when the preference changed or activation has
        // not been tried yet, so an unrelated SwiftUI update cannot start another activation cycle.
        switch rendererTracker.request(requestedBackend) {
        case .none:
            break
        case .deactivateMetal:
            disableMetalIfNeeded(on: view)
        case .activateMetal:
            enableMetalIfPossible(on: view)
        }
        publishRendererStatus()
    }

    /// Deliberate retry after an automatic fallback. The reported state changes only once Metal draws.
    public func retryMetalRenderer() {
        guard let view = terminalView else { return }
        guard rendererTracker.retry() == .activateMetal else { return }
        enableMetalIfPossible(on: view)
        publishRendererStatus()
    }

    private func publishRendererStatus() {
        let status = rendererTracker.status
        if rendererStatus != status {
            rendererStatus = status
        }
        renderMetrics = renderMetrics.updatingBackend(
            requested: status.requested,
            active: status.active ?? .swiftTerm,
            errorDescription: status.phase == .fallback ? status.reason : nil
        )
    }

    private func observeRendererStatus(of view: TerminalView) {
        #if canImport(MetalKit)
        if let rendererStatusObserver {
            NotificationCenter.default.removeObserver(rendererStatusObserver)
        }
        rendererStatusObserver = NotificationCenter.default.addObserver(
            forName: .terminalViewMetalRendererStatusDidChange,
            object: view,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let current = self.terminalView else { return }
                self.applyRuntimeState(of: current)
                self.refreshSurfaceMetrics(for: current)
            }
        }
        #endif
    }

    private func stopObservingRendererStatus() {
        if let rendererStatusObserver {
            NotificationCenter.default.removeObserver(rendererStatusObserver)
        }
        rendererStatusObserver = nil
    }

    #if canImport(MetalKit)
    private func applyRuntimeState(of view: TerminalView) {
        let runtime: TerminalRendererTracker.RuntimeState
        switch view.metalRendererStatus.state {
        case .disabled: runtime = .disabled
        case .waitingForFirstFrame: runtime = .waitingForFirstFrame
        case .healthy: runtime = .healthy
        case .recovering: runtime = .recovering
        case .fellBackToCoreGraphics: runtime = .fellBack
        }
        if rendererTracker.observe(runtime) {
            if rendererTracker.status.phase == .fallback {
                rendererLogger.warning("Metal terminal renderer fell back: \(self.rendererTracker.status.reason ?? "unknown", privacy: .public)")
            }
            publishRendererStatus()
        }
    }
    #endif

    private func enableMetalIfPossible(on view: TerminalView) {
        #if canImport(MetalKit)
        view.metalBufferingMode = .adaptive
        guard view.window != nil else {
            scheduleMetalActivation(for: view)
            return
        }

        pendingRendererActivationWorkItem?.cancel()
        pendingRendererActivationWorkItem = nil
        pendingRendererActivationAttempts = 0
        rendererTracker.metalSetUpStarted()
        do {
            try view.setUseMetal(true)
            // Confirmed (healthy) only once SwiftTerm reports a presented frame.
            applyRuntimeState(of: view)
        } catch {
            if view.isUsingMetalRenderer {
                try? view.setUseMetal(false)
            }
            rendererLogger.warning("Metal terminal renderer unavailable: \(String(describing: error), privacy: .public)")
            rendererTracker.metalSetUpFailed(reason: "Metal could not start: \(String(describing: error))")
        }
        #else
        rendererTracker.metalSetUpStarted()
        rendererTracker.metalSetUpFailed(reason: "Metal is not available on this device")
        #endif
    }

    private func disableMetalIfNeeded(on view: TerminalView) {
        pendingRendererActivationWorkItem?.cancel()
        pendingRendererActivationWorkItem = nil
        pendingRendererActivationAttempts = 0
        #if canImport(MetalKit)
        guard view.isUsingMetalRenderer else { return }
        do {
            try view.setUseMetal(false)
        } catch {
            rendererLogger.warning("Could not disable Metal terminal renderer: \(String(describing: error), privacy: .public)")
        }
        #endif
    }

    private func scheduleMetalActivation(for view: TerminalView) {
        guard pendingRendererActivationWorkItem == nil else { return }
        guard pendingRendererActivationAttempts < 20 else { return }
        pendingRendererActivationAttempts += 1
        let workItem = DispatchWorkItem { [weak self, weak view] in
            guard let self else { return }
            self.pendingRendererActivationWorkItem = nil
            guard let view, self.terminalView === view else { return }
            if self.rendererTracker.awaitsActivation {
                self.enableMetalIfPossible(on: view)
            }
            self.publishRendererStatus()
            self.refreshSurfaceMetrics(for: view)
        }
        pendingRendererActivationWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: workItem)
    }

    private func refreshSurfaceMetrics(for view: TerminalView? = nil) {
        guard let view = view ?? terminalView else {
            renderMetrics = renderMetrics.markingSurfaceGone()
            return
        }

        let terminal = view.getTerminal()
        let pixels = Self.physicalPixelSize(of: view)
        #if canImport(MetalKit)
        let metalStats = view.lastMetalRenderStats
        let presentedFrames = view.metalRendererStatus.presentedFrameCount
        #endif
        renderMetrics = renderMetrics.updatingSurface(
            columns: terminal.cols > 0 ? terminal.cols : nil,
            rows: terminal.rows > 0 ? terminal.rows : nil,
            pixelWidth: pixels?.width,
            pixelHeight: pixels?.height,
            visibleRange: lastVisibleRange,
            transcriptBytes: transcript.byteCount,
            rowsRebuilt: {
                #if canImport(MetalKit)
                return metalStats.rowsRebuilt
                #else
                return nil
                #endif
            }(),
            rowsCached: {
                #if canImport(MetalKit)
                return metalStats.rowsCached
                #else
                return nil
                #endif
            }(),
            backgroundQuadCount: {
                #if canImport(MetalKit)
                return metalStats.backgroundQuadCount
                #else
                return nil
                #endif
            }(),
            glyphQuadCount: {
                #if canImport(MetalKit)
                return metalStats.glyphQuadCount
                #else
                return nil
                #endif
            }(),
            activeBufferingMode: {
                #if canImport(MetalKit)
                return String(describing: metalStats.bufferingMode)
                #else
                return nil
                #endif
            }()
        )
        #if canImport(MetalKit)
        if presentedFrames > 0 {
            #if targetEnvironment(simulator)
            // The simulator only reports scheduling, never confirmed presentation.
            renderMetrics = renderMetrics.recordingFrameDelivery(.simulatorScheduled(count: presentedFrames))
            #else
            renderMetrics = renderMetrics.recordingFrameDelivery(.presented(count: presentedFrames))
            #endif
        } else {
            renderMetrics = renderMetrics.recordingFrameDelivery(.unavailable)
        }
        #endif
    }

    private func appendToTranscript(_ bytes: ArraySlice<UInt8>) {
        guard !bytes.isEmpty else { return }
        let chunk = Data(bytes)
        transcript.append(chunk)
        if isLiveSearchActive, !currentSearchQuery.isEmpty {
            scheduleSearchRefresh()
        }
    }

    private func scheduleSearchRefresh() {
        let query = currentSearchQuery
        searchRefreshWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.currentSearchQuery == query, !query.isEmpty else { return }
            _ = self.updateSearchResults(for: query)
        }
        searchRefreshWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: workItem)
    }

    private func flattenedTranscriptData() -> Data {
        transcript.flattenedData()
    }

    @MainActor
    private func syncKeyboardFocus() {
        isKeyboardFocused = terminalView?.isFirstResponder ?? false
    }

    @MainActor
    private func syncKeyboardFocusSoon() {
        DispatchQueue.main.async { [weak self] in
            self?.isKeyboardFocused = self?.terminalView?.isFirstResponder ?? false
        }
    }
}

public struct TerminalEmulatorView: UIViewRepresentable {
    public typealias UIViewType = TerminalView

    private let controller: TerminalController
    private let onInput: (ArraySlice<UInt8>) -> Void
    private let onResize: (Int, Int) -> Void
    private let fontName: String
    private let fontSize: CGFloat
    private let foregroundColor: UIColor
    private let backgroundColor: UIColor
    private let rendererBackend: TerminalRenderingBackend
    private let allowMouseReporting: Bool
    private let optionAsMetaKey: Bool
    private let allowClipboardWriting: Bool
    private let onBell: (() -> Void)?
    private let onOpenLink: ((String) -> Void)?
    private let onScroll: ((Double) -> Void)?
    private let shouldForwardInput: ((ArraySlice<UInt8>) -> Bool)?
    private let onPaste: ((TerminalPaste) -> Bool)?

    public init(
        controller: TerminalController,
        fontName: String = "Menlo",
        fontSize: CGFloat = 14,
        foregroundColor: UIColor = .green,
        backgroundColor: UIColor = .black,
        rendererBackend: TerminalRenderingBackend = TerminalRenderingBackend.resolvedDefault(),
        allowMouseReporting: Bool = true,
        optionAsMetaKey: Bool = true,
        allowClipboardWriting: Bool = true,
        onBell: (() -> Void)? = nil,
        onOpenLink: ((String) -> Void)? = nil,
        onScroll: ((Double) -> Void)? = nil,
        shouldForwardInput: ((ArraySlice<UInt8>) -> Bool)? = nil,
        onPaste: ((TerminalPaste) -> Bool)? = nil,
        onInput: @escaping (ArraySlice<UInt8>) -> Void,
        onResize: @escaping (Int, Int) -> Void
    ) {
        self.controller = controller
        self.fontName = fontName
        self.fontSize = fontSize
        self.foregroundColor = foregroundColor
        self.backgroundColor = backgroundColor
        self.rendererBackend = rendererBackend
        self.allowMouseReporting = allowMouseReporting
        self.optionAsMetaKey = optionAsMetaKey
        self.allowClipboardWriting = allowClipboardWriting
        self.onBell = onBell
        self.onOpenLink = onOpenLink
        self.onScroll = onScroll
        self.shouldForwardInput = shouldForwardInput
        self.onPaste = onPaste
        self.onInput = onInput
        self.onResize = onResize
    }

    public func makeUIView(context: Context) -> TerminalView {
        let view = controller.makeOrReuseView(
            delegate: context.coordinator,
            fontName: fontName,
            fontSize: fontSize,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor,
            rendererBackend: rendererBackend,
            allowMouseReporting: allowMouseReporting,
            optionAsMetaKey: optionAsMetaKey,
            allowClipboardWriting: allowClipboardWriting
        )
        // Disable SwiftTerm's built-in accessory bar — Termex provides its own ExtraKeysView
        view.inputAccessoryView = nil
        return view
    }

    public func updateUIView(_ uiView: TerminalView, context: Context) {
        context.coordinator.updateCallbacks(
            onBell: onBell,
            onOpenLink: onOpenLink,
            onScroll: onScroll,
            allowClipboardWriting: allowClipboardWriting
        )
        controller.configure(
            view: uiView,
            delegate: context.coordinator,
            fontName: fontName,
            fontSize: fontSize,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor,
            rendererBackend: rendererBackend,
            allowMouseReporting: allowMouseReporting,
            optionAsMetaKey: optionAsMetaKey,
            allowClipboardWriting: allowClipboardWriting
        )
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            controller: controller,
            onInput: onInput,
            onResize: onResize,
            onBell: onBell,
            onOpenLink: onOpenLink,
            onScroll: onScroll,
            shouldForwardInput: shouldForwardInput,
            onPaste: onPaste,
            allowClipboardWriting: allowClipboardWriting
        )
    }

    @MainActor
    public final class Coordinator: NSObject, @preconcurrency TerminalViewDelegate, TerminalPasteReceiving {
        private let controller: TerminalController
        private let inputForwarder: TerminalInputForwarder
        private let onResize: (Int, Int) -> Void
        private var onBell: (() -> Void)?
        private var onOpenLink: ((String) -> Void)?
        private var onScroll: ((Double) -> Void)?
        private var allowClipboardWriting: Bool

        init(
            controller: TerminalController,
            onInput: @escaping (ArraySlice<UInt8>) -> Void,
            onResize: @escaping (Int, Int) -> Void,
            onBell: (() -> Void)?,
            onOpenLink: ((String) -> Void)?,
            onScroll: ((Double) -> Void)?,
            shouldForwardInput: ((ArraySlice<UInt8>) -> Bool)?,
            onPaste: ((TerminalPaste) -> Bool)? = nil,
            allowClipboardWriting: Bool
        ) {
            self.controller = controller
            self.inputForwarder = TerminalInputForwarder(
                shouldForward: shouldForwardInput,
                onPaste: onPaste,
                onInput: onInput
            )
            self.onResize = onResize
            self.onBell = onBell
            self.onOpenLink = onOpenLink
            self.onScroll = onScroll
            self.allowClipboardWriting = allowClipboardWriting
        }

        func updateCallbacks(
            onBell: (() -> Void)?,
            onOpenLink: ((String) -> Void)?,
            onScroll: ((Double) -> Void)?,
            allowClipboardWriting: Bool
        ) {
            self.onBell = onBell
            self.onOpenLink = onOpenLink
            self.onScroll = onScroll
            self.allowClipboardWriting = allowClipboardWriting
        }

        public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            controller.reportGridChange(columns: newCols, rows: newRows, deliver: onResize)
        }

        public func setTerminalTitle(source: TerminalView, title: String) {}
        public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        public func send(source: TerminalView, data: ArraySlice<UInt8>) {
            inputForwarder.send(data)
        }

        func receivePaste(_ paste: TerminalPaste) -> Bool {
            inputForwarder.paste(paste)
        }

        public func scrolled(source: TerminalView, position: Double) {
            controller.updateScrollPosition(position)
            onScroll?(position)
        }

        public func requestOpenLink(source: TerminalView, link: String, params: [String : String]) {
            onOpenLink?(link)
        }

        public func bell(source: TerminalView) {
            onBell?()
        }

        public func clipboardCopy(source: TerminalView, content: Data) {
            guard allowClipboardWriting else { return }
            UIPasteboard.general.setData(content, forPasteboardType: "public.utf8-plain-text")
        }

        public func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

        public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
            controller.updateVisibleRange(startY: startY, endY: endY)
        }
    }
}

#endif
