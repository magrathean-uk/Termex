import Foundation
import NIOCore
@preconcurrency import NIOSSH

public enum OpenSSHSecurityKeyDirectSignError: LocalizedError {
    case unsupportedKeyType
    case invalidKeyData
    case invalidSignatureBlob
    case signingTimedOut

    public var errorDescription: String? {
        switch self {
        case .unsupportedKeyType:
            return "Unsupported OpenSSH security-key type."
        case .invalidKeyData:
            return "OpenSSH security-key data is invalid."
        case .invalidSignatureBlob:
            return "OpenSSH security-key signature data is invalid."
        case .signingTimedOut:
            return "Timed out waiting for the security key to sign."
        }
    }
}

public enum OpenSSHSecurityKeyNIOSSHBridge {
    public static func registerAlgorithms() {
        NIOSSHAlgorithms.register(
            publicKey: OpenSSHEd25519SecurityPublicKey.self,
            signature: OpenSSHEd25519SecuritySignature.self
        )
        NIOSSHAlgorithms.register(
            publicKey: OpenSSHECDSAP256SecurityPublicKey.self,
            signature: OpenSSHECDSAP256SecuritySignature.self
        )
    }

    public static func privateKey(
        keyInfo: OpenSSHSecurityKeyInfo,
        provider: any OpenSSHSecurityKeySignProvider
    ) throws -> NIOSSHPrivateKey {
        registerAlgorithms()
        switch keyInfo.algorithm {
        case .ed25519:
            guard keyInfo.publicKey.count == 32 else {
                throw OpenSSHSecurityKeyDirectSignError.invalidKeyData
            }
            return NIOSSHPrivateKey(custom: OpenSSHEd25519SecurityPrivateKey(keyInfo: keyInfo, provider: provider))
        case .ecdsaP256:
            guard keyInfo.curveName == "nistp256", keyInfo.publicKey.count == 65 else {
                throw OpenSSHSecurityKeyDirectSignError.invalidKeyData
            }
            return NIOSSHPrivateKey(custom: OpenSSHECDSAP256SecurityPrivateKey(keyInfo: keyInfo, provider: provider))
        case .none:
            throw OpenSSHSecurityKeyDirectSignError.unsupportedKeyType
        }
    }
}

public extension OpenSSHPrivateKeyParser {
    static func securityKeyPrivateKey(
        _ data: Data,
        passphrase: String?,
        provider: any OpenSSHSecurityKeySignProvider
    ) throws -> NIOSSHPrivateKey {
        let keyInfo = try securityKeyInfo(data, passphrase: passphrase)
        return try OpenSSHSecurityKeyNIOSSHBridge.privateKey(keyInfo: keyInfo, provider: provider)
    }
}

private struct OpenSSHEd25519SecurityPrivateKey: NIOSSHPrivateKeyProtocol {
    static let keyPrefix = "sk-ssh-ed25519@openssh.com"

    let keyInfo: OpenSSHSecurityKeyInfo
    let provider: any OpenSSHSecurityKeySignProvider
    /// The user has to touch the key, so it must not sign on the event loop.
    var signingMayBlock: Bool { true }

    var publicKey: any NIOSSHPublicKeyProtocol {
        OpenSSHEd25519SecurityPublicKey(publicKey: keyInfo.publicKey, application: keyInfo.application)
    }

    func signature<D: DataProtocol>(for data: D) throws -> any NIOSSHSignatureProtocol {
        let wire = try blockingSecurityKeySign(keyInfo: keyInfo, provider: provider, message: Data(openSSHBytes: data))
        return try OpenSSHEd25519SecuritySignature(wireSignature: wire)
    }
}

private struct OpenSSHECDSAP256SecurityPrivateKey: NIOSSHPrivateKeyProtocol {
    static let keyPrefix = "sk-ecdsa-sha2-nistp256@openssh.com"

    let keyInfo: OpenSSHSecurityKeyInfo
    let provider: any OpenSSHSecurityKeySignProvider
    /// The user has to touch the key, so it must not sign on the event loop.
    var signingMayBlock: Bool { true }

    var publicKey: any NIOSSHPublicKeyProtocol {
        OpenSSHECDSAP256SecurityPublicKey(
            curveName: keyInfo.curveName ?? "nistp256",
            publicKey: keyInfo.publicKey,
            application: keyInfo.application
        )
    }

