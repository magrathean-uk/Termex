import Foundation

/// A thread-safe weak reference wrapper for use in async contexts.
/// Prevents retain cycles when capturing self in Task closures.
final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    
    init(_ value: T?) {
        self.value = value
    }
}
