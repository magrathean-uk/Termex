import Foundation
import SwiftData
import Crypto
@preconcurrency import NIOSSH

protocol KnownHostsTrustValidating: Sendable {
    func validate(
        hostname: String,
        port: Int,
        publicKey: NIOSSHPublicKey,
        container: ModelContainer,
        sshfpPolicy: SSHFPPolicy?,
        jumpHosts: [String]
    ) async throws

    /// The key types that are trusted for the endpoint, in the form of the first word of a
    /// public key line. Empty when no key is stored or its type is not known.
    func trustedKeyTypes(hostname: String, port: Int, container: ModelContainer) async -> [String]
}

extension KnownHostsTrustValidating {
    func validate(
        hostname: String,
        port: Int,
        publicKey: NIOSSHPublicKey,
        container: ModelContainer
    ) async throws {
        try await validate(
            hostname: hostname,
            port: port,
            publicKey: publicKey,
            container: container,
            sshfpPolicy: nil,
            jumpHosts: []
        )
    }
}

struct SSHFPRecord: Equatable, Sendable {
    var algorithm: Int
    var fingerprintType: Int
    var fingerprintHex: String
}

protocol SSHFPResolving: Sendable {
    func records(hostname: String) async throws -> [SSHFPRecord]
}

struct SSHFPPolicy: Sendable {
    var resolver: any SSHFPResolving
}

/// What a lookup of the host's SSHFP records says about a key that is not trusted yet. It is
/// shown with the trust question; it never answers it.
enum SSHFPCheckResult: Equatable, Hashable, Sendable {
    /// A DNSSEC-signed record holds the fingerprint of this key.
    case matches
    case noRecord
    /// There are records, but none for this type of key with a SHA-256 fingerprint.
    case notComparable
    case lookupFailed(reason: String)

    var message: String {
        switch self {
        case .matches:
            return "This key matches the host's DNSSEC-signed SSHFP record."
        case .noRecord:
            return "DNS returned no SSHFP record for this host, so the check could not confirm the key."
        case .notComparable:
            return "DNS has SSHFP records for this host, but none that can be compared with this type of key."
        case .lookupFailed(let reason):
            return "The SSHFP check did not work, so DNS has not confirmed the key. \(reason)"
        }
    }
}

enum SSHFPError: LocalizedError, Equatable {
    case mismatch(hostname: String)

    var errorDescription: String? {
        switch self {
        case .mismatch(let hostname):
            return "SSHFP records for \(hostname) do not match the server host key."
        }
    }
}

enum SSHFPResolverError: LocalizedError, Equatable, Sendable {
    case blockedNetwork(hostname: String, reason: String)
    case timedOut(hostname: String)
    case httpStatus(hostname: String, statusCode: Int)
    case dnsStatus(hostname: String, status: Int)
    case dnssecNotAuthenticated(hostname: String)
    case malformedResponse(hostname: String)

    var errorDescription: String? {
        switch self {
        case let .blockedNetwork(hostname, reason):
            return "Could not check SSHFP records for \(hostname): \(reason)"
        case let .timedOut(hostname):
            return "SSHFP lookup for \(hostname) timed out."
        case let .httpStatus(hostname, statusCode):
            return "SSHFP lookup for \(hostname) returned HTTP \(statusCode)."
        case let .dnsStatus(hostname, status):
            return "SSHFP lookup for \(hostname) failed with DNS status \(status)."
        case let .dnssecNotAuthenticated(hostname):
            return "SSHFP records for \(hostname) were not DNSSEC authenticated."
        case let .malformedResponse(hostname):
            return "SSHFP records for \(hostname) could not be parsed."
        }
    }
}

struct DNSOverHTTPSSSHFPResolver: SSHFPResolving {
    private struct Response: Decodable {
        let status: Int
        let ad: Bool
        let answer: [Answer]?

        enum CodingKeys: String, CodingKey {
            case status = "Status"
            case ad = "AD"
            case answer = "Answer"
        }
    }

    private struct Answer: Decodable {
        let type: Int
        let data: String

        enum CodingKeys: String, CodingKey {
            case type = "type"
            case data = "data"
        }
    }

