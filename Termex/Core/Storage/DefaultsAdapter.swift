import Foundation

struct DefaultsAdapter: Sendable {
    var data: @Sendable (String) -> Data?
    var string: @Sendable (String) -> String?
    var bool: @Sendable (String) -> Bool
    var double: @Sendable (String) -> Double?
    var int: @Sendable (String) -> Int?
    var stringArray: @Sendable (String) -> [String]?
    var objectExists: @Sendable (String) -> Bool
    var setData: @Sendable (Data, String) -> Void
    var setString: @Sendable (String, String) -> Void
    var setBool: @Sendable (Bool, String) -> Void
    var setDouble: @Sendable (Double, String) -> Void
    var setInt: @Sendable (Int, String) -> Void
    var setStringArray: @Sendable ([String], String) -> Void
    var remove: @Sendable (String) -> Void
    var removePersistentDomain: @Sendable (String) -> Void
    var synchronize: @Sendable () -> Void

    static let live = Self(
        data: { UserDefaults.standard.data(forKey: $0) },
        string: { UserDefaults.standard.string(forKey: $0) },
        bool: { UserDefaults.standard.bool(forKey: $0) },
        double: {
            guard UserDefaults.standard.object(forKey: $0) != nil else { return nil }
            return UserDefaults.standard.double(forKey: $0)
        },
        int: {
            guard UserDefaults.standard.object(forKey: $0) != nil else { return nil }
            return UserDefaults.standard.integer(forKey: $0)
        },
        stringArray: { UserDefaults.standard.stringArray(forKey: $0) },
        objectExists: { UserDefaults.standard.object(forKey: $0) != nil },
        setData: { UserDefaults.standard.set($0, forKey: $1) },
        setString: { UserDefaults.standard.set($0, forKey: $1) },
        setBool: { UserDefaults.standard.set($0, forKey: $1) },
        setDouble: { UserDefaults.standard.set($0, forKey: $1) },
        setInt: { UserDefaults.standard.set($0, forKey: $1) },
        setStringArray: { UserDefaults.standard.set($0, forKey: $1) },
        remove: { UserDefaults.standard.removeObject(forKey: $0) },
        removePersistentDomain: { UserDefaults.standard.removePersistentDomain(forName: $0) },
        synchronize: { UserDefaults.standard.synchronize() }
    )
}
