import Foundation
import SwiftData

/// The saved records that a connection is built from. `ModelContext` is the only source in the app.
/// The tests use another one to make a read fail.
protocol ConnectionRecordSource {
    func fetchConnectionKeys() throws -> [KeyRecord]
    func fetchConnectionCertificates() throws -> [CertificateRecord]
    func fetchConnectionServers() throws -> [ServerProfile]
    func fetchConnectionServer(id: UUID) throws -> ServerProfile?
}

extension ModelContext: ConnectionRecordSource {
    func fetchConnectionKeys() throws -> [KeyRecord] {
        try fetch(FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)]))
    }

    func fetchConnectionCertificates() throws -> [CertificateRecord] {
        try fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)]))
    }

    func fetchConnectionServers() throws -> [ServerProfile] {
        try fetch(FetchDescriptor<ServerProfile>())
    }

    func fetchConnectionServer(id: UUID) throws -> ServerProfile? {
        try fetch(FetchDescriptor<ServerProfile>(predicate: #Predicate { $0.id == id })).first
    }
}

extension ConnectionRecordSource {
    /// The stored keys and certificates, by name.
    func savedCredentials() throws -> (keys: [KeyRecord], certificates: [UUID: CertificateRecord]) {
        let keys = try reading(.keys) { try fetchConnectionKeys() }
        let certificates = try reading(.certificates) { try fetchConnectionCertificates() }
        return (keys, Dictionary(certificates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    func savedServers() throws -> [ServerProfile] {
        try reading(.servers) { try fetchConnectionServers() }
    }

    /// Nil only when the store was read and has no such server.
    func savedServer(id: UUID) throws -> ServerProfile? {
        try reading(.servers) { try fetchConnectionServer(id: id) }
    }

    private func reading<Value>(
        _ records: ConnectionStoreReadError.Records,
        _ fetch: () throws -> Value
    ) throws -> Value {
        do {
            return try fetch()
        } catch {
            throw ConnectionStoreReadError(records: records, underlying: error)
        }
    }
}

/// The app's own store could not be read. It says nothing about whether a record exists, so it must
/// not look like a missing key or a deleted jump host.
struct ConnectionStoreReadError: LocalizedError {
    enum Records: String {
        case keys
        case certificates
        case servers
    }

    let records: Records
    let underlying: any Error

    var errorDescription: String? {
        "Termex could not read its saved \(records.rawValue)."
    }
}
