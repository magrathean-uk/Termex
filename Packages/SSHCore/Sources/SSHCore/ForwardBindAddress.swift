import Foundation

public enum ForwardBindAddress {
    /// True for 127.0.0.0/8, ::1 and localhost. Anything else counts as reachable from other devices, also a
    /// name or a spelling that this check does not know, so that a warning is shown rather than left out.
    public static func isLoopback(_ address: String) -> Bool {
        var host = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if host == "localhost" { return true }

        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            return withUnsafeBytes(of: &ipv4) { $0[0] == 127 }
        }
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET6, host, &ipv6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
        let loopback = [UInt8](repeating: 0, count: 15) + [1]
        let mappedPrefix = [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF]
        return bytes == loopback || (Array(bytes.prefix(12)) == mappedPrefix && bytes[12] == 127)
    }
}

extension SSHForward {
    /// True when other devices can connect to the listener on this device. The address of a remote forward
    /// belongs to the server, so it opens nothing here.
    public var acceptsOtherDevices: Bool {
        kind != .remote && !ForwardBindAddress.isLoopback(bindAddress)
    }
}
