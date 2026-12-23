#if canImport(UIKit)
import Foundation
import Observation
import SwiftUI
import UIKit
import os
@preconcurrency import SwiftTerm

private let fontLogger = Logger(subsystem: "com.magrathean.Termex", category: "TerminalFont")
private let rendererLogger = Logger(subsystem: "com.magrathean.Termex", category: "TerminalRenderer")

/// Resolves a font name to a guaranteed monospace UIFont, walking a fallback chain.
private func resolveMonospaceFont(name: String, size: CGFloat) -> UIFont {
    let resolution = TerminalFontResolution.resolve(name: name, size: size)
    if resolution.isFallback {
        fontLogger.warning("Font '\(name)' unavailable, falling back to '\(resolution.resolvedName)'")
    }
    return resolution.font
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
    /// Called after this view gained or lost the keyboard, also when a tap or long press inside SwiftTerm did it.
    var onKeyboardFocusChange: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onKeyboardFocusChange?() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onKeyboardFocusChange?() }
        return resigned
    }

    override func paste(_ sender: Any?) {
        // Same side effects as SwiftTerm's own paste (both are public via a vendored patch).
        disableSelectionPanGesture()
        guard let text = (pasteboard ?? .general).string else { return }
        deliverPaste(text)
    }

    /// A keyboard extension inserts a clipping from its own clipboard here, as if it were typed. Text of
    /// several characters with a line break or another control character among them is a paste; a single
    /// character (Return included) and composed text stay typed input.
    override func insertText(_ text: String) {
        guard text.count > 1, text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            super.insertText(text)
            return
        }
        // The insertion replaces text still being composed, which was never sent.
        setMarkedText(nil, selectedRange: NSRange(location: 0, length: 0))
        deliverPaste(text)
    }

    private func deliverPaste(_ text: String) {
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

private struct TranscriptBuffer {
    private var chunks: [Data] = []
    private var startIndex = 0
    private(set) var byteCount = 0
    /// Bytes trimmed off the front so far; keeps offsets stable as old output is dropped.
    private(set) var droppedBytes = 0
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

    /// Absolute offset just past the newest byte.
    var endOffset: Int { droppedBytes + byteCount }

    /// A cheap copy-on-write copy of the retained chunks for background work.
    func snapshot() -> TranscriptSnapshot {
        TranscriptSnapshot(chunks: Array(storedChunks), startOffset: droppedBytes)
    }

    mutating func removeAll(keepingCapacity: Bool) {
        droppedBytes += byteCount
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
            droppedBytes += chunks[startIndex].count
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
    let palette: TerminalColorPalette?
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
        palette == other.palette &&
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
    private var searchTask: Task<Void, Never>?
    @ObservationIgnored
    private var searchRefreshTask: Task<Void, Never>?
    /// Incremented for every new query or reset; results from an older token are never published.
    @ObservationIgnored
    private var searchToken = 0
    @ObservationIgnored
    private var isIndexing = false
    /// Transcript end offset covered by the published results.
    @ObservationIgnored
    private var indexedThroughOffset = 0
    /// Longest a live-output refresh waits, regardless of how much output keeps arriving.
    @ObservationIgnored
    private let searchRefreshInterval: TimeInterval = 0.5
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
    public private(set) var searchState: TranscriptSearchState = .idle
    /// Identity (`TranscriptSearchMatch.id`) of the selected match; nil until one is chosen.
    public private(set) var selectedSearchMatchID: Int?
    /// Set when a refresh found that the selected match has been trimmed out of the retained history.
    public private(set) var selectedSearchMatchWasTrimmed = false
    public private(set) var searchReveal: TranscriptRevealState = .none

    /// Position of the selected match in `currentSearchResults` (0 when nothing is selected).
    public var currentSearchIndex: Int {
        guard let id = selectedSearchMatchID,
              let index = currentSearchResults.firstIndex(where: { $0.id == id }) else { return 0 }
        return index
    }

    public var hasSelectedSearchMatch: Bool {
        guard let id = selectedSearchMatchID else { return false }
        return currentSearchResults.contains { $0.id == id }
    }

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
        // A late layout pass must not store the session's closure again after the final close.
        guard surfaceLifecycle.state != .disposed else { return }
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

    /// True while the remote program has application cursor keys on (DECCKM), so arrows go out as SS3.
    public var usesApplicationCursorKeys: Bool {
        terminalView?.getTerminal().applicationCursor ?? false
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

    /// Starts a search of the retained transcript. Results arrive asynchronously: until they do
    /// `searchState` is `.searching` and no results of an earlier query are shown. A newer call
    /// cancels this one, and an older query's results are never published for a newer one.
    public func search(for query: String, debounce: TimeInterval = 0.2) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            resetSearch()
            return
        }
        cancelSearchWork()
        searchToken += 1
        currentSearchQuery = trimmed
        currentSearchResults = []
        selectedSearchMatchID = nil
        selectedSearchMatchWasTrimmed = false
        searchReveal = .none
        searchState = .searching
        startIndexing(query: trimmed, token: searchToken, delay: debounce)
    }

    private func cancelSearchWork() {
        searchTask?.cancel()
        searchTask = nil
        searchRefreshTask?.cancel()
        searchRefreshTask = nil
        isIndexing = false
    }

    private func startIndexing(query: String, token: Int, delay: TimeInterval) {
        searchTask?.cancel()
        isIndexing = true
        searchTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, let self, token == self.searchToken else { return }
            // Bounded (at most the history limit) and copy-on-write; splitting, folding and matching
            // happen on a background task.
            let snapshot = self.transcript.snapshot()
            let worker = Task.detached(priority: .userInitiated) {
                try TranscriptSearchIndexer.search(snapshot: snapshot, query: query)
            }
            let outcome = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, token == self.searchToken, case .success(let results) = outcome else { return }
            self.publishSearchResults(results, indexedThrough: snapshot.endOffset)
        }
    }

    private func publishSearchResults(_ results: [TranscriptSearchMatch], indexedThrough offset: Int) {
        isIndexing = false
        indexedThroughOffset = offset
        if results != currentSearchResults {
            currentSearchResults = results
        }
        // Selection follows the match, not its position: new output must not move it.
        if let id = selectedSearchMatchID, !results.contains(where: { $0.id == id }) {
            selectedSearchMatchID = nil
            selectedSearchMatchWasTrimmed = true
        }
        searchState = results.isEmpty ? .noMatches : .results
        scheduleSearchRefreshIfNeeded()
    }

    @discardableResult
    public func selectNextSearchResult() -> TranscriptSearchMatch? {
        guard !currentSearchResults.isEmpty else { return nil }
        let next = hasSelectedSearchMatch ? (currentSearchIndex + 1) % currentSearchResults.count : 0
        return selectSearchResult(at: next)
    }

    @discardableResult
    public func selectPreviousSearchResult() -> TranscriptSearchMatch? {
        guard !currentSearchResults.isEmpty else { return nil }
        let count = currentSearchResults.count
        let previous = hasSelectedSearchMatch ? (currentSearchIndex - 1 + count) % count : count - 1
        return selectSearchResult(at: previous)
    }

    @discardableResult
    public func selectCurrentSearchResult() -> TranscriptSearchMatch? {
        guard hasSelectedSearchMatch else { return nil }
        return selectSearchResult(at: currentSearchIndex)
    }

    /// Selects a result and reveals it: scrolls the terminal to the matching row when the text is still
    /// in the terminal's buffer, otherwise records that only the retained excerpt is available.
    @discardableResult
    public func selectSearchResult(at index: Int) -> TranscriptSearchMatch? {
        guard currentSearchResults.indices.contains(index) else { return nil }
        let match = currentSearchResults[index]
        selectedSearchMatchID = match.id
        selectedSearchMatchWasTrimmed = false
        revealSearchMatch(match, at: index)
        return match
    }

    private func revealSearchMatch(_ match: TranscriptSearchMatch, at index: Int) {
        guard let view = terminalView else {
            searchReveal = .earlierHistory(match)
            return
        }
        let terminal = view.getTerminal()
        guard !terminal.isCurrentBufferAlternate else {
            searchReveal = .earlierHistory(match)
            return
        }
        let text = String(decoding: terminal.getBufferAsData(), as: UTF8.self)
        let rows = text.components(separatedBy: "\n")
        let laterIdentical = currentSearchResults[(index + 1)...].filter { $0.preview == match.preview }.count
        guard let row = TranscriptRevealResolver.row(
            in: rows,
            query: currentSearchQuery,
            preview: match.preview,
            laterIdenticalMatches: laterIdentical
        ) else {
            searchReveal = .earlierHistory(match)
            return
        }
        view.scrollTo(row: max(0, row - max(1, terminal.rows / 2)))
        view.selection?.setSelection(
            start: Position(col: 0, row: row),
            end: Position(col: max(0, terminal.cols - 1), row: row)
        )
        searchReveal = .liveBuffer(row: row)
    }

    /// Scrolls the terminal back to the newest output and clears the search highlight.
    public func returnToLiveOutput() {
        terminalView?.selection?.selectNone()
        terminalView?.scrollTo(row: Int.max)
        searchReveal = .none
    }

    public func resetSearch() {
        cancelSearchWork()
        searchToken += 1
        searchState = .idle
        currentSearchQuery = ""
        currentSearchResults = []
        selectedSearchMatchID = nil
        selectedSearchMatchWasTrimmed = false
        searchReveal = .none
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
        palette: TerminalColorPalette? = nil,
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
            let created = PasteSafeTerminalView(frame: .zero)
            // Deferred, because UIKit can take the keyboard away in the middle of a SwiftUI update.
            created.onKeyboardFocusChange = { [weak self] in self?.syncKeyboardFocusSoon() }
            view = created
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
            palette: palette,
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

    /// True while a UIKit view is attached. Clearing and resetting never change this.
    var hasAttachedView: Bool { terminalView != nil }

    /// Clears the visible screen and homes the cursor. History and the attached view are kept.
    /// The sequence is local: nothing is sent to the remote host. It is recorded in the transcript so
    /// a rebuilt view replays to the same screen.
    public func clearScreen() {
        feedLocalControl(Array("\u{1B}[2J\u{1B}[H".utf8))
    }

    /// Drops history (scrollback and the retained transcript) and keeps the visible screen and view.
    public func clearScrollback() {
        resetSearch()
        transcript.removeAll(keepingCapacity: true)
        // Not recorded: the transcript is now empty and must not start with an erase.
        feedToEmulatorOnly(Array("\u{1B}[3J".utf8))
    }

    /// Soft-resets the emulator (modes, colours, screen and history) without touching the view.
    public func resetTerminal() {
        // The reset erases history in the emulator, so the retained transcript starts afresh too.
        resetSearch()
        transcript.removeAll(keepingCapacity: true)
        feedLocalControl(Array("\u{1B}c".utf8))
    }

    private func feedLocalControl(_ bytes: [UInt8]) {
        forwardToEmulator(bytes: bytes[bytes.startIndex...])
    }

    private func feedToEmulatorOnly(_ bytes: [UInt8]) {
        terminalView?.feed(byteArray: bytes[bytes.startIndex...])
        refreshSurfaceMetrics()
    }

    public func reset() {
        transcript.removeAll(keepingCapacity: false)
        // The closure holds the session, which holds this controller. The next view's first grid sets it again.
        resizeFlushWorkItem?.cancel()
        resizeFlushWorkItem = nil
        resizeDelivery = nil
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
        palette: TerminalColorPalette?,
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
            palette: palette,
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

        // Reapplied only when the theme changes. Colours the host set meanwhile (OSC 4, 12, true
        // colour) stay in the engine until then; a theme change is an explicit reset of the palette.
        if lastAppliedConfiguration?.palette != palette {
            apply(palette: palette, to: view)
        }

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

    private func apply(palette: TerminalColorPalette?, to view: TerminalView) {
        guard let palette else { return }
        func engineColor(_ rgb: TerminalRGB) -> SwiftTerm.Color {
            SwiftTerm.Color(red8: UInt16(rgb.red), green8: UInt16(rgb.green), blue8: UInt16(rgb.blue))
        }
        func uiColor(_ rgb: TerminalRGB) -> UIColor {
            UIColor(
                red: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255,
                blue: CGFloat(rgb.blue) / 255, alpha: 1
            )
        }
        view.installColors(palette.ansi.map(engineColor))
        view.caretColor = uiColor(palette.cursor)
        view.caretTextColor = uiColor(palette.cursorText)
        view.selectedTextBackgroundColor = uiColor(palette.selectionBackground)
        view.selectedTextForegroundColor = uiColor(palette.selectionForeground)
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
        scheduleSearchRefreshIfNeeded()
    }

    /// Refreshes results for live output on a fixed cadence. The timer is not restarted by further
    /// output, so continuous output cannot postpone a refresh beyond one interval.
    private func scheduleSearchRefreshIfNeeded() {
        guard searchState != .idle, !currentSearchQuery.isEmpty,
              searchRefreshTask == nil, !isIndexing,
              indexedThroughOffset != transcript.endOffset else { return }
        let token = searchToken
        let query = currentSearchQuery
        let interval = searchRefreshInterval
        searchRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled, let self, token == self.searchToken else { return }
            self.searchRefreshTask = nil
            self.startIndexing(query: query, token: token, delay: 0)
        }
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
    private let palette: TerminalColorPalette?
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
        palette: TerminalColorPalette? = nil,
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
        self.palette = palette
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
            palette: palette,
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
        // Without a handler a tap on an address belongs to the program in the terminal.
        uiView.linkReporting = onOpenLink == nil ? .none : .implicit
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
            palette: palette,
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
