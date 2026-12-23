import Foundation

/// Streams terminal bytes and records the most recent OSC 7 cwd payload.
public struct OSC7Parser {
    public private(set) var latestCWD: String?
    /// Number of valid OSC 7 reports seen, including repeats of the same path.
    public private(set) var reportCount = 0
    /// Host name in the most recent report, lower case; empty when the report named none. It is printed text
    /// like the path, so it can be forged: good for noticing a second ssh, not as proof of anything.
    public private(set) var latestHost: String?
    /// Host name in the first report since the start or the last `forgetFirstHost()`.
    public private(set) var firstHost: String?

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
        feed(Array(bytes)[...])
    }

    public mutating func feed(_ bytes: ArraySlice<UInt8>) {
        var index = bytes.startIndex
        while index < bytes.endIndex {
            if state == .scanning {
                // Nothing before the next ESC can start a report.
                guard let escape = bytes[index...].firstIndex(of: 0x1B) else { return }
                index = escape
            }
            consume(bytes[index])
            index += 1
        }
    }

    /// The next report names the host to compare with again, as after a new connection.
    public mutating func forgetFirstHost() {
        firstHost = nil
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
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        let rawPath = String(rest[slash...])
        guard let decodedPath = rawPath.removingPercentEncoding else { return }
        let host = rest[..<slash].lowercased()
        latestCWD = decodedPath
        latestHost = host
        if firstHost == nil { firstHost = host }
        reportCount += 1
    }
}
