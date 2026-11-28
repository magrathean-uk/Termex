import Foundation
import NIOCore

public enum SFTPPacketType: UInt8, Sendable {
    case initialize = 1
    case version = 2
    case open = 3
    case close = 4
    case read = 5
    case write = 6
    case lstat = 7
    case fstat = 8
    case setstat = 9
    case fsetstat = 10
    case opendir = 11
    case readdir = 12
    case remove = 13
    case mkdir = 14
    case rmdir = 15
    case realpath = 16
    case stat = 17
    case rename = 18
    case readlink = 19
    case symlink = 20
    case status = 101
    case handle = 102
    case data = 103
    case name = 104
    case attrs = 105
    case extended = 200
}

public struct SFTPOpenFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let read = SFTPOpenFlags(rawValue: 0x0000_0001)
    public static let write = SFTPOpenFlags(rawValue: 0x0000_0002)
    public static let append = SFTPOpenFlags(rawValue: 0x0000_0004)
    public static let create = SFTPOpenFlags(rawValue: 0x0000_0008)
    public static let truncate = SFTPOpenFlags(rawValue: 0x0000_0010)
    public static let exclusive = SFTPOpenFlags(rawValue: 0x0000_0020)
}

public struct SFTPFileAttributes: Hashable, Sendable {
    public var size: UInt64?
    public var uid: UInt32?
    public var gid: UInt32?
    public var permissions: UInt32?
    public var atime: UInt32?
    public var mtime: UInt32?

    public init(
        size: UInt64? = nil,
        uid: UInt32? = nil,
        gid: UInt32? = nil,
        permissions: UInt32? = nil,
        atime: UInt32? = nil,
        mtime: UInt32? = nil
    ) {
        self.size = size
        self.uid = uid
        self.gid = gid
        self.permissions = permissions
        self.atime = atime
        self.mtime = mtime
    }

    public static let empty = SFTPFileAttributes()

    /// True only when the permissions carry the regular-file type bits;
    /// permission bits without a type count as unknown.
    var isRegularFile: Bool {
        guard let permissions else { return false }
        return permissions & 0o170000 == 0o100000
    }

    static let sizeFlag: UInt32 = 0x0000_0001
    static let uidGidFlag: UInt32 = 0x0000_0002
    static let permissionsFlag: UInt32 = 0x0000_0004
    static let acModTimeFlag: UInt32 = 0x0000_0008
}

public enum SFTPStatusCode: UInt32, Sendable {
    case ok = 0
    case eof = 1
    case noSuchFile = 2
    case permissionDenied = 3
    case failure = 4
    case badMessage = 5
    case noConnection = 6
    case connectionLost = 7
    case operationUnsupported = 8
}

public enum SFTPPacket: Sendable {
    case initialize(version: UInt32)
    case version(version: UInt32, extensions: [String: String] = [:])
    case open(requestID: UInt32, path: String, flags: SFTPOpenFlags, attrs: SFTPFileAttributes)
    case close(requestID: UInt32, handle: Data)
    case read(requestID: UInt32, handle: Data, offset: UInt64, length: UInt32)
    case write(requestID: UInt32, handle: Data, offset: UInt64, data: Data)
    case lstat(requestID: UInt32, path: String)
    case fstat(requestID: UInt32, handle: Data)
    case stat(requestID: UInt32, path: String)
    case setstat(requestID: UInt32, path: String, attrs: SFTPFileAttributes)
    case opendir(requestID: UInt32, path: String)
    case readdir(requestID: UInt32, handle: Data)
    case realpath(requestID: UInt32, path: String)
    case remove(requestID: UInt32, path: String)
    case mkdir(requestID: UInt32, path: String, attrs: SFTPFileAttributes)
    case rmdir(requestID: UInt32, path: String)
    case rename(requestID: UInt32, oldPath: String, newPath: String)
    /// SSH_FXP_EXTENDED: a named vendor request; `payload` is the raw request-specific data.
    case extended(requestID: UInt32, name: String, payload: Data)
    case status(requestID: UInt32, code: SFTPStatusCode, message: String, language: String)
    case handle(requestID: UInt32, handle: Data)
    case data(requestID: UInt32, data: Data)
    case name(requestID: UInt32, items: [SFTPNameItem])
    case attrs(requestID: UInt32, attrs: SFTPFileAttributes)
}

