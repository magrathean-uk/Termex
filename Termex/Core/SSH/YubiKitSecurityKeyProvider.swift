import Foundation
import CryptoKit
import SSHCore

#if canImport(YubiKit)
import YubiKit
#endif

enum SecurityKeySignProviderFactory {
    static var isCTAPAvailable: Bool {
        if ProcessInfo.processInfo.environment["TERMEX_FAKE_FIDO_SIGNER"] == "1" {
            return true
        }
        #if canImport(YubiKit)
        return true
        #else
        return false
        #endif
    }

    static func makeProvider() -> (any OpenSSHSecurityKeySignProvider)? {
        if ProcessInfo.processInfo.environment["TERMEX_FAKE_FIDO_SIGNER"] == "1" {
            return FakeOpenSSHSecurityKeySignProvider()
        }
        #if canImport(YubiKit)
        return YubiKitSecurityKeySignProvider()
        #else
        return nil
        #endif
    }
}

actor FakeOpenSSHSecurityKeySignProvider: OpenSSHSecurityKeySignProvider {
    private var counter: UInt32 = 1

    func sign(_ request: OpenSSHSecurityKeySignRequest) async throws -> OpenSSHSecurityKeySignResponse {
        var payload = request.message
        payload.append(request.keyHandle)
        payload.append(Data(request.application.utf8))
        let digest = Data(SHA256.hash(data: payload))
        let material: OpenSSHSecurityKeySignatureMaterial
        switch request.algorithm {
        case .ed25519:
            material = .ed25519(digest + digest)
        case .ecdsaP256:
            material = .ecdsaP256RawRS(digest + digest)
        }
        defer { counter += 1 }
        return OpenSSHSecurityKeySignResponse(signature: material, flags: 0x01, counter: counter)
    }
}

#if canImport(YubiKit)
actor YubiKitSecurityKeySignProvider: OpenSSHSecurityKeySignProvider {
    func sign(_ request: OpenSSHSecurityKeySignRequest) async throws -> OpenSSHSecurityKeySignResponse {
        #if os(macOS)
        let connection = try await HIDFIDOConnection.makeConnection()
        do {
            let response = try await sign(request, connection: connection)
            await connection.close(error: nil)
            return response
        } catch {
            await connection.close(error: error)
            throw error
        }
        #else
        let connection = try await makeSmartCardConnection()
        do {
            let response = try await sign(request, connection: connection)
            await connection.close(error: nil)
            return response
        } catch {
            await connection.close(error: error)
            throw error
        }
        #endif
    }

    #if os(iOS)
    private func makeSmartCardConnection() async throws -> any SmartCardConnection {
        try await withThrowingTaskGroup(of: (any SmartCardConnection).self) { group in
            group.addTask {
                try await WiredSmartCardConnection.makeConnection()
            }
            group.addTask {
                try await NFCSmartCardConnection(
                    alertMessage: "Hold your YubiKey near this iPhone to sign the SSH challenge."
                )
            }
            guard let connection = try await group.next() else {
                throw YubiKitSecurityKeyError.noConnection
            }
            group.cancelAll()
            return connection
        }
    }
    #endif

    private func sign(
        _ request: OpenSSHSecurityKeySignRequest,
        connection: any FIDOConnection
    ) async throws -> OpenSSHSecurityKeySignResponse {
        let session = try await CTAP2.Session.makeSession(connection: connection)
        return try await sign(request, session: session)
    }

    private func sign(
        _ request: OpenSSHSecurityKeySignRequest,
        connection: any SmartCardConnection
    ) async throws -> OpenSSHSecurityKeySignResponse {
        let session = try await CTAP2.Session.makeSession(connection: connection)
        return try await sign(request, session: session)
    }

    private func sign(
        _ request: OpenSSHSecurityKeySignRequest,
        session: CTAP2.Session
    ) async throws -> OpenSSHSecurityKeySignResponse {
        let digest = SHA256.hash(data: request.message)
        let parameters = CTAP2.GetAssertion.Parameters(
            rpId: request.application,
            clientDataHash: Data(digest),
            allowList: [WebAuthn.CredentialDescriptor(id: request.keyHandle)],
            up: request.flags.contains(.userPresenceRequired),
            uv: request.flags.contains(.userVerificationRequired) ? true : nil
        )
        let assertion = try await session.getAssertion(parameters: parameters).value
        try validate(assertion: assertion, application: request.application)

        return OpenSSHSecurityKeySignResponse(
            signature: try signatureMaterial(from: assertion.signature, algorithm: request.algorithm),
            flags: assertion.authenticatorData.flags.rawValue,
            counter: assertion.authenticatorData.signCount
        )
    }

    private func validate(assertion: CTAP2.GetAssertion.Response, application: String) throws {
        let expected = Data(SHA256.hash(data: Data(application.utf8)))
        guard assertion.authenticatorData.rpIdHash == expected else {
            throw YubiKitSecurityKeyError.rpIDMismatch
        }
    }

    private func signatureMaterial(
        from signature: Data,
        algorithm: OpenSSHSecurityKeyAlgorithm
    ) throws -> OpenSSHSecurityKeySignatureMaterial {
        switch algorithm {
        case .ed25519:
            guard signature.count == 64 else {
                throw YubiKitSecurityKeyError.invalidSignature
            }
            return .ed25519(signature)
        case .ecdsaP256:
            if signature.count == 64 {
                return .ecdsaP256RawRS(signature)
            }
            return .ecdsaP256RawRS(try ECDSADERSignature.decodeRawRS(signature, partSize: 32))
        }
    }
}

