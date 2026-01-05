import Foundation
import SwiftUI
@preconcurrency import SwiftTerm

public final class TerminalController: ObservableObject {
    fileprivate weak var terminalView: TerminalView?

    public init() {}

    public func feed(bytes: ArraySlice<UInt8>) {
        terminalView?.feed(byteArray: bytes)
    }

    public func feed(_ data: Data) {
        let bytes = Array(data)
        feed(bytes: bytes[bytes.startIndex...])
    }
}

public struct TerminalEmulatorView: UIViewRepresentable {
    public typealias UIViewType = TerminalView

    private let controller: TerminalController
    private let onInput: (ArraySlice<UInt8>) -> Void
    private let onResize: (Int, Int) -> Void

    public init(
        controller: TerminalController,
        onInput: @escaping (ArraySlice<UInt8>) -> Void,
        onResize: @escaping (Int, Int) -> Void
    ) {
        self.controller = controller
        self.onInput = onInput
        self.onResize = onResize
    }

    public func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero)
        view.terminalDelegate = context.coordinator
        controller.terminalView = view
        return view
    }

    public func updateUIView(_ uiView: TerminalView, context: Context) {}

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
