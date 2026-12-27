import Foundation
import SSHCore

enum SecurityKeySignProviderFactory {
    static var isCTAPAvailable: Bool {
        makeProvider() != nil
    }

    /// Nothing signs with a hardware key yet.
    static func makeProvider() -> (any OpenSSHSecurityKeySignProvider)? {
        nil
    }
}
