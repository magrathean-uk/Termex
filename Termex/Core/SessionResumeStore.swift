import Foundation

enum ResumeDisposition: Codable, Hashable {
    case none
    case direct
    case tmux(serverID: UUID, workspaceID: UUID?, sessionName: String?)

    private enum CodingKeys: String, CodingKey {
        case kind
        case serverID
        case workspaceID
        case sessionName
    }

    private enum Kind: String, Codable {
        case none
        case direct
        case tmux
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let rawValue = try? container.decode(String.self)
        {
            switch rawValue {
            case "none", "automatic":
                self = .none
            case "direct", "server", "workspace":
                self = .direct
            default:
                self = .none
            }
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .none:
            self = .none
        case .direct:
            self = .direct
        case .tmux:
            self = .tmux(
                serverID: try container.decode(UUID.self, forKey: .serverID),
                workspaceID: try container.decodeIfPresent(UUID.self, forKey: .workspaceID),
                sessionName: try container.decodeIfPresent(String.self, forKey: .sessionName)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try container.encode(Kind.none, forKey: .kind)
        case .direct:
            try container.encode(Kind.direct, forKey: .kind)
        case .tmux(let serverID, let workspaceID, let sessionName):
            try container.encode(Kind.tmux, forKey: .kind)
            try container.encode(serverID, forKey: .serverID)
            try container.encodeIfPresent(workspaceID, forKey: .workspaceID)
            try container.encodeIfPresent(sessionName, forKey: .sessionName)
        }
    }
}

struct ResumeTarget: Codable, Hashable {
    var serverIDs: [UUID]
    var primaryServerID: UUID?
    var disposition: ResumeDisposition
    var expectsPersistentTmux: Bool
    var lastUpdatedAt: Date

    init(
        serverIDs: [UUID],
        primaryServerID: UUID?,
        expectsPersistentTmux: Bool,
        lastUpdatedAt: Date
    ) {
        self.init(
            serverIDs: serverIDs,
            primaryServerID: primaryServerID,
            disposition: ResumeTarget.defaultDisposition(
                serverIDs: serverIDs,
                primaryServerID: primaryServerID,
                expectsPersistentTmux: expectsPersistentTmux
            ),
            expectsPersistentTmux: expectsPersistentTmux,
            lastUpdatedAt: lastUpdatedAt
        )
    }

    init(
        serverIDs: [UUID],
        primaryServerID: UUID?,
        disposition: ResumeDisposition,
        expectsPersistentTmux: Bool,
        lastUpdatedAt: Date
    ) {
        self.serverIDs = serverIDs
        self.primaryServerID = primaryServerID
        self.disposition = disposition
        self.expectsPersistentTmux = expectsPersistentTmux
        self.lastUpdatedAt = lastUpdatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case serverIDs
        case primaryServerID
        case disposition
        case expectsPersistentTmux
        case lastUpdatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        serverIDs = try container.decode([UUID].self, forKey: .serverIDs)
        primaryServerID = try container.decodeIfPresent(UUID.self, forKey: .primaryServerID)
        expectsPersistentTmux = try container.decode(Bool.self, forKey: .expectsPersistentTmux)
        lastUpdatedAt = try container.decode(Date.self, forKey: .lastUpdatedAt)
        disposition =
            (try container.decodeIfPresent(ResumeDisposition.self, forKey: .disposition))
            ?? Self.defaultDisposition(
                serverIDs: serverIDs,
                primaryServerID: primaryServerID,
                expectsPersistentTmux: expectsPersistentTmux
            )
    }

    private static func defaultDisposition(
        serverIDs: [UUID],
        primaryServerID: UUID?,
        expectsPersistentTmux: Bool
    ) -> ResumeDisposition {
        guard !serverIDs.isEmpty else { return .none }
        if expectsPersistentTmux {
            return .tmux(
                serverID: primaryServerID ?? serverIDs.last ?? serverIDs[0],
                workspaceID: nil,
                sessionName: nil
            )
        }
        return .direct
    }

    func retainingOnlyServers(in validServerIDs: Set<UUID>) -> Self? {
        let retainedServerIDs = serverIDs.filter { validServerIDs.contains($0) }
        guard !retainedServerIDs.isEmpty else { return nil }

        let retainedPrimaryServerID = primaryServerID.flatMap {
            retainedServerIDs.contains($0) ? $0 : nil
        } ?? retainedServerIDs.last

        let retainedDisposition: ResumeDisposition
        switch disposition {
        case .tmux(let serverID, _, _) where retainedServerIDs.contains(serverID):
            retainedDisposition = disposition
        case .tmux:
            retainedDisposition = Self.defaultDisposition(
                serverIDs: retainedServerIDs,
                primaryServerID: retainedPrimaryServerID,
                expectsPersistentTmux: expectsPersistentTmux
            )
        case .none, .direct:
            retainedDisposition = disposition
        }

        return Self(
            serverIDs: retainedServerIDs,
            primaryServerID: retainedPrimaryServerID,
            disposition: retainedDisposition,
            expectsPersistentTmux: expectsPersistentTmux,
            lastUpdatedAt: lastUpdatedAt
        )
    }
}

enum SessionResumeStore {
    static let storageKey = "termex.resumeTarget"
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func save(_ target: ResumeTarget, defaults: DefaultsAdapter = .live) {
        do {
            let data = try encoder.encode(target)
            defaults.setData(data, storageKey)
        } catch {
            print("Failed to save resume target: \(error.localizedDescription)")
        }
    }

    static func load(defaults: DefaultsAdapter = .live) -> ResumeTarget? {
        guard
            let data = defaults.data(storageKey),
            let target = try? decoder.decode(ResumeTarget.self, from: data)
        else {
            return nil
        }
        return target
    }

    static func clear(defaults: DefaultsAdapter = .live) {
        defaults.remove(storageKey)
    }
}
