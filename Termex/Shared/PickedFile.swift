import Foundation

enum PickedFile {
    /// The file of a single-selection picker. Nil when the user cancelled or the provider returned no file: both
    /// leave a form as it is. Throws when the provider failed before it returned a file.
    static func url(from result: Result<[URL], any Error>) throws -> URL? {
        do {
            return try result.get().first
        } catch is CancellationError {
            return nil
        } catch let error as CocoaError where error.code == .userCancelled {
            return nil
        }
    }
}
