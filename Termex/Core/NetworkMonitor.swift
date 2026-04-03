import Foundation
import Network
import Observation
import os

/// Observes network path changes using NWPathMonitor.
/// Publishes current connectivity state for SSH session management.
@MainActor @Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()

    enum ConnectionType: Equatable {
        case wifi
        case cellular
        case wired
        case unavailable
    }

    private(set) var connectionType: ConnectionType = .wifi
    private(set) var isConnected: Bool = true

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.magrathean.Termex.network", qos: .utility)
    private let logger = Logger(subsystem: "com.magrathean.Termex", category: "Network")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.handlePathUpdate(path)
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }

    private func handlePathUpdate(_ path: NWPath) {
        let wasConnected = isConnected
        isConnected = path.status == .satisfied

        if path.usesInterfaceType(.wifi) {
            connectionType = .wifi
        } else if path.usesInterfaceType(.cellular) {
            connectionType = .cellular
        } else if path.usesInterfaceType(.wiredEthernet) {
            connectionType = .wired
        } else {
            connectionType = .unavailable
        }

        if wasConnected && !isConnected {
            logger.warning("Network became unavailable")
        } else if !wasConnected && isConnected {
            logger.info("Network restored: \(String(describing: self.connectionType))")
        }
    }

    /// Recommended keepalive interval based on network type.
    var recommendedKeepaliveInterval: TimeInterval {
        switch connectionType {
        case .cellular:
            return 15  // Aggressive keepalive on cellular
        case .wifi, .wired:
            return 60  // Standard for stable connections
        case .unavailable:
            return 30  // Moderate for transitional state
        }
    }

    /// Whether the current connection is expensive (metered).
    var isExpensive: Bool {
        connectionType == .cellular
    }
}
