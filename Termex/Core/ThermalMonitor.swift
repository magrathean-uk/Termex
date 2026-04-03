import Foundation
import Observation
import os

/// Monitors device thermal state and restricts resource-heavy operations when overheating.
@MainActor @Observable
final class ThermalMonitor {
    static let shared = ThermalMonitor()

    private(set) var thermalState: ProcessInfo.ThermalState = .nominal
    private(set) var shouldThrottleNewSessions: Bool = false

    private let logger = Logger(subsystem: "com.magrathean.Termex", category: "Thermal")

    private init() {
        thermalState = ProcessInfo.processInfo.thermalState
        updateThrottle()

        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.thermalStateChanged()
            }
        }
    }

    private func thermalStateChanged() {
        let newState = ProcessInfo.processInfo.thermalState
        thermalState = newState
        updateThrottle()

        switch newState {
        case .serious:
            logger.warning("Thermal state: SERIOUS — new sessions throttled")
        case .critical:
            logger.error("Thermal state: CRITICAL — new sessions blocked")
        case .fair:
            logger.info("Thermal state: Fair")
        case .nominal:
            logger.info("Thermal state: Nominal")
        @unknown default:
            break
        }
    }

    private func updateThrottle() {
        shouldThrottleNewSessions = thermalState == .serious || thermalState == .critical
    }

    var thermalWarningMessage: String? {
        switch thermalState {
        case .serious:
            return "Device is warm. New sessions may be delayed."
        case .critical:
            return "Device is overheating. Cannot open new sessions."
        default:
            return nil
        }
    }
}
