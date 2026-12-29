import Foundation
import Network
import Observation
import os

/// Observes network path changes using NWPathMonitor.
/// Publishes current connectivity state for SSH session management.
@MainActor @Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()

    enum ConnectionType: Equatable, Sendable {
        case wifi
        case cellular
        case wired
        case unavailable
    }

    /// What one report of the system says about the network.
    struct PathState: Equatable, Sendable {
        var isConnected: Bool
        var connectionType: ConnectionType
        var isExpensive: Bool
    }

    private(set) var connectionType: ConnectionType = .wifi
    private(set) var isConnected: Bool = true
    /// Whether the system says that the connection costs money or is limited. That is its own answer, not
    /// the interface: a personal hotspot is Wi-Fi and still expensive.
    private(set) var isExpensive: Bool = false
    private(set) var connectedPathChangeID = UUID()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.magrathean.Termex.network", qos: .utility)
    private let logger = Logger(subsystem: "com.magrathean.Termex", category: "Network")

    /// A test passes false and calls `apply` itself.
    init(observesDevice: Bool = true) {
        guard observesDevice else { return }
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
        let connectionType: ConnectionType
        if path.usesInterfaceType(.wifi) {
            connectionType = .wifi
        } else if path.usesInterfaceType(.cellular) {
            connectionType = .cellular
        } else if path.usesInterfaceType(.wiredEthernet) {
            connectionType = .wired
        } else {
            connectionType = .unavailable
        }
        apply(PathState(
            isConnected: path.status == .satisfied,
            connectionType: connectionType,
            isExpensive: path.isExpensive
        ))
    }

    /// Only a restored connection or another interface counts as a new path and starts recovery. A change
    /// of the cost alone does not, because the connections go on over the same interface.
    func apply(_ state: PathState) {
        let wasConnected = isConnected
        let previousType = connectionType
        isConnected = state.isConnected
        connectionType = state.connectionType
        isExpensive = state.isExpensive

        if wasConnected && !isConnected {
            logger.warning("Network became unavailable")
        } else if !wasConnected && isConnected {
            logger.info("Network restored: \(String(describing: self.connectionType))")
            connectedPathChangeID = UUID()
        } else if isConnected, previousType != connectionType {
            logger.info("Network path changed: \(String(describing: previousType)) -> \(String(describing: self.connectionType))")
            connectedPathChangeID = UUID()
        }
    }
}