    private let endpoint: URL
    private let timeout: TimeInterval
    private let session: URLSession?

    init(
        endpoint: URL = URL(string: "https://cloudflare-dns.com/dns-query")!,
        timeout: TimeInterval = 4,
        session: URLSession? = nil
    ) {
        self.endpoint = endpoint
        self.timeout = timeout
        self.session = session
    }

    func records(hostname: String) async throws -> [SSHFPRecord] {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "name", value: hostname),
            URLQueryItem(name: "type", value: "SSHFP")
        ]
        guard let url = components?.url else {
            throw SSHFPResolverError.malformedResponse(hostname: hostname)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")

        let activeSession: URLSession
        if let session {
            activeSession = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = timeout
            configuration.timeoutIntervalForResource = max(timeout, 6)
            configuration.waitsForConnectivity = false
            activeSession = URLSession(configuration: configuration)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await activeSession.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw SSHFPResolverError.timedOut(hostname: hostname)
        } catch let error as URLError {
            throw SSHFPResolverError.blockedNetwork(hostname: hostname, reason: error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw SSHFPResolverError.malformedResponse(hostname: hostname)
        }
        guard httpResponse.statusCode == 200 else {
            throw SSHFPResolverError.httpStatus(hostname: hostname, statusCode: httpResponse.statusCode)
        }

        let decoded: Response
        do {
            decoded = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw SSHFPResolverError.malformedResponse(hostname: hostname)
        }

        // Only NOERROR (0) and NXDOMAIN (3) can say that there is no record. A validating resolver
        // reports answers that fail DNSSEC as SERVFAIL, without any answers.
        guard decoded.status == 0 || decoded.status == 3 else {
            throw SSHFPResolverError.dnsStatus(hostname: hostname, status: decoded.status)
        }

        // The answer for an alias also lists the CNAME, which is no SSHFP record: there is
        // nothing to authenticate when the target has none.
        let answers = (decoded.answer ?? []).filter { $0.type == 44 }
        if answers.isEmpty {
            return []
        }
        guard decoded.ad else {
            throw SSHFPResolverError.dnssecNotAuthenticated(hostname: hostname)
        }
        let records = answers.compactMap(Self.record(from:))
        if records.isEmpty {
            throw SSHFPResolverError.malformedResponse(hostname: hostname)
        }
        return records
    }

    private static func record(from answer: Answer) -> SSHFPRecord? {
        let parts = answer.data.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 3,
              let algorithm = Int(parts[0]),
              let fingerprintType = Int(parts[1])
        else {
            return nil
        }
        let fingerprintHex = parts.dropFirst(2).joined().lowercased()
        guard fingerprintHex.allSatisfy(\.isHexDigit) else { return nil }
        return SSHFPRecord(
            algorithm: algorithm,
            fingerprintType: fingerprintType,
            fingerprintHex: fingerprintHex
        )
    }
}

enum KnownHostsError: LocalizedError {
    case keyMismatch(hostname: String, port: Int, expected: String, received: String)
    case trustDenied(hostname: String, port: Int)
    case persistenceFailed(action: String)

    var errorDescription: String? {
        switch self {
        case .keyMismatch(let hostname, let port, let expected, let received):
            return "Host key mismatch for \(hostname):\(port). Expected \(expected), got \(received)."
        case .trustDenied(let hostname, let port):
            return "Host key not trusted for \(hostname):\(port)."
        case .persistenceFailed(let action):
            return "Couldn't \(action) the known host entry."
        }
    }
}

/// A changed key of a host that is reached through jump hosts. Keys are stored by address only,
/// so another server with the same address behind another jump host looks like a changed key.
struct KnownHostsJumpRouteError: LocalizedError {
    let mismatch: KnownHostsError
    let jumpHosts: [String]

    var explanation: String {
        "Termex reached this address through \(jumpHosts.joined(separator: ", then ")). It stores one key for each address and port, so a different server with the same address behind another jump host also causes this message."
    }

    var errorDescription: String? {
        [mismatch.errorDescription, explanation].compactMap { $0 }.joined(separator: " ")
    }
}

