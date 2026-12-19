import Foundation

/// Streams terminal bytes and records the most recent OSC 7 cwd payload.
public struct OSC7Parser {
    public private(set) var latestCWD: String?
    /// Number of valid OSC 7 reports seen, including repeats of the same path.
    public private(set) var reportCount = 0

    private enum State {
        case scanning
        case sawESC
        case inOSC
        case inOSCSawESC
    }

    private static let maxPayload = 4096

    private var state: State = .scanning
    /// Payload of the OSC sequence in progress. Kept outside `State` so appending
    /// never copies the buffer (an enum payload would be copied on every byte).
    private var buffer: [UInt8] = []

    public init() {
        buffer.reserveCapacity(256)
    }

    public mutating func feed(_ bytes: Data) {
        for byte in bytes {
            consume(byte)
        }
    }

    private mutating func consume(_ byte: UInt8) {
        switch state {
        case .scanning:
            if byte == 0x1B {
                state = .sawESC
            }
        case .sawESC:
            if byte == 0x5D {
                buffer.removeAll(keepingCapacity: true)
                state = .inOSC
            } else if byte == 0x1B {
                state = .sawESC
            } else {
                state = .scanning
            }
        case .inOSC:
            if byte == 0x07 {
                finishOSC(buffer)
                buffer.removeAll(keepingCapacity: true)
                state = .scanning
            } else if byte == 0x1B {
                state = .inOSCSawESC
            } else {
                buffer.append(byte)
                if buffer.count > Self.maxPayload {
                    buffer.removeAll(keepingCapacity: true)
                    state = .scanning
                }
            }
        case .inOSCSawESC:
            if byte == 0x5C {
                finishOSC(buffer)
            }
            buffer.removeAll(keepingCapacity: true)
            state = .scanning
        }
    }

    private mutating func finishOSC(_ buffer: [UInt8]) {
        let prefix: [UInt8] = [0x37, 0x3B]
        guard buffer.starts(with: prefix) else { return }

        let payload = buffer.dropFirst(prefix.count)
        guard let urlString = String(bytes: payload, encoding: .utf8),
              urlString.hasPrefix("file://") else {
            return
        }

        let rest = urlString.dropFirst("file://".count)
        let path: Substring
        if let slash = rest.firstIndex(of: "/") {
            path = rest[slash...]
        } else {
            path = ""
        }

        let rawPath = String(path)
        guard let decodedPath = rawPath.removingPercentEncoding else { return }
        latestCWD = decodedPath
        reportCount += 1
    }
}
