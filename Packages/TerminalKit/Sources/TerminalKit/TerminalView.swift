#if canImport(UIKit)
import Foundation
import Observation
import SwiftUI
import UIKit
import os
@preconcurrency import SwiftTerm

private let monospaceFallbackChain = ["Menlo", "SF Mono", "Courier New", "Courier"]
private let fontLogger = Logger(subsystem: "com.magrathean.Termex", category: "TerminalFont")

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

public struct TranscriptSearchMatch: Identifiable, Hashable {
    public let lineIndex: Int
    public let preview: String

    public var id: Int { lineIndex }

    public init(lineIndex: Int, preview: String) {
        self.lineIndex = lineIndex
        self.preview = preview
    }
}

private struct TerminalViewConfiguration {
    let delegateID: ObjectIdentifier
    let fontName: String
    let fontSize: CGFloat
    let foregroundColor: UIColor
    let backgroundColor: UIColor

    func matches(_ other: TerminalViewConfiguration) -> Bool {
        delegateID == other.delegateID &&
        fontName == other.fontName &&
        abs(fontSize - other.fontSize) < 0.01 &&
        foregroundColor.isEqual(other.foregroundColor) &&
        backgroundColor.isEqual(other.backgroundColor)
    }
}

@Observable
public final class TerminalController {
    fileprivate var terminalView: TerminalView?
    private var transcriptChunks: [Data] = []
    private var transcriptByteCount = 0
    private let maxTranscriptBytes = 2 * 1024 * 1024 // 2 MB
    private let transcriptTrimSlackBytes = 256 * 1024
    private let utf8Decoder = UTF8StreamDecoder()
    private var lastAppliedConfiguration: TerminalViewConfiguration?
    private var searchRefreshWorkItem: DispatchWorkItem?
    private var isLiveSearchActive = false
    public private(set) var isKeyboardFocused = false

    public private(set) var lastScrollPosition: Double = 1
    public private(set) var lastVisibleRange: ClosedRange<Int> = 0...0
    public private(set) var currentSearchQuery: String = ""
    public private(set) var currentSearchResults: [TranscriptSearchMatch] = []
    public private(set) var currentSearchIndex: Int = 0

    public init() {}

    public func feed(bytes: ArraySlice<UInt8>) {
        let validated = utf8Decoder.decode(bytes)
        let slice = validated[validated.startIndex...]
        appendToTranscript(slice)
        terminalView?.feed(byteArray: slice)
    }

    public func feed(_ data: Data) {
        let bytes = Array(data)
        feed(bytes: bytes[bytes.startIndex...])
    }

    public func updateFont(name: String, size: CGFloat) {
        terminalView?.font = resolveMonospaceFont(name: name, size: size)
    }

    @MainActor public var isFirstResponder: Bool {
        terminalView?.isFirstResponder ?? false
    }

    @MainActor public func becomeFirstResponder() {
        _ = terminalView?.becomeFirstResponder()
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

    /// Returns the pixel dimensions of the terminal view.
    public var pixelSize: (width: Int, height: Int)? {
        guard let tv = terminalView else { return nil }
        let frame = tv.frame
        guard frame.width > 0, frame.height > 0 else { return nil }
        return (Int(frame.width), Int(frame.height))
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
    }

    fileprivate func makeOrReuseView(
        delegate: TerminalViewDelegate,
        fontName: String,
        fontSize: CGFloat,
        foregroundColor: UIColor,
        backgroundColor: UIColor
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
            view = TerminalView(frame: .zero)
            terminalView = view
            isReusingExistingView = false
        }

        configure(
            view: view,
            delegate: delegate,
            fontName: fontName,
            fontSize: fontSize,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor
        )

        if !isReusingExistingView, !transcriptChunks.isEmpty {
            for chunk in transcriptChunks where !chunk.isEmpty {
                let bytes = Array(chunk)
                view.feed(byteArray: bytes[bytes.startIndex...])
            }
        }

        return view
    }

    public func reset() {
        transcriptChunks.removeAll(keepingCapacity: true)
        transcriptByteCount = 0
        searchRefreshWorkItem?.cancel()
        resetSearch()
        terminalView?.removeFromSuperview()
        terminalView = nil
        lastAppliedConfiguration = nil
        isKeyboardFocused = false
    }