    func signature<D: DataProtocol>(for data: D) throws -> any NIOSSHSignatureProtocol {
        let wire = try blockingSecurityKeySign(keyInfo: keyInfo, provider: provider, message: Data(openSSHBytes: data))
        return try OpenSSHECDSAP256SecuritySignature(wireSignature: wire)
    }
}

public struct OpenSSHEd25519SecurityPublicKey: NIOSSHPublicKeyProtocol {
    public static let publicKeyPrefix = "sk-ssh-ed25519@openssh.com"

    public let publicKey: Data
    public let application: String

    public var rawRepresentation: Data {
        var data = Data()
        data.appendOpenSSHString(publicKey)
        data.appendOpenSSHString(Data(application.utf8))
        return data
    }

    public init(publicKey: Data, application: String) {
        self.publicKey = publicKey
        self.application = application
    }

    public func isValidSignature<D: DataProtocol>(_ signature: any NIOSSHSignatureProtocol, for data: D) -> Bool {
        false
    }

    public func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeOpenSSHString(publicKey) + buffer.writeOpenSSHString(Data(application.utf8))
    }

    public static func read(from buffer: inout ByteBuffer) throws -> Self {
        guard let publicKey = buffer.readOpenSSHString(),
              let application = buffer.readOpenSSHStringAsString()
        else {
            throw OpenSSHSecurityKeyDirectSignError.invalidKeyData
        }
        return Self(publicKey: publicKey, application: application)
    }
}

public struct OpenSSHECDSAP256SecurityPublicKey: NIOSSHPublicKeyProtocol {
    public static let publicKeyPrefix = "sk-ecdsa-sha2-nistp256@openssh.com"

    public let curveName: String
    public let publicKey: Data
    public let application: String

    public var rawRepresentation: Data {
        var data = Data()
        data.appendOpenSSHString(Data(curveName.utf8))
        data.appendOpenSSHString(publicKey)
        data.appendOpenSSHString(Data(application.utf8))
        return data
    }

    public init(curveName: String, publicKey: Data, application: String) {
        self.curveName = curveName
        self.publicKey = publicKey
        self.application = application
    }

    public func isValidSignature<D: DataProtocol>(_ signature: any NIOSSHSignatureProtocol, for data: D) -> Bool {
        false
    }

    public func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeOpenSSHString(Data(curveName.utf8))
            + buffer.writeOpenSSHString(publicKey)
            + buffer.writeOpenSSHString(Data(application.utf8))
    }

    public static func read(from buffer: inout ByteBuffer) throws -> Self {
        guard let curveName = buffer.readOpenSSHStringAsString(),
              let publicKey = buffer.readOpenSSHString(),
              let application = buffer.readOpenSSHStringAsString()
        else {
            throw OpenSSHSecurityKeyDirectSignError.invalidKeyData
        }
        return Self(curveName: curveName, publicKey: publicKey, application: application)
    }
}

public struct OpenSSHEd25519SecuritySignature: NIOSSHSignatureProtocol {
    public static let signaturePrefix = "sk-ssh-ed25519@openssh.com"

    public let signature: Data
    public let flags: UInt8
    public let counter: UInt32

    public var rawRepresentation: Data {
        var data = Data()
        data.appendOpenSSHString(signature)
        data.append(flags)
        data.appendUInt32(counter)
        return data
    }

    public init(signature: Data, flags: UInt8, counter: UInt32) {
        self.signature = signature
        self.flags = flags
        self.counter = counter
    }

    init(wireSignature: Data) throws {
        var buffer = ByteBuffer(data: wireSignature)
        guard buffer.readOpenSSHStringAsString() == Self.signaturePrefix,
              let signature = buffer.readOpenSSHString(),
              let flags = buffer.readInteger(as: UInt8.self),
              let counter = buffer.readInteger(as: UInt32.self),
              buffer.readableBytes == 0
        else {
            throw OpenSSHSecurityKeyDirectSignError.invalidSignatureBlob
        }
        self.init(signature: signature, flags: flags, counter: counter)
    }

    public func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeOpenSSHString(signature)
            + buffer.writeInteger(flags)
            + buffer.writeInteger(counter)
    }

    public static func read(from buffer: inout ByteBuffer) throws -> Self {
        guard let signature = buffer.readOpenSSHString(),
              let flags = buffer.readInteger(as: UInt8.self),
              let counter = buffer.readInteger(as: UInt32.self)
        else {
            throw OpenSSHSecurityKeyDirectSignError.invalidSignatureBlob
        }
        return Self(signature: signature, flags: flags, counter: counter)
    }
}