public struct SFTPNameItem: Hashable, Sendable {
    public var filename: String
    public var longname: String
    public var attrs: SFTPFileAttributes

    public init(filename: String, longname: String, attrs: SFTPFileAttributes) {
        self.filename = filename
        self.longname = longname
        self.attrs = attrs
    }
}

public extension SFTPPacket {
    func encode(into buffer: inout ByteBuffer) {
        let lengthIndex = buffer.writerIndex
        buffer.writeInteger(UInt32(0))
        let payloadStart = buffer.writerIndex
        encodePayload(into: &buffer)
        buffer.setInteger(UInt32(buffer.writerIndex - payloadStart), at: lengthIndex)
    }

    static func decode(typeAndPayload buffer: inout ByteBuffer) throws -> SFTPPacket {
        guard let rawType = buffer.readInteger(as: UInt8.self),
              let type = SFTPPacketType(rawValue: rawType)
        else {
            throw SFTPError.invalidPacket
        }

        switch type {
        case .version:
            guard let version = buffer.readInteger(as: UInt32.self) else { throw SFTPError.invalidPacket }
            // Extension name/data pairs follow the version. Extension data may be
            // binary, so it is decoded leniently; a malformed tail is ignored
            // rather than failing the handshake, since extensions are optional.
            var extensions: [String: String] = [:]
            while buffer.readableBytes > 0 {
                guard let name = try? readString(from: &buffer),
                      let data = try? readBinaryString(from: &buffer)
                else { break }
                extensions[name] = String(decoding: data, as: UTF8.self)
            }
            return .version(version: version, extensions: extensions)
        case .status:
            let id = try readRequestID(from: &buffer)
            guard let rawCode = buffer.readInteger(as: UInt32.self),
                  let code = SFTPStatusCode(rawValue: rawCode)
            else {
                throw SFTPError.invalidPacket
            }
            let message = try readString(from: &buffer)
            let language = try readString(from: &buffer)
            return .status(requestID: id, code: code, message: message, language: language)
        case .handle:
            let id = try readRequestID(from: &buffer)
            return .handle(requestID: id, handle: try readBinaryString(from: &buffer))
        case .data:
            let id = try readRequestID(from: &buffer)
            return .data(requestID: id, data: try readBinaryString(from: &buffer))
        case .name:
            let id = try readRequestID(from: &buffer)
            guard let count = buffer.readInteger(as: UInt32.self) else { throw SFTPError.invalidPacket }
            var items: [SFTPNameItem] = []
            // `count` is attacker-controlled; never pre-allocate based on it.
            // The smallest possible NAME item is a few bytes, so cap the reserve
            // to the bytes actually available. The loop still throws cleanly if
            // the payload doesn't contain `count` items.
            items.reserveCapacity(min(Int(count), buffer.readableBytes))
            for _ in 0..<count {
                let filename = try readString(from: &buffer)
                let longname = try readString(from: &buffer)
                let attrs = try SFTPFileAttributes.decode(from: &buffer)
                items.append(SFTPNameItem(filename: filename, longname: longname, attrs: attrs))
            }
            return .name(requestID: id, items: items)
        case .attrs:
            let id = try readRequestID(from: &buffer)
            return .attrs(requestID: id, attrs: try SFTPFileAttributes.decode(from: &buffer))
        default:
            throw SFTPError.unexpectedPacket
        }
    }

