import Foundation

public enum ForwardRecoverySkipReason: String, Sendable, Equatable {
    case invalidBindPort
    case ephemeralBindPort
    case missingTargetHost
    case invalidTargetPort
    case needsOtherDevicesConfirmation

    public var message: String {
        switch self {
        case .invalidBindPort:
            return "Bind port must be between 1 and 65535."
        case .ephemeralBindPort:
            return "Bind port 0 cannot be restored reliably after reconnect."
        case .missingTargetHost:
            return "Forward target host is required for local and remote forwards."
        case .invalidTargetPort:
            return "Target port must be between 1 and 65535."
        case .needsOtherDevicesConfirmation:
            return "Not started, because other devices on the network could use it. Tap Retry in Port Forwards to allow it."
        }
    }
}

public enum ForwardRecoveryAction: Sendable, Equatable {
    case restore
    case skip(ForwardRecoverySkipReason)
}

public struct ForwardRecoveryDecision: Sendable, Equatable {
    public var action: ForwardRecoveryAction
    public var message: String

    public init(action: ForwardRecoveryAction, message: String) {
        self.action = action
        self.message = message
    }
}

public enum ForwardRecoveryPlanner {
    /// `otherDevicesConfirmed` says that the user agreed to let other devices use this forward. Without it,
    /// a forward that listens beyond this device is skipped: a restore has no screen on which to ask.
    public static func decision(
        for forward: SSHForward,
        otherDevicesConfirmed: Bool = false
    ) -> ForwardRecoveryDecision {
        if forward.bindPort == 0 {
            return skip(.ephemeralBindPort)
        }

        guard (1...65535).contains(forward.bindPort) else {
            return skip(.invalidBindPort)
        }

        switch forward.kind {
        case .dynamic:
            guard otherDevicesConfirmed || !forward.acceptsOtherDevices else {
                return skip(.needsOtherDevicesConfirmation)
            }
            return ForwardRecoveryDecision(
                action: .restore,
                message: "Dynamic forward can be restored."
            )
        case .local, .remote:
            let targetHost = forward.targetHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !targetHost.isEmpty else {
                return skip(.missingTargetHost)
            }
            guard let targetPort = forward.targetPort, (1...65535).contains(targetPort) else {
                return skip(.invalidTargetPort)
            }
            guard otherDevicesConfirmed || !forward.acceptsOtherDevices else {
                return skip(.needsOtherDevicesConfirmation)
            }
            return ForwardRecoveryDecision(
                action: .restore,
                message: "Forward can be restored."
            )
        }
    }

    private static func skip(_ reason: ForwardRecoverySkipReason) -> ForwardRecoveryDecision {
        ForwardRecoveryDecision(action: .skip(reason), message: reason.message)
    }
}