    fileprivate func configure(
        view: TerminalView,
        delegate: TerminalViewDelegate,
        fontName: String,
        fontSize: CGFloat,
        foregroundColor: UIColor,
        backgroundColor: UIColor
    ) {
        let configuration = TerminalViewConfiguration(
            delegateID: ObjectIdentifier(delegate as AnyObject),
            fontName: fontName,
            fontSize: fontSize,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor
        )

        if let lastAppliedConfiguration, lastAppliedConfiguration.matches(configuration) {
            isKeyboardFocused = view.isFirstResponder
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

        let shouldUpdateFont =
            lastAppliedConfiguration?.fontName != configuration.fontName ||
            abs((lastAppliedConfiguration?.fontSize ?? -1) - configuration.fontSize) >= 0.01
        if shouldUpdateFont {
            view.font = resolveMonospaceFont(name: fontName, size: fontSize)
        }

        lastAppliedConfiguration = configuration
        isKeyboardFocused = view.isFirstResponder
    }

    private func appendToTranscript(_ bytes: ArraySlice<UInt8>) {
        guard !bytes.isEmpty else { return }
        let chunk = Data(bytes)
        transcriptChunks.append(chunk)
        transcriptByteCount += chunk.count
        trimTranscriptIfNeeded()
        if isLiveSearchActive, !currentSearchQuery.isEmpty {
            scheduleSearchRefresh()
        }
    }

    private func trimTranscriptIfNeeded() {
        guard transcriptByteCount > maxTranscriptBytes else { return }
        let retainedCount = maxTranscriptBytes - transcriptTrimSlackBytes
        while transcriptByteCount > retainedCount, !transcriptChunks.isEmpty {
            let removed = transcriptChunks.removeFirst()
            transcriptByteCount -= removed.count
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
        var transcript = Data(capacity: transcriptByteCount)
        for chunk in transcriptChunks {
            transcript.append(chunk)
        }
        return transcript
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
    private let onBell: (() -> Void)?
    private let onOpenLink: ((String) -> Void)?
    private let onScroll: ((Double) -> Void)?
    private let shouldForwardInput: ((ArraySlice<UInt8>) -> Bool)?

    public init(
        controller: TerminalController,
        fontName: String = "Menlo",
        fontSize: CGFloat = 14,
        foregroundColor: UIColor = .green,
        backgroundColor: UIColor = .black,
        onBell: (() -> Void)? = nil,
        onOpenLink: ((String) -> Void)? = nil,
        onScroll: ((Double) -> Void)? = nil,
        shouldForwardInput: ((ArraySlice<UInt8>) -> Bool)? = nil,
        onInput: @escaping (ArraySlice<UInt8>) -> Void,
        onResize: @escaping (Int, Int) -> Void
    ) {
        self.controller = controller
        self.fontName = fontName
        self.fontSize = fontSize
        self.foregroundColor = foregroundColor
        self.backgroundColor = backgroundColor
        self.onBell = onBell
        self.onOpenLink = onOpenLink
        self.onScroll = onScroll
        self.shouldForwardInput = shouldForwardInput
        self.onInput = onInput
        self.onResize = onResize
    }

    public func makeUIView(context: Context) -> TerminalView {
        let view = controller.makeOrReuseView(
            delegate: context.coordinator,
            fontName: fontName,
            fontSize: fontSize,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor
        )
        // Disable SwiftTerm's built-in accessory bar — Termex provides its own ExtraKeysView
        view.inputAccessoryView = nil
        return view
    }

    public func updateUIView(_ uiView: TerminalView, context: Context) {
        context.coordinator.updateCallbacks(onBell: onBell, onOpenLink: onOpenLink, onScroll: onScroll)
        controller.configure(
            view: uiView,
            delegate: context.coordinator,
            fontName: fontName,
            fontSize: fontSize,
            foregroundColor: foregroundColor,
            backgroundColor: backgroundColor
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
            shouldForwardInput: shouldForwardInput
        )
    }

    public final class Coordinator: NSObject, TerminalViewDelegate {
        private let controller: TerminalController
        private let onInput: (ArraySlice<UInt8>) -> Void
        private let onResize: (Int, Int) -> Void
        private let shouldForwardInput: ((ArraySlice<UInt8>) -> Bool)?
        private var onBell: (() -> Void)?
        private var onOpenLink: ((String) -> Void)?
        private var onScroll: ((Double) -> Void)?

        init(
            controller: TerminalController,
            onInput: @escaping (ArraySlice<UInt8>) -> Void,
            onResize: @escaping (Int, Int) -> Void,
            onBell: (() -> Void)?,
            onOpenLink: ((String) -> Void)?,
            onScroll: ((Double) -> Void)?,
            shouldForwardInput: ((ArraySlice<UInt8>) -> Bool)?
        ) {
            self.controller = controller
            self.onInput = onInput
            self.onResize = onResize
            self.onBell = onBell
            self.onOpenLink = onOpenLink
            self.onScroll = onScroll
            self.shouldForwardInput = shouldForwardInput
        }

        func updateCallbacks(
            onBell: (() -> Void)?,
            onOpenLink: ((String) -> Void)?,
            onScroll: ((Double) -> Void)?
        ) {
            self.onBell = onBell
            self.onOpenLink = onOpenLink
            self.onScroll = onScroll
        }

        public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            onResize(newCols, newRows)
        }

        public func setTerminalTitle(source: TerminalView, title: String) {}
        public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        public func send(source: TerminalView, data: ArraySlice<UInt8>) {
            guard shouldForwardInput?(data) ?? true else { return }
            if data.count > 1 {
                let payload: [UInt8]
                if source.getTerminal().bracketedPasteMode {
                    payload = BracketedPaste.wrap(data)
                } else {
                    payload = PasteSanitizer.sanitize(data)
                }
                onInput(payload[payload.startIndex...])
            } else {
                onInput(data)
            }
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
            UIPasteboard.general.setData(content, forPasteboardType: "public.utf8-plain-text")
        }

        public func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

        public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
            controller.updateVisibleRange(startY: startY, endY: endY)
        }
    }
}

#endif