    static func decode(framed buffer: inout ByteBuffer) throws -> SFTPPacket? {
        guard let length = buffer.getInteger(at: buffer.readerIndex, as: UInt32.self) else {
            return nil
        }
        let frameLength = Int(length)
        guard frameLength > 0 else {
            throw SFTPError.invalidPacket
        }
        guard buffer.readableBytes >= 4 + frameLength else {
            return nil
        }
        buffer.moveReaderIndex(forwardBy: 4)
        guard var payload = buffer.readSlice(length: frameLength) else {
            throw SFTPError.invalidPacket
        }
        return try decode(typeAndPayload: &payload)
    }

    private func encodePayload(into buffer: inout ByteBuffer) {
        switch self {
        case .initialize(let version):
            buffer.writeInteger(SFTPPacketType.initialize.rawValue)
            buffer.writeInteger(version)
        case .open(let id, let path, let flags, let attrs):
            buffer.writeInteger(SFTPPacketType.open.rawValue)
            buffer.writeInteger(id)
            Self.writeString(path, into: &buffer)
            buffer.writeInteger(flags.rawValue)
            SFTPFileAttributes.encode(attrs, into: &buffer)
        case .close(let id, let handle):
            buffer.writeInteger(SFTPPacketType.close.rawValue)
            buffer.writeInteger(id)
            Self.writeBinaryString(handle, into: &buffer)
        case .read(let id, let handle, let offset, let length):
            buffer.writeInteger(SFTPPacketType.read.rawValue)
            buffer.writeInteger(id)
            Self.writeBinaryString(handle, into: &buffer)
            buffer.writeInteger(offset)
            buffer.writeInteger(length)
        case .write(let id, let handle, let offset, let data):
            buffer.writeInteger(SFTPPacketType.write.rawValue)
            buffer.writeInteger(id)
            Self.writeBinaryString(handle, into: &buffer)
            buffer.writeInteger(offset)
            Self.writeBinaryString(data, into: &buffer)
        case .lstat(let id, let path):
            buffer.writeInteger(SFTPPacketType.lstat.rawValue)
            buffer.writeInteger(id)
            Self.writeString(path, into: &buffer)
        case .fstat(let id, let handle):
            buffer.writeInteger(SFTPPacketType.fstat.rawValue)
            buffer.writeInteger(id)
            Self.writeBinaryString(handle, into: &buffer)
        case .stat(let id, let path):
            buffer.writeInteger(SFTPPacketType.stat.rawValue)
            buffer.writeInteger(id)
            Self.writeString(path, into: &buffer)
        case .setstat(let id, let path, let attrs):
            buffer.writeInteger(SFTPPacketType.setstat.rawValue)
            buffer.writeInteger(id)
            Self.writeString(path, into: &buffer)
            SFTPFileAttributes.encode(attrs, into: &buffer)
        case .opendir(let id, let path):
            buffer.writeInteger(SFTPPacketType.opendir.rawValue)
            buffer.writeInteger(id)
            Self.writeString(path, into: &buffer)
        case .readdir(let id, let handle):
            buffer.writeInteger(SFTPPacketType.readdir.rawValue)
            buffer.writeInteger(id)
            Self.writeBinaryString(handle, into: &buffer)
        case .realpath(let id, let path):
            buffer.writeInteger(SFTPPacketType.realpath.rawValue)
            buffer.writeInteger(id)
            Self.writeString(path, into: &buffer)
        case .remove(let id, let path):
            buffer.writeInteger(SFTPPacketType.remove.rawValue)
            buffer.writeInteger(id)
            Self.writeString(path, into: &buffer)
        case .mkdir(let id, let path, let attrs):
            buffer.writeInteger(SFTPPacketType.mkdir.rawValue)
            buffer.writeInteger(id)
            Self.writeString(path, into: &buffer)
            SFTPFileAttributes.encode(attrs, into: &buffer)
        case .rmdir(let id, let path):
            buffer.writeInteger(SFTPPacketType.rmdir.rawValue)
            buffer.writeInteger(id)
            Self.writeString(path, into: &buffer)
        case .rename(let id, let oldPath, let newPath):
            buffer.writeInteger(SFTPPacketType.rename.rawValue)
            buffer.writeInteger(id)
            Self.writeString(oldPath, into: &buffer)
            Self.writeString(newPath, into: &buffer)
        case .extended(let id, let name, let payload):
            buffer.writeInteger(SFTPPacketType.extended.rawValue)
            buffer.writeInteger(id)
            Self.writeString(name, into: &buffer)
            buffer.writeBytes(payload)
        case .version, .status, .handle, .data, .name, .attrs:
            preconditionFailure("Server-to-client packet cannot be encoded by SFTP client")
        }
    }

