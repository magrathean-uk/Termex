import Foundation

/// iOS can give the app another container folder after an update or a restore.
/// The files move along, but a full path that was saved before still names the
/// old container.
enum AppContainerPath {
    /// The same place in the container of this launch. A path outside an app
    /// container, or one with `..` in it, comes back unchanged.
    static func current(_ path: String, home: String = NSHomeDirectory()) -> String {
        // By Unicode scalar, as the file system sees the separators.
        let parts = path.unicodeScalars.split(separator: "/").map { String(String.UnicodeScalarView($0)) }
        guard path.hasPrefix("/"), !parts.contains(".."),
              let container = parts.indices.first(where: { index in
                  parts[index...].starts(with: ["Containers", "Data", "Application"])
                      && parts.indices.contains(index + 3)
                      && UUID(uuidString: parts[index + 3]) != nil
              })
        else { return path }
        return ([home] + parts[(container + 4)...]).joined(separator: "/")
    }
}
