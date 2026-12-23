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
    /// Named workplace only: members of this window that the saved workplace does not list.
    var temporaryServerIDs: [UUID]
    /// Named workplace only: listed members whose pane was closed in this window.
    var closedServerIDs: [UUID]
    var updatedAt: Date

    static let none = PersistedRootRoute(kind: .none, id: nil, serverIDs: [], updatedAt: .distantPast)

    static func server(_ id: UUID) -> Self {
        PersistedRootRoute(kind: .server, id: id, serverIDs: [id], updatedAt: Date())
    }

    /// A named workplace: its id, the ordered visible members and the focused pane.
    static func workplace(
        _ id: UUID,
        serverIDs: [UUID] = [],
        focusedPaneID: UUID? = nil,
        temporaryServerIDs: [UUID] = [],
        closedServerIDs: [UUID] = []
    ) -> Self {
        PersistedRootRoute(
            kind: .workplace,
            id: id,
            serverIDs: serverIDs,
            focusedPaneID: focusedPaneID,
            temporaryServerIDs: temporaryServerIDs,
            closedServerIDs: closedServerIDs,
            updatedAt: Date()
        )
    }

    static func workspace(_ serverIDs: [UUID]) -> Self {
        PersistedRootRoute(kind: .workspace, id: nil, serverIDs: serverIDs, updatedAt: Date())
    }

    init(
        kind: RootRouteKind,
        id: UUID?,
        serverIDs: [UUID],
        focusedPaneID: UUID? = nil,
        temporaryServerIDs: [UUID] = [],
        closedServerIDs: [UUID] = [],
        updatedAt: Date = Date()
    ) {
        self.kind = kind
        self.id = id
        self.serverIDs = serverIDs
        self.focusedPaneID = focusedPaneID
        self.temporaryServerIDs = temporaryServerIDs
        self.closedServerIDs = closedServerIDs
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(RootRouteKind.self, forKey: .kind)
        id = try container.decodeIfPresent(UUID.self, forKey: .id)
        serverIDs = (try container.decodeIfPresent([UUID].self, forKey: .serverIDs)) ?? []
        focusedPaneID = try container.decodeIfPresent(UUID.self, forKey: .focusedPaneID)
        temporaryServerIDs = (try container.decodeIfPresent([UUID].self, forKey: .temporaryServerIDs)) ?? []
        closedServerIDs = (try container.decodeIfPresent([UUID].self, forKey: .closedServerIDs)) ?? []
        updatedAt = (try container.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? .distantPast
    }

    enum CodingKeys: String, CodingKey {
        case kind
        case id
        case serverIDs
        case focusedPaneID
        case temporaryServerIDs
        case closedServerIDs
        case updatedAt
    }
}

/// Saved routes are kept per scene (window), so one window navigating or closing
/// never rewrites where another window was. `scene: nil` is the legacy shared key,
/// read once as a fallback for a window that has no route of its own yet.
enum RootRoutePersistence {
    private static let routeStorageKey = "termex.lastRootRoute"
    private static let lastWindowKey = "termex.lastRootRoute.lastWindow"
    private static let windowsKey = "termex.sceneWindows"
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func storageKey(scene: String?) -> String {
        guard let scene, !scene.isEmpty else { return routeStorageKey }
        return "\(routeStorageKey).scene.\(scene)"
    }

    static func save(_ route: PersistedRootRoute, scene: String? = nil, defaults: DefaultsAdapter = .live) {
        do {
            let data = try encoder.encode(route)
            if let payload = String(data: data, encoding: .utf8) {
                defaults.setString(payload, storageKey(scene: scene))
            }
        } catch {
            print("Failed to save route: \(error.localizedDescription)")
        }
    }

    static func clear(scene: String? = nil, defaults: DefaultsAdapter = .live) {
        defaults.remove(storageKey(scene: scene))
        // A scene that has chosen to leave must not fall back to the legacy route on next launch. Without a
        // scene, everything that a new window could pick up is meant.
        defaults.remove(scene == nil ? lastWindowKey : routeStorageKey)
    }

