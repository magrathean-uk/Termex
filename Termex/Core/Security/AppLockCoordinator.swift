import Foundation
import LocalAuthentication

@MainActor @Observable
final class AppLockCoordinator {
    static let shared = AppLockCoordinator()

    private enum Keys {
        static let isEnabled = "appLockEnabled"
    }

    private let defaults: UserDefaults
    /// Test seam: replaces the LocalAuthentication prompt. `nil` uses LAContext.
    private let authenticationOverride: (@MainActor () async throws -> Bool)?

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.isEnabled)
            if !isEnabled {
                isLocked = false
                shouldUnlockOnNextActive = false
                lastErrorMessage = nil
            }
            turnOffMessage = nil
        }
    }

    private(set) var isLocked = false
    private(set) var isAuthenticating = false
    private(set) var isBiometricAvailable = false
    private(set) var biometryType: LABiometryType = .none
    private(set) var lastErrorMessage: String?
    /// Why the lock is still on after the user tried to switch it off. The screen clears it.
    var turnOffMessage: String?

    private var shouldUnlockOnNextActive = false

    init(
        defaults: UserDefaults = .standard,
        authenticationOverride: (@MainActor () async throws -> Bool)? = nil
    ) {
        self.defaults = defaults
        self.authenticationOverride = authenticationOverride
        isEnabled = defaults.bool(forKey: Keys.isEnabled)
        if isEnabled {
            isLocked = true
        }
        refreshAvailability()
    }

    var biometryName: String {
        switch biometryType {
        case .faceID:
            return "Face ID"
        case .touchID:
            return "Touch ID"
        default:
            return "Biometric Unlock"
        }
    }

    var settingsDescription: String {
        if isBiometricAvailable {
            return "Require \(biometryName) when returning to Termex from the background. If biometrics are temporarily unavailable, iOS can fall back to the device passcode."
        }
        return isEnabled
            ? "Biometric unlock is temporarily unavailable. Termex will stay locked until iOS can authenticate you again."
            : "Biometric unlock is not available on this device right now."
    }

    func refreshAvailability() {
        let context = LAContext()
        var error: NSError?
        let canUseBiometrics = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        biometryType = context.biometryType
        isBiometricAvailable = canUseBiometrics

        if !canUseBiometrics, let error {
            lastErrorMessage = userFacingError(for: error)
        } else if !isLocked {
            lastErrorMessage = nil
        }
    }

    func applicationDidEnterBackground() {
        refreshAvailability()
        guard isEnabled else { return }
        shouldUnlockOnNextActive = true
        isLocked = true
        lastErrorMessage = nil
    }

    func applicationDidBecomeActive() {
        refreshAvailability()
        guard shouldUnlockOnNextActive, isLocked else { return }
        // Authentication itself changes scene activity. A cancelled prompt must
        // leave Unlock available instead of immediately presenting another one.
        shouldUnlockOnNextActive = false
        Task {
            await authenticateIfNeeded()
        }
    }

    func authenticateIfNeeded() async {
        guard isEnabled, isLocked, !isAuthenticating else { return }

        refreshAvailability()
        let context = LAContext()
        var error: NSError?
        guard authenticationOverride != nil || context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            if let error {
                lastErrorMessage = userFacingError(for: error)
            } else {
                lastErrorMessage = "Unlock is unavailable right now. Try again in a moment."
            }
            return
        }

        isAuthenticating = true
        defer { isAuthenticating = false }

        do {
            let success: Bool
            if let authenticationOverride {
                success = try await authenticationOverride()
            } else {
                success = try await context.evaluatePolicy(
                    .deviceOwnerAuthentication,
                    localizedReason: "Unlock Termex"
                )
            }
            if success {
                isLocked = false
                shouldUnlockOnNextActive = false
                lastErrorMessage = nil
            }
        } catch {
            lastErrorMessage = userFacingError(for: error)
        }
    }

    /// Switches the lock off once the owner has confirmed it, so that nobody who picks up the
    /// unlocked device can remove it. The lock stays on after a failure or a cancelled prompt.
    func turnOff() async {
        guard isEnabled, !isAuthenticating else { return }
        turnOffMessage = nil
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            let success: Bool
            if let authenticationOverride {
                success = try await authenticationOverride()
            } else {
                success = try await LAContext().evaluatePolicy(
                    .deviceOwnerAuthentication,
                    localizedReason: "Turn off App Lock"
                )
            }
            if success {
                isEnabled = false
                return
            }
        } catch {
            guard (error as? LAError)?.code == .passcodeNotSet else {
                turnOffMessage = Self.turnOffRefused
                return
            }
            turnOffMessage = "Set a device passcode first. Termex needs it to confirm that App Lock may be turned off."
            return
        }
        turnOffMessage = Self.turnOffRefused
    }

    private static let turnOffRefused =
        "App Lock is still on. To turn it off, confirm with Face ID, Touch ID or your device passcode."

    private func userFacingError(for error: Error) -> String {
        guard let laError = error as? LAError else {
            return error.localizedDescription
        }

        switch laError.code {
        case .userCancel, .systemCancel, .appCancel:
            return "Unlock was cancelled."
        case .passcodeNotSet:
            return "Set a device passcode to keep using app lock."
        case .biometryLockout:
            return "\(biometryName) is locked. Use your device passcode to unlock Termex."
        case .biometryNotEnrolled:
            return "Set up \(biometryName) in Settings, or use your device passcode to unlock Termex."
        case .biometryNotAvailable:
            return "\(biometryName) is not available right now. Try again or use your device passcode."
        case .authenticationFailed:
            return "\(biometryName) did not recognise you. Try again."
        default:
            return laError.localizedDescription
        }
    }
}
