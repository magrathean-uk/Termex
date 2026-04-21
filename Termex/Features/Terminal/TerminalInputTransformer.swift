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
