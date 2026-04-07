import Foundation

struct ResumeTarget: Codable, Hashable {
    var serverIDs: [UUID]
    var primaryServerID: UUID?
    var expectsPersistentTmux: Bool
    var lastUpdatedAt: Date
}

enum SessionResumeStore {
    private static let storageKey = "termex.resumeTarget"
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func save(_ target: ResumeTarget) {
        do {
            let data = try encoder.encode(target)
            UserDefaults.standard.set(data, forKey: storageKey)
        } catch {
            print("Failed to save resume target: \(error.localizedDescription)")
        }
    }

    static func load() -> ResumeTarget? {
        guard
            let data = UserDefaults.standard.data(forKey: storageKey),
            let target = try? decoder.decode(ResumeTarget.self, from: data)
        else {
            return nil
        }
        return target
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
}
