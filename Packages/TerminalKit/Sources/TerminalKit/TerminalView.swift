import Foundation
import SwiftUI
import UIKit
@preconcurrency import SwiftTerm

public final class TerminalController: ObservableObject {
    fileprivate weak var terminalView: TerminalView?
    private var transcript = Data()
    private let maxTranscriptBytes = 512 * 1024

    public init() {}

    public func feed(bytes: ArraySlice<UInt8>) {
        appendToTranscript(bytes)
        terminalView?.feed(byteArray: bytes)
    }

    public func feed(_ data: Data) {
        let bytes = Array(data)
        feed(bytes: bytes[bytes.startIndex...])
    }

    public func updateFont(name: String, size: CGFloat) {
        if let font = UIFont(name: name, size: size) {
            terminalView?.font = font
        }
    }

    fileprivate func attach(to view: TerminalView) {
        terminalView = view
        guard !transcript.isEmpty else { return }
        let bytes = Array(transcript)
        view.feed(byteArray: bytes[bytes.startIndex...])
    }

    public func reset() {
        transcript.removeAll(keepingCapacity: true)
    }

    private func appendToTranscript(_ bytes: ArraySlice<UInt8>) {
        transcript.append(contentsOf: bytes)
        if transcript.count > maxTranscriptBytes {
            transcript.removeFirst(transcript.count - maxTranscriptBytes)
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

    public init(
        controller: TerminalController,
        fontName: String = "Menlo",
        fontSize: CGFloat = 14,
        foregroundColor: UIColor = .green,
        backgroundColor: UIColor = .black,
        onInput: @escaping (ArraySlice<UInt8>) -> Void,
        onResize: @escaping (Int, Int) -> Void
    ) {
        self.controller = controller
        self.fontName = fontName
        self.fontSize = fontSize
        self.foregroundColor = foregroundColor
        self.backgroundColor = backgroundColor
        self.onInput = onInput
        self.onResize = onResize
    }

    public func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero)
        view.terminalDelegate = context.coordinator
        view.backgroundColor = backgroundColor
        view.nativeForegroundColor = foregroundColor
        view.isOpaque = true
        if let font = UIFont(name: fontName, size: fontSize) {
            view.font = font
        }
        controller.attach(to: view)
        return view
    }

    public func updateUIView(_ uiView: TerminalView, context: Context) {
        if let font = UIFont(name: fontName, size: fontSize) {
            uiView.font = font
        }
        uiView.backgroundColor = backgroundColor
        uiView.nativeForegroundColor = foregroundColor
        if controller.terminalView !== uiView {
            controller.attach(to: uiView)
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onInput: onInput, onResize: onResize)
    }

    public final class Coordinator: NSObject, TerminalViewDelegate {
        private let onInput: (ArraySlice<UInt8>) -> Void
        private let onResize: (Int, Int) -> Void

        init(onInput: @escaping (ArraySlice<UInt8>) -> Void, onResize: @escaping (Int, Int) -> Void) {
            self.onInput = onInput
            self.onResize = onResize
        }

        public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            onResize(newCols, newRows)
        }

        public func setTerminalTitle(source: TerminalView, title: String) {}
        public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        public func send(source: TerminalView, data: ArraySlice<UInt8>) {
            onInput(data)
        }
        public func scrolled(source: TerminalView, position: Double) {}
        public func requestOpenLink(source: TerminalView, link: String, params: [String : String]) {}
        public func bell(source: TerminalView) {}
        public func clipboardCopy(source: TerminalView, content: Data) {}
        public func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