    /// Forgets every window's saved route (used when all app data is wiped).
    static func clearEveryScene(defaults: UserDefaults = .standard) {
        let prefix = "\(routeStorageKey).scene."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: lastWindowKey)
    }

    // MARK: - Last window

    /// Swiping the app away on iPhone closes its window for good, and the next launch gets a new scene. While
    /// there is only one window, its route is therefore kept once more, for that new scene. With several
    /// windows a new one opens at the library, so nothing is kept.
    static func rememberLastWindow(scene: String, isOnlyWindow: Bool, defaults: DefaultsAdapter = .live) {
        guard isOnlyWindow, let payload = defaults.string(storageKey(scene: scene)) else {
            defaults.remove(lastWindowKey)
            return
        }
        defaults.setString(payload, lastWindowKey)
    }

    /// Gives a new scene, the only one, the route of the window that was closed before it.
    static func adoptLastWindow(scene: String, defaults: DefaultsAdapter = .live) {
        guard defaults.string(storageKey(scene: scene)) == nil,
              let payload = defaults.string(lastWindowKey) else { return }
        defaults.setString(payload, storageKey(scene: scene))
        defaults.remove(lastWindowKey)
    }

    // MARK: - Windows

    /// Records the system window behind a scene. A later launch then knows which routes belong to windows
    /// that are still open, although most of them have not come back yet.
    static func noteWindow(_ sessionIdentifier: String, scene: String, defaults: DefaultsAdapter = .live) {
        var windows = loadWindows(defaults: defaults)
        guard windows[scene] != sessionIdentifier else { return }
        windows[scene] = sessionIdentifier
        saveWindows(windows, defaults: defaults)
    }

    /// Deletes the routes of windows that the user has closed.
    static func forgetClosedWindows(
        openWindows: Set<String>,
        keeping scene: String,
        defaults: DefaultsAdapter = .live
    ) {
        // The system always knows at least the window that asks; without any answer nothing is certain.
        guard !openWindows.isEmpty else { return }
        let windows = loadWindows(defaults: defaults)
        // A second scene in this same window is an earlier one, whose identity the system has discarded.
        let closed = windows.filter {
            $0.key != scene && (!openWindows.contains($0.value) || $0.value == windows[scene])
        }
        guard !closed.isEmpty else { return }
        for sceneID in closed.keys { defaults.remove(storageKey(scene: sceneID)) }
        saveWindows(windows.filter { closed[$0.key] == nil }, defaults: defaults)
    }

    static func routes(ofWindowsOtherThan scene: String, defaults: DefaultsAdapter = .live) -> [PersistedRootRoute] {
        loadWindows(defaults: defaults).keys
            .filter { $0 != scene }
            .compactMap { decode(defaults.string(storageKey(scene: $0))) }
    }

    private static func loadWindows(defaults: DefaultsAdapter) -> [String: String] {
        guard let data = defaults.data(windowsKey) else { return [:] }
        return (try? decoder.decode([String: String].self, from: data)) ?? [:]
    }

    private static func saveWindows(_ windows: [String: String], defaults: DefaultsAdapter) {
        guard let data = try? encoder.encode(windows) else { return }
        defaults.setData(data, windowsKey)
    }

    static func load(scene: String? = nil, defaults: DefaultsAdapter = .live) -> PersistedRootRoute {
        if let route = decode(defaults.string(storageKey(scene: scene))) { return route }
        guard scene != nil else { return .none }
        return decode(defaults.string(routeStorageKey)) ?? .none
    }

    private static func decode(_ payload: String?) -> PersistedRootRoute? {
        guard let payload, let data = payload.data(using: .utf8) else { return nil }
        return try? decoder.decode(PersistedRootRoute.self, from: data)
    }
}