enum YubiKitSecurityKeyError: LocalizedError {
    case noConnection
    case invalidSignature
    case rpIDMismatch

    var errorDescription: String? {
        switch self {
        case .noConnection:
            "No YubiKey connection was available for FIDO signing."
        case .invalidSignature:
            "YubiKey returned a signature Termex could not encode for OpenSSH."
        case .rpIDMismatch:
            "YubiKey returned authenticator data for a different SSH application."
        }
    }
}

private enum ECDSADERSignature {
    static func decodeRawRS(_ data: Data, partSize: Int) throws -> Data {
        var index = 0
        guard readByte(data, &index) == 0x30 else {
            throw YubiKitSecurityKeyError.invalidSignature
        }
        let sequenceLength = try readLength(data, &index)
        guard index + sequenceLength == data.count else {
            throw YubiKitSecurityKeyError.invalidSignature
        }
        let r = try readInteger(data, &index, partSize: partSize)
        let s = try readInteger(data, &index, partSize: partSize)
        guard index == data.count else {
            throw YubiKitSecurityKeyError.invalidSignature
        }
        return r + s
    }

    private static func readInteger(_ data: Data, _ index: inout Int, partSize: Int) throws -> Data {
        guard readByte(data, &index) == 0x02 else {
            throw YubiKitSecurityKeyError.invalidSignature
        }
        let length = try readLength(data, &index)
        guard index + length <= data.count else {
            throw YubiKitSecurityKeyError.invalidSignature
        }
        let raw = Data(data[index..<(index + length)])
        index += length
        return try normalizeInteger(raw, partSize: partSize)
    }

    private static func normalizeInteger(_ data: Data, partSize: Int) throws -> Data {
        var value = Array(data)
        while value.count > 1, value.first == 0 {
            value.removeFirst()
        }
        guard value.count <= partSize else {
            throw YubiKitSecurityKeyError.invalidSignature
        }
        return Data(repeating: 0, count: partSize - value.count) + Data(value)
    }

    private static func readLength(_ data: Data, _ index: inout Int) throws -> Int {
        let first = readByte(data, &index)
        if first < 0x80 {
            return Int(first)
        }
        let byteCount = Int(first & 0x7f)
        guard byteCount > 0, byteCount <= 2, index + byteCount <= data.count else {
            throw YubiKitSecurityKeyError.invalidSignature
        }
        var length = 0
        for _ in 0..<byteCount {
            length = (length << 8) | Int(readByte(data, &index))
        }
        return length
    }

    private static func readByte(_ data: Data, _ index: inout Int) -> UInt8 {
        guard index < data.count else { return 0 }
        defer { index += 1 }
        return data[index]
    }
}
#endif
