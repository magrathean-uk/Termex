import Foundation

enum RootRouteKind: String, Codable {
    case none
    case server
    case workplace
    case workspace
}

struct PersistedRootRoute: Codable, Hashable {
    var kind: RootRouteKind
    var id: UUID?
    var serverIDs: [UUID]
    /// Focused pane of a named workplace. Layout state only, never a claim about a live shell.
    var focusedPaneID: UUID?
    var updatedAt: Date

    static let none = PersistedRootRoute(kind: .none, id: nil, serverIDs: [], updatedAt: .distantPast)

    static func server(_ id: UUID) -> Self {
        PersistedRootRoute(kind: .server, id: id, serverIDs: [id], updatedAt: Date())
    }

    /// A named workplace: its id, the ordered visible members and the focused pane.
    static func workplace(_ id: UUID, serverIDs: [UUID] = [], focusedPaneID: UUID? = nil) -> Self {
        PersistedRootRoute(kind: .workplace, id: id, serverIDs: serverIDs, focusedPaneID: focusedPaneID, updatedAt: Date())
    }

    static func workspace(_ serverIDs: [UUID]) -> Self {
        PersistedRootRoute(kind: .workspace, id: nil, serverIDs: serverIDs, updatedAt: Date())
    }

    init(kind: RootRouteKind, id: UUID?, serverIDs: [UUID], focusedPaneID: UUID? = nil, updatedAt: Date = Date()) {
        self.kind = kind
        self.id = id
        self.serverIDs = serverIDs
        self.focusedPaneID = focusedPaneID
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(RootRouteKind.self, forKey: .kind)
        id = try container.decodeIfPresent(UUID.self, forKey: .id)
        serverIDs = (try container.decodeIfPresent([UUID].self, forKey: .serverIDs)) ?? []
        focusedPaneID = try container.decodeIfPresent(UUID.self, forKey: .focusedPaneID)
        updatedAt = (try container.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? .distantPast
    }

    enum CodingKeys: String, CodingKey {
        case kind
        case id
        case serverIDs
        case focusedPaneID
        case updatedAt
    }
}

enum RootRoutePersistence {
    private static let routeStorageKey = "termex.lastRootRoute"
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func save(_ route: PersistedRootRoute, defaults: DefaultsAdapter = .live) {
        do {
            let data = try encoder.encode(route)
            if let payload = String(data: data, encoding: .utf8) {
                defaults.setString(payload, routeStorageKey)
            }
        } catch {
            print("Failed to save route: \(error.localizedDescription)")
        }
    }

    static func clear(defaults: DefaultsAdapter = .live) {
        defaults.remove(routeStorageKey)
    }

    static func load(defaults: DefaultsAdapter = .live) -> PersistedRootRoute {
        guard
            let payload = defaults.string(routeStorageKey),
            let data = payload.data(using: .utf8),
            let route = try? decoder.decode(PersistedRootRoute.self, from: data)
        else {
            return .none
        }
        return route
    }
}
