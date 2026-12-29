import Foundation
import os
import SSHCore
import SwiftData

/// Signs in with the details of a server form before they are saved. They go through the resolver
/// that a saved server uses, so the test reaches the same host over the same jump hosts.
enum ServerConnectionTest {
    enum Step: Equatable, Sendable {
        case host
        case hostKey
        case signIn

        var failureText: String {
            switch self {
            case .host: return "Connection test failed while reaching the server."
            case .hostKey: return "Connection test failed at the host key check."
            case .signIn: return "Connection test failed while signing in."
            }
        }
    }

    struct Failure: LocalizedError {
        let step: Step
        let underlying: any Error

        var errorDescription: String? {
            "\(step.failureText) \(explanation)"
        }

        /// An unreadable key names its reason, because a missing passphrase needs no new import.
        private var explanation: String {
            let jumpHost = underlying as? JumpHostCredentialsError
            let reason = jumpHost?.reason ?? (underlying as? AuthResolutionError)
            guard case let .keyUnreadable(failures)? = reason else {
                return UserFacingMessage.ssh(underlying)
            }
            return (jumpHost.map { "Jump host \($0.name): " } ?? "")
                + failures.map(\.message).joined(separator: " ")
                + " If the key has a passphrase, test again and enter it. Import the key again only if its file is damaged."
        }
    }

    /// Opens a shell on the host and closes it again.
    typealias Login = @Sendable (
        SSHHost,
        SSHAuthentication,
        [SSHProxyHop],
        SSHConnectionTimeouts,
        ModelContainer,
        @escaping @Sendable (SSHConnectionProgress) -> Void
    ) async throws -> Void

    /// Returns the host that was reached, which an SSH config entry can make another one than the
    /// form shows. Throws `Failure`, or `CancellationError` when the test was cancelled.
    /// - Parameters:
    ///   - serverID: the saved server that is being edited.
    ///   - savedPasswordID: its stored password, used while the password field is empty.
    static func run(
        draft: OnboardingServerDraft,
        serverID: UUID? = nil,
        savedPasswordID: String? = nil,
        container: ModelContainer,
        secureStore: SecureStoreAdapter = .live,
        configStorage: ConfigStorage = .standard,
        login: Login = Self.liveLogin,
        requestPassphrase: @escaping (KeyPrompt) async -> String?
    ) async throws -> SSHHost {
        let reached = OSAllocatedUnfairLock<SSHConnectionProgress?>(initialState: nil)
        do {
            guard !DemoSamples.isSampleHostname(draft.hostname) else {
                throw SampleHostError()
            }

            // Typed passwords stay in memory, under identifiers that only this test knows.
            var typedPasswords: [String: Data] = [:]
            func passwordID(for password: String) -> String? {
                guard !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let id = UUID().uuidString
                typedPasswords[id] = Data(password.utf8)
                return id
            }

            // Never saved: it only lets the resolver find a jump host that is not stored yet.
            let context = ModelContext(container)
            context.autosaveEnabled = false
            var jumpHostID = draft.jumpHostID
            if let jump = draft.customJumpHost {
                let profile = ServerProfile(
                    name: jump.name.isEmpty ? jump.hostname : jump.name,
                    hostname: jump.hostname,
                    port: jump.port,
                    username: jump.username,
                    passwordKeychainID: jump.authMode == .key ? nil : passwordID(for: jump.password),
                    authModeRaw: jump.authMode.rawValue,
                    identitiesOnly: jump.identitiesOnly
                )
                profile.preferredKeyIDs = jump.preferredKeyIDs
                profile.preferredCertificateIDs = jump.preferredCertificateIDs
                context.insert(profile)
                jumpHostID = profile.id
            }

            let snapshot = ServerSnapshot(
                id: serverID ?? UUID(),
                name: draft.name,
                hostname: draft.hostname,
                port: draft.port,
                username: draft.username,
                passwordKeychainID: draft.authMode == .key ? nil : passwordID(for: draft.password) ?? savedPasswordID,
                authMode: draft.authMode,
                preferredKeyIDs: draft.preferredKeyIDs,
                preferredCertificateIDs: draft.preferredCertificateIDs,
                identitiesOnly: draft.identitiesOnly,
                portForwards: [],
                jumpHostID: jumpHostID,
                sshfpCheckOverride: draft.sshfpCheckOverride,
                agentForwardingOverride: false
            )

            let passwords = typedPasswords
            var store = secureStore
            store.read = { id in passwords[id] ?? secureStore.read(id) }

            let plan = try await ConnectionResolver.resolve(
                snapshot: snapshot,
                context: context,
                keyResolver: KeyMaterialResolver(requestPassphrase),
                secureStore: store,
                configStorage: configStorage
            )
            let (defaults, timeouts) = await MainActor.run {
                let settings = AppSettings.shared
                let seconds = TimeInterval(settings.connectionTimeout)
                let standard = SSHConnectionTimeouts.default
                return (settings.runtimeDefaults, SSHConnectionTimeouts(
                    transportConnect: max(1, seconds),
                    interactiveHandshake: max(standard.interactiveHandshake, seconds),
                    shellChannelOpen: standard.shellChannelOpen
                ))
            }
            var host = plan.host
            host.sshfpCheck = draft.sshfpCheckOverride ?? defaults.defaultSSHFPCheck

            await LocalNetworkPermissionTrigger.requestIfNeeded(
                for: [host.hostname] + plan.proxyHops.map(\.host.hostname)
            )
            try Task.checkCancellation()
            try await login(host, plan.auth, plan.proxyHops, timeouts, container) { step in
                reached.withLock { $0 = step }
            }
            return host
        } catch let error as CancellationError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw Failure(step: failedStep(for: error, reached: reached.withLock { $0 }), underlying: error)
        }
    }

    static func failedStep(for error: any Error, reached: SSHConnectionProgress?) -> Step {
        switch error {
        case is KnownHostsError, is KnownHostsJumpRouteError, is SSHFPError:
            return .hostKey
        case AuthResolutionError.jumpHostNotFound, AuthResolutionError.jumpHostCycle:
            return .host
        case is AuthResolutionError, is JumpHostCredentialsError, is SecretUnavailableError, SSHCoreError.authenticationFailed, SSHCoreError.invalidKey:
            return .signIn
        case let error as ConnectionStoreReadError:
            return error.records == .servers ? .host : .signIn
        default:
            switch reached {
            case .authenticating, .openingShell: return .signIn
            case .connectingTransport, nil: return .host
            }
        }
    }

    /// Uses a client of its own. The shared one would answer over a connection that is already open
    /// to this host, and a wrong new password would pass the test.
    static let liveLogin: Login = { host, authentication, proxyHops, timeouts, container, progress in
        guard !AppModeManager.isDemoModeEnabled() else { throw SSHCoreError.connectionsDisabled }
        let client = SSHClient()
        await client.setHostKeyValidator(KnownHostsValidator(container: container))
        do {
            let shell = try await client.openShell(
                on: host,
                auth: authentication,
                proxyHops: proxyHops,
                timeouts: timeouts,
                progress: progress
            )
            await shell.close()
        } catch {
            try? await client.shutdown()
            throw error
        }
        try? await client.shutdown()
    }

    private struct SampleHostError: LocalizedError {
        var errorDescription: String? { DemoSamples.liveConnectionBlockedMessage }
    }
}
