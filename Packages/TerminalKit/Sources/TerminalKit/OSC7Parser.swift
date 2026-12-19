import Foundation

/// Streams terminal bytes and records the most recent OSC 7 cwd payload.
public struct OSC7Parser {
    public private(set) var latestCWD: String?
    /// Number of valid OSC 7 reports seen, including repeats of the same path.
    public private(set) var reportCount = 0

    private enum State {
        case scanning
        case sawESC
        case inOSC(buffer: [UInt8])
        case inOSCSawESC(buffer: [UInt8])
    }

    private var state: State = .scanning

    public init() {}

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
                state = .inOSC(buffer: [])
            } else if byte == 0x1B {
                state = .sawESC
            } else {
                state = .scanning
            }
        case .inOSC(var buffer):
            if byte == 0x07 {
                finishOSC(buffer)
                state = .scanning
            } else if byte == 0x1B {
                state = .inOSCSawESC(buffer: buffer)
            } else {
                buffer.append(byte)
                state = buffer.count > 4096 ? .scanning : .inOSC(buffer: buffer)
            }
        case .inOSCSawESC(let buffer):
            if byte == 0x5C {
                finishOSC(buffer)
            }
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