actor KnownHostsStore: KnownHostsTrustValidating {
    static let shared = KnownHostsStore()

    /// Where the user is asked about a new key; nil means the app's coordinator.
    private let promptCoordinator: KnownHostsPromptCoordinator?

    init(promptCoordinator: KnownHostsPromptCoordinator? = nil) {
        self.promptCoordinator = promptCoordinator
    }

    /// The key that was last refused as changed, for each endpoint. Its type is needed when the
    /// user accepts that key.
    private var refusedKeys: [KnownHostEndpointKey: KnownHostTrustRequest] = [:]

    struct EndpointResolution {
        let matchedRecord: KnownHostRecord?
        let canonicalRecord: KnownHostRecord?
        let duplicateRecords: [KnownHostRecord]
    }

    func validate(hostname: String, port: Int, publicKey: NIOSSHPublicKey, container: ModelContainer)
        async throws
    {
        try await validate(
            hostname: hostname,
            port: port,
            publicKey: publicKey,
            container: container,
            sshfpPolicy: nil,
            jumpHosts: []
        )
    }

    func validate(
        hostname: String,
        port: Int,
        publicKey: NIOSSHPublicKey,
        container: ModelContainer,
        sshfpPolicy: SSHFPPolicy?,
        jumpHosts: [String]
    )
        async throws
    {
        let (fingerprint, keyType, publicKeyLine) = fingerprintDetails(for: publicKey)
        let trustRequest = KnownHostTrustRequest(
            hostname: hostname,
            port: port,
            fingerprint: fingerprint,
            keyType: keyType,
            publicKeyLine: publicKeyLine,
            jumpHosts: jumpHosts
        )
        try await validate(trustRequest, container: container, sshfpPolicy: sshfpPolicy)
    }

    func validate(_ trustRequest: KnownHostTrustRequest, container: ModelContainer) async throws {
        try await validate(trustRequest, container: container, sshfpPolicy: nil)
    }

    func validate(
        _ trustRequest: KnownHostTrustRequest,
        container: ModelContainer,
        sshfpPolicy: SSHFPPolicy?
    ) async throws {
        // The stored key decides alone. DNS neither replaces it nor blocks a host that has it.
        if try acceptStoredKey(trustRequest, container: container) { return }

        var question = trustRequest
        if let sshfpPolicy {
            question.sshfpResult = try await checkSSHFP(trustRequest, policy: sshfpPolicy)
            // Another connection can have stored a key while the lookup ran.
            if try acceptStoredKey(trustRequest, container: container) { return }
        }

        let prompts: KnownHostsPromptCoordinator
        if let promptCoordinator { prompts = promptCoordinator } else { prompts = await KnownHostsPromptCoordinator.shared }
        let decision = await prompts.requestDecision(for: question)

        guard decision else {
            throw KnownHostsError.trustDenied(hostname: trustRequest.hostname, port: trustRequest.port)
        }

        // Look again after the prompt so another connection can win the TOFU race and
        // persist the same host key before the user taps Trust here. That closes the
        // changed-host-key window without inserting a second conflicting record.
        if try acceptStoredKey(trustRequest, container: container) { return }

        let context = ModelContext(container)
        let record = KnownHostRecord(
            hostname: trustRequest.hostname,
            port: trustRequest.port,
            keyFingerprint: trustRequest.fingerprint,
            keyType: trustRequest.keyType,
            publicKeyLine: trustRequest.publicKeyLine
        )
        context.insert(record)
        do {
            try context.save()
        } catch {
            throw persistenceFailure(action: "save", underlying: error)
        }
    }

    /// The oldest record decides (see `resolveEndpointRecords`), so only its type is worth asking for.
    func trustedKeyTypes(hostname: String, port: Int, container: ModelContainer) -> [String] {
        let context = ModelContext(container)
        guard let records = try? fetchRecords(hostname: hostname, port: port, context: context),
              let record = Self.oldestFirst(records).first
        else {
            return []
        }
        // A key that was accepted from the error screen can lack its type until the next connection.
        let candidates = [record.keyType, record.publicKeyLine?.split(separator: " ").first.map(String.init)]
        guard let keyType = candidates.compactMap({ $0 }).first(where: { Self.sshfpAlgorithm(for: $0) != nil }) else {
            return []
        }
        return [keyType]
    }

    /// The type of the key with this fingerprint, if it was the last one refused as changed here.
    func refusedKeyType(fingerprint: String, hostname: String, port: Int) -> String? {
        let endpoint = KnownHostEndpointKey(hostname: hostname, port: port)
        guard let refused = refusedKeys[endpoint], refused.fingerprint == fingerprint else { return nil }
        return refused.keyType
    }

    func removeEntry(hostname: String, port: Int, container: ModelContainer) throws {
        let context = ModelContext(container)
        let existingRecords: [KnownHostRecord]
        do {
            existingRecords = try fetchRecords(hostname: hostname, port: port, context: context)
        } catch {
            throw persistenceFailure(action: "load", underlying: error)
        }
        if !existingRecords.isEmpty {
            for existing in existingRecords {
                context.delete(existing)
            }
            do {
                try context.save()
            } catch {
                throw persistenceFailure(action: "remove", underlying: error)
            }
        }
    }

    // MARK: - Private Helpers

    /// Returns true when the endpoint has this key, false when it has none, and throws when it has
    /// another one.
    private func acceptStoredKey(_ trustRequest: KnownHostTrustRequest, container: ModelContainer) throws -> Bool {
        let context = ModelContext(container)
        let records: [KnownHostRecord]
        do {
            records = try fetchRecords(
                hostname: trustRequest.hostname,
                port: trustRequest.port,
                context: context
            )
        } catch {
            throw persistenceFailure(action: "load", underlying: error)
        }
        let resolution = Self.resolveEndpointRecords(records, receivedFingerprint: trustRequest.fingerprint)
        if let existing = resolution.matchedRecord {
            try persistResolvedEndpoint(
                resolution,
                keep: existing,
                fingerprint: trustRequest.fingerprint,
                keyType: trustRequest.keyType,
                publicKeyLine: trustRequest.publicKeyLine,
                action: "save",
                context: context
            )
            refusedKeys[trustRequest.endpointKey] = nil
            return true
        }
        guard let existing = resolution.canonicalRecord else { return false }

        refusedKeys[trustRequest.endpointKey] = trustRequest
        let mismatch = KnownHostsError.keyMismatch(
            hostname: trustRequest.hostname,
            port: trustRequest.port,
            expected: existing.keyFingerprint,
            received: trustRequest.fingerprint
        )
        guard trustRequest.jumpHosts.isEmpty else {
            throw KnownHostsJumpRouteError(mismatch: mismatch, jumpHosts: trustRequest.jumpHosts)
        }
        throw mismatch
    }

    /// Every record for the endpoint. Hostnames are case-insensitive (DNS), so the match uses
    /// the same normalisation as `KnownHostEndpointKey`, not the stored spelling.
    private func fetchRecords(hostname: String, port: Int, context: ModelContext) throws -> [KnownHostRecord] {
        let descriptor = FetchDescriptor<KnownHostRecord>(
            predicate: #Predicate { $0.port == port }
        )
        let endpointKey = KnownHostRecord.endpointKey(hostname: hostname, port: port)
        return try context.fetch(descriptor).filter { $0.endpointKey == endpointKey }
    }

    private func persistResolvedEndpoint(
        _ resolution: EndpointResolution,
        keep record: KnownHostRecord,
        fingerprint: String,
        keyType: String,
        publicKeyLine: String?,
        action: String,
        context: ModelContext
    ) throws {
        var needsSave = false
        // The same key in another spelling: a legacy pin without base64 padding gets the padded form.
        if record.keyFingerprint != fingerprint {
            record.keyFingerprint = fingerprint
            needsSave = true
        }
        if record.keyType != keyType {
            record.keyType = keyType
            needsSave = true
        }
        if let publicKeyLine,
           record.publicKeyLine != publicKeyLine {
            record.publicKeyLine = publicKeyLine
            needsSave = true
        }
        for duplicate in resolution.duplicateRecords where duplicate.id != record.id {
            context.delete(duplicate)
            needsSave = true
        }
        guard needsSave else { return }
        do {
            try context.save()
        } catch {
            throw persistenceFailure(action: action, underlying: error)
        }
    }

    private static func oldestFirst(_ records: [KnownHostRecord]) -> [KnownHostRecord] {
        records.sorted {
            if $0.createdAt != $1.createdAt {
                return $0.createdAt < $1.createdAt
            }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    static func resolveEndpointRecords(
        _ records: [KnownHostRecord],
        receivedFingerprint: String
    ) -> EndpointResolution {
        let sortedRecords = oldestFirst(records)

        guard let canonicalRecord = sortedRecords.first else {
            return EndpointResolution(
                matchedRecord: nil,
                canonicalRecord: nil,
                duplicateRecords: []
            )
        }

        let duplicates = sortedRecords.filter { $0.id != canonicalRecord.id }
        if ImportPlan.canonicalFingerprint(canonicalRecord.keyFingerprint)
            == ImportPlan.canonicalFingerprint(receivedFingerprint) {
            return EndpointResolution(
                matchedRecord: canonicalRecord,
                canonicalRecord: canonicalRecord,
                duplicateRecords: duplicates
            )
        }
        return EndpointResolution(
            matchedRecord: nil,
            canonicalRecord: canonicalRecord,
            duplicateRecords: duplicates
        )
    }

    private func fingerprintDetails(for key: NIOSSHPublicKey) -> (String, String, String) {
        let openSSHKey = String(openSSHPublicKey: key)
        let parts = openSSHKey.split(separator: " ")
        let keyType = parts.first.map(String.init) ?? "Unknown"
        guard parts.count > 1,
              let keyData = Data(base64Encoded: String(parts[1])) else {
            return ("Unknown", keyType, openSSHKey)
        }

        let digest = SHA256.hash(data: keyData)
        let fingerprint = "SHA256:\(Data(digest).base64EncodedString())"
        return (fingerprint, keyType, openSSHKey)
    }

    /// Only a record that contradicts the key stops the connection. A lookup that fails or has
    /// nothing to compare leaves the decision to the user, who is told so.
    private func checkSSHFP(_ trustRequest: KnownHostTrustRequest, policy: SSHFPPolicy) async throws -> SSHFPCheckResult {
        let records: [SSHFPRecord]
        do {
            records = try await policy.resolver.records(hostname: trustRequest.hostname)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .lookupFailed(reason: error.localizedDescription)
        }
        guard !records.isEmpty else { return .noRecord }
        guard let algorithm = Self.sshfpAlgorithm(for: trustRequest.keyType),
              let received = Self.sshfpSHA256Hex(fromSHA256Fingerprint: trustRequest.fingerprint)
        else {
            return .notComparable
        }
        let comparable = records.filter { $0.algorithm == algorithm && $0.fingerprintType == 2 }
        guard !comparable.isEmpty else { return .notComparable }
        guard comparable.contains(where: { $0.fingerprintHex.lowercased() == received }) else {
            throw SSHFPError.mismatch(hostname: trustRequest.hostname)
        }
        return .matches
    }

    private func persistenceFailure(action: String, underlying error: Error) -> KnownHostsError {
        Log.sshError("KnownHostsStore \(action) failed: \(String(describing: error))")
        return .persistenceFailed(action: action)
    }

    static func sshfpAlgorithm(for keyType: String) -> Int? {
        switch keyType {
        case "ssh-rsa": return 1
        case "ssh-dss": return 2
        // RFC 6594 has one number for ECDSA, whatever the curve.
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521": return 3
        case "ssh-ed25519": return 4
        default: return nil
        }
    }

    static func sshfpSHA256Hex(fromSHA256Fingerprint fingerprint: String) -> String? {
        guard fingerprint.hasPrefix("SHA256:") else { return nil }
        var base64 = String(fingerprint.dropFirst("SHA256:".count))
        while base64.count % 4 != 0 {
            base64 += "="
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return data.map { String(format: "%02x", $0) }.joined()
    }
}
