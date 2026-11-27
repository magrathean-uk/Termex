import Foundation

enum TerminalModifierMode: Equatable {
    case inactive
    case armed
    case locked

    var isActive: Bool {
        self != .inactive
    }
}

struct TerminalInputModifierState: Equatable {
    enum Modifier {
        case ctrl
        case alt
    }

    private(set) var ctrlMode: TerminalModifierMode = .inactive
    private(set) var altMode: TerminalModifierMode = .inactive
    private var lineModeBuffer: [UInt8] = []

    mutating func activate(_ modifier: Modifier, lock: Bool = false) {
        switch modifier {
        case .ctrl:
            ctrlMode = nextMode(for: ctrlMode, lock: lock)
        case .alt:
            altMode = nextMode(for: altMode, lock: lock)
        }
    }

    private func nextMode(for current: TerminalModifierMode, lock: Bool) -> TerminalModifierMode {
        if lock {
            return current == .locked ? .inactive : .locked
        }
        return current.isActive ? .inactive : .armed
    }

    /// Force Line Mode: hold typed text locally until Enter.
    ///
    /// Escape sequences are parsed whole so they can never be split by the per-byte rules below:
    /// - `ESC [ 200 ~` / `ESC [ 201 ~` (bracketed paste markers) are dropped. The pasted text between
    ///   them is handled like any other typed text, so it joins the pending line. The remote is not told
    ///   a paste happened; in this mode every line is sent as typed.
    /// - Any other CSI (`ESC [ ... final`) or SS3 (`ESC O final`) sequence is a cursor, function or
    ///   editing key. A locally buffered line has no remote cursor to move, so these are dropped and the
    ///   pending line is kept (before the paste fix they were stripped by the view layer's paste
    ///   sanitiser, or corrupted by bracketing, depending on bracketed-paste mode).
    /// - A lone ESC (the Esc key), or ESC followed by anything else (Alt+key arrives as ESC plus the
    ///   key, never as a 3-byte sequence), keeps the old rule: clear the buffer and pass the ESC through.
    mutating func appendLineMode(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var output: [UInt8] = []
        var i = bytes.startIndex
        let end = bytes.endIndex
        while i < end {
            let byte = bytes[i]
            if byte == 0x1B, i + 2 < end, bytes[i + 1] == 0x5B || bytes[i + 1] == 0x4F,
               let next = Self.indexAfterKeySequence(in: bytes, from: i) {
                i = next
                continue
            }
            i += 1
            switch byte {
            case 0x0D, 0x0A:
                output.append(contentsOf: lineModeBuffer)
                output.append(byte)
                lineModeBuffer.removeAll(keepingCapacity: true)
            case 0x7F, 0x08:
                if !lineModeBuffer.isEmpty {
                    lineModeBuffer.removeLast()
                }
            case 0x00 ... 0x1F, 0x1B:
                lineModeBuffer.removeAll(keepingCapacity: true)
                output.append(byte)
            default:
                lineModeBuffer.append(byte)
            }
        }
        return output[output.startIndex...]
    }

    /// Index just past the well-formed CSI/SS3 sequence starting at `start` (an ESC followed by `[` or
    /// `O`, with at least one more byte). Nil when it is not complete and well-formed, for example Alt
    /// plus text (`ESC O CR`, `ESC [ l s` with no valid shape), which then takes the lone-ESC path.
    private static func indexAfterKeySequence(in bytes: ArraySlice<UInt8>, from start: Int) -> Int? {
        let end = bytes.endIndex
        var i = start + 1
        let isSS3 = bytes[i] == 0x4F
        i += 1
        if isSS3 { // SS3: one final byte
            return bytes[i] >= 0x40 && bytes[i] <= 0x7E ? i + 1 : nil
        }
        while i < end && bytes[i] >= 0x30 && bytes[i] <= 0x3F { i += 1 }
        while i < end && bytes[i] >= 0x20 && bytes[i] <= 0x2F { i += 1 }
        guard i < end, bytes[i] >= 0x40 && bytes[i] <= 0x7E else { return nil }
        return i + 1
    }
}

enum TerminalInputTransformer {
    static func transform(
        _ input: ArraySlice<UInt8>,
        state: inout TerminalInputModifierState
    ) -> ArraySlice<UInt8> {
        guard !input.isEmpty else { return input }

        var transformed = input
        var didConsumeCtrl = false

        if state.ctrlMode.isActive {
            if let ctrlByte = ctrlModifiedByte(for: input) {
                transformed = [ctrlByte][0...]
                didConsumeCtrl = true
            }
            if didConsumeCtrl, state.ctrlMode == .armed {
                state.activate(.ctrl)
            }
        }

        if state.altMode.isActive {
            let payload = [UInt8(0x1B)] + Array(transformed)
            transformed = payload[payload.startIndex...]
            if state.altMode == .armed {
                state.activate(.alt)
            }
        }

        return transformed
    }

    private static func ctrlModifiedByte(for input: ArraySlice<UInt8>) -> UInt8? {
        guard input.count == 1, let byte = input.first else { return nil }

        switch byte {
        case 0x20:
            return 0x00
        case 0x09, 0x1B:
            return byte
        case 0x41 ... 0x5A:
            return byte - 0x40
        case 0x61 ... 0x7A:
            return byte - 0x60
        case 0x5B ... 0x5F:
            return byte - 0x40
        default:
            return nil
        }
    }
}

enum TerminalInputRouter {
    static func applyTypedInput(
        _ input: ArraySlice<UInt8>,
        state: inout TerminalInputModifierState
    ) -> ArraySlice<UInt8> {
        TerminalInputTransformer.transform(input, state: &state)
    }

    static func applyTypedInput(
        _ input: ArraySlice<UInt8>,
        state: inout TerminalInputModifierState,
        settings: TerminalRuntimeSettings
    ) -> ArraySlice<UInt8> {
        var bytes = Array(input)
        if settings.deleteSendsBackspace {
            bytes = bytes.map { $0 == 0x7F ? 0x08 : $0 }
        }
        let slice = bytes[bytes.startIndex...]
        let transformed = TerminalInputTransformer.transform(slice, state: &state)
        guard settings.forceLineMode else { return transformed }
        return state.appendLineMode(transformed)
    }

    static func applyExtraKey(
        _ key: ExtraKey,
        lock: Bool,
        state: inout TerminalInputModifierState
    ) -> ArraySlice<UInt8>? {
        switch key {
        case .ctrl:
            state.activate(.ctrl, lock: lock)
            return nil
        case .alt:
            state.activate(.alt, lock: lock)
            return nil
        default:
            return TerminalInputTransformer.transform(key.escapeSequence[key.escapeSequence.startIndex...], state: &state)
        }
    }
}