public struct OpenSSHECDSAP256SecuritySignature: NIOSSHSignatureProtocol {
    public static let signaturePrefix = "sk-ecdsa-sha2-nistp256@openssh.com"

    public let signature: Data
    public let flags: UInt8
    public let counter: UInt32

    public var rawRepresentation: Data {
        var data = Data()
        data.appendOpenSSHString(signature)
        data.append(flags)
        data.appendUInt32(counter)
        return data
    }

    public init(signature: Data, flags: UInt8, counter: UInt32) {
        self.signature = signature
        self.flags = flags
        self.counter = counter
    }

    init(wireSignature: Data) throws {
        var buffer = ByteBuffer(data: wireSignature)
        guard buffer.readOpenSSHStringAsString() == Self.signaturePrefix,
              let signature = buffer.readOpenSSHString(),
              let flags = buffer.readInteger(as: UInt8.self),
              let counter = buffer.readInteger(as: UInt32.self),
              buffer.readableBytes == 0
        else {
            throw OpenSSHSecurityKeyDirectSignError.invalidSignatureBlob
        }
        self.init(signature: signature, flags: flags, counter: counter)
    }

    public func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeOpenSSHString(signature)
            + buffer.writeInteger(flags)
            + buffer.writeInteger(counter)
    }

    public static func read(from buffer: inout ByteBuffer) throws -> Self {
        guard let signature = buffer.readOpenSSHString(),
              let flags = buffer.readInteger(as: UInt8.self),
              let counter = buffer.readInteger(as: UInt32.self)
        else {
            throw OpenSSHSecurityKeyDirectSignError.invalidSignatureBlob
        }
        return Self(signature: signature, flags: flags, counter: counter)
    }
}

private func blockingSecurityKeySign(
    keyInfo: OpenSSHSecurityKeyInfo,
    provider: any OpenSSHSecurityKeySignProvider,
    message: Data
) throws -> Data {
    let resultBox = SecurityKeySignResultBox()
    let semaphore = DispatchSemaphore(value: 0)
    let signer = OpenSSHSecurityKeyChallengeSigner(keyInfo: keyInfo, provider: provider)

    // Sync→async bridge: the caller is sync (NIO-SSH plumbing) and uses a
    // `DispatchSemaphore` to block. `Task.detached` is correct here because
    // (a) we are not in an async context, so a regular `Task {}` would still
    // be unstructured; (b) we deliberately do NOT want to inherit the
    // (non-existent) caller's cancellation — the semaphore wait below is the
    // only timeout that applies.
    Task.detached(priority: .userInitiated) {
        do {
            resultBox.set(.success(try await signer.sign(message: message)))
        } catch {
            resultBox.set(.failure(error))
        }
        semaphore.signal()
    }

    guard semaphore.wait(timeout: .now() + 60) == .success else {
        throw OpenSSHSecurityKeyDirectSignError.signingTimedOut
    }
    return try resultBox.result().get()
}

private final class SecurityKeySignResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: Result<Data, any Error>?

    func set(_ result: Result<Data, any Error>) {
        lock.lock()
        storedResult = result
        lock.unlock()
    }

    func result() throws -> Result<Data, any Error> {
        lock.lock()
        defer { lock.unlock() }
        guard let storedResult else {
            throw OpenSSHSecurityKeyDirectSignError.invalidSignatureBlob
        }
        return storedResult
    }
}

private extension Data {
    init<D: DataProtocol>(openSSHBytes bytes: D) {
        self.init()
        for region in bytes.regions {
            append(contentsOf: region)
        }
    }

    mutating func appendOpenSSHString(_ value: Data) {
        appendUInt32(UInt32(value.count))
        append(value)
    }

    mutating func appendUInt32(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xff))
        append(UInt8((value >> 16) & 0xff))
        append(UInt8((value >> 8) & 0xff))
        append(UInt8(value & 0xff))
    }
}

private extension ByteBuffer {
    mutating func writeOpenSSHString(_ data: Data) -> Int {
        writeInteger(UInt32(data.count)) + writeBytes(data)
    }

    mutating func readOpenSSHString() -> Data? {
        guard let length = readInteger(as: UInt32.self) else { return nil }
        return readData(length: Int(length))
    }

    mutating func readOpenSSHStringAsString() -> String? {
        guard let data = readOpenSSHString() else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
