import SwiftData

enum TermexModelSchemas {
    static let syncedModelTypes: [any PersistentModel.Type] = [
        ServerProfile.self,
        KeyRecord.self,
        CertificateRecord.self,
        Workplace.self,
        Snippet.self,
    ]

    static let localModelTypes: [any PersistentModel.Type] = [
        KnownHostRecord.self,
        TransferRecord.self,
        SessionLogEntry.self,
    ]

    static let synced = Schema(syncedModelTypes)
    static let local = Schema(localModelTypes)
    static let all = Schema(syncedModelTypes + localModelTypes)
}

extension Array where Element == any PersistentModel.Type {
    func containsType<T: PersistentModel>(_ type: T.Type) -> Bool {
        contains { ObjectIdentifier($0) == ObjectIdentifier(type) }
    }
}