    static func writeString(_ string: String, into buffer: inout ByteBuffer) {
        let data = Data(string.utf8)
        writeBinaryString(data, into: &buffer)
    }

    static func writeBinaryString(_ data: Data, into buffer: inout ByteBuffer) {
        buffer.writeInteger(UInt32(data.count))
        buffer.writeBytes(data)
    }

    static func readString(from buffer: inout ByteBuffer) throws -> String {
        let data = try readBinaryString(from: &buffer)
        guard let value = String(data: data, encoding: .utf8) else {
            throw SFTPError.invalidPacket
        }
        return value
    }

    static func readBinaryString(from buffer: inout ByteBuffer) throws -> Data {
        guard let length = buffer.readInteger(as: UInt32.self),
              let bytes = buffer.readBytes(length: Int(length))
        else {
            throw SFTPError.invalidPacket
        }
        return Data(bytes)
    }

    private static func readRequestID(from buffer: inout ByteBuffer) throws -> UInt32 {
        guard let id = buffer.readInteger(as: UInt32.self) else {
            throw SFTPError.invalidPacket
        }
        return id
    }
}

public extension SFTPFileAttributes {
    static func encode(_ attrs: SFTPFileAttributes, into buffer: inout ByteBuffer) {
        var flags: UInt32 = 0
        if attrs.size != nil { flags |= sizeFlag }
        if attrs.uid != nil || attrs.gid != nil { flags |= uidGidFlag }
        if attrs.permissions != nil { flags |= permissionsFlag }
        if attrs.atime != nil || attrs.mtime != nil { flags |= acModTimeFlag }

        buffer.writeInteger(flags)
        if let size = attrs.size {
            buffer.writeInteger(size)
        }
        if flags & uidGidFlag != 0 {
            buffer.writeInteger(attrs.uid ?? 0)
            buffer.writeInteger(attrs.gid ?? 0)
        }
        if let permissions = attrs.permissions {
            buffer.writeInteger(permissions)
        }
        if flags & acModTimeFlag != 0 {
            buffer.writeInteger(attrs.atime ?? 0)
            buffer.writeInteger(attrs.mtime ?? 0)
        }
    }

    static func decode(from buffer: inout ByteBuffer) throws -> SFTPFileAttributes {
        guard let flags = buffer.readInteger(as: UInt32.self) else {
            throw SFTPError.invalidPacket
        }

        var attrs = SFTPFileAttributes.empty
        if flags & sizeFlag != 0 {
            guard let size = buffer.readInteger(as: UInt64.self) else { throw SFTPError.invalidPacket }
            attrs.size = size
        }
        if flags & uidGidFlag != 0 {
            guard let uid = buffer.readInteger(as: UInt32.self),
                  let gid = buffer.readInteger(as: UInt32.self)
            else {
                throw SFTPError.invalidPacket
            }
            attrs.uid = uid
            attrs.gid = gid
        }
        if flags & permissionsFlag != 0 {
            guard let permissions = buffer.readInteger(as: UInt32.self) else { throw SFTPError.invalidPacket }
            attrs.permissions = permissions
        }
        if flags & acModTimeFlag != 0 {
            guard let atime = buffer.readInteger(as: UInt32.self),
                  let mtime = buffer.readInteger(as: UInt32.self)
            else {
                throw SFTPError.invalidPacket
            }
            attrs.atime = atime
            attrs.mtime = mtime
        }
        return attrs
    }
}
