import NIOCore
import NIOPosix
import SwiftUI
import SSHCore
@preconcurrency import NIOSSH

// MARK: - Structured SSH Error

struct SSHDiagnostic {
    /// What went wrong, for the icon and its colour. The texts can change without touching either.
    enum Kind: Equatable {
        case hostKeyChanged
        case authentication
        case timeout
        case refused
        /// The two sides could not agree, or the server's identity could not be confirmed.
        case handshake
        case disconnected
        case demoMode
        case general

        var iconName: String {
            switch self {
            case .authentication: return "key.slash"
            case .timeout: return "clock.badge.xmark"
            case .refused: return "network.slash"
            case .handshake: return "lock.trianglebadge.exclamationmark"
            case .disconnected: return "wifi.slash"
            case .hostKeyChanged, .demoMode, .general: return "exclamationmark.triangle.fill"
            }
        }

        var iconColor: Color {
            switch self {
            case .hostKeyChanged, .disconnected: return .orange
            case .demoMode: return .yellow
            case .authentication, .timeout, .refused, .handshake, .general: return .red
            }
        }
    }

    let kind: Kind
    let title: String
    let summary: String        // one-liner shown in bold
    let detail: String         // paragraph explaining what this error means
    let suggestion: String     // what the user should try
    let rawMessage: String     // technical string for "Copy details"
    /// Actionable auto-fix the user can trigger from the error sheet
    var autoFix: AutoFix? = nil
    /// Expected and received identities for a changed host key.
    var keyChange: KeyChange? = nil

    struct KeyChange: Equatable {
        let hostname: String
        let port: Int
        let expected: String
        let received: String
    }

    enum AutoFix: Equatable {
        /// Remove stale known-host entry and reconnect
        case updateHostKey(hostname: String, port: Int)
        /// Prompt the user for a password and retry authentication
        case retryWithPassword(password: String)
    }

    // MARK: Factory

    static func from(_ error: Error) -> SSHDiagnostic {
        if let e = error as? NIOSSHError {
            return fromNIOSSH(e.type, raw: e.description)
        }
        if let e = error as? ChannelError {
            return fromChannel(e)
        }
        if let e = error as? NIOConnectionError {
            return fromConnect(
                lookupError: e.dnsAError ?? e.dnsAAAAError,
                attemptErrors: e.connectionErrors.map(\.error)
            )
        }
        if let e = error as? IOError {
            return fromPOSIX(NSError(domain: NSPOSIXErrorDomain, code: Int(e.errnoCode)))
        }
        if let e = error as? KnownHostsError {
            return fromKnownHosts(e)
        }
        if let e = error as? KnownHostsJumpRouteError {
            return fromKnownHosts(e.mismatch, routeNote: "\n\n" + e.explanation)
        }
        if let e = error as? SSHFPError {
            return fromSSHFP(e)
        }
        if let e = error as? JumpHostCredentialsError {
            return fromJumpHostCredentials(e)
        }
        if let e = error as? SecretUnavailableError {
            return SSHDiagnostic(
                kind: .authentication,
                title: "Saved Credentials Not Readable",
                summary: "A saved password or key could not be read.",
                detail: e.message,
                suggestion: "Unlock the device and try again. Nothing was deleted, so you do not need to enter or import it again.",
                rawMessage: e.message
            )
        }
        if let e = error as? ConnectionStoreReadError {
            return SSHDiagnostic(
                kind: .general,
                title: "Saved Data Not Readable",
                summary: e.localizedDescription,
                detail: "The connection was not started, because Termex cannot tell which saved records it needs.",
                suggestion: "Unlock the device and try again. This does not mean that a record is missing, so do not add or import it again.",
                rawMessage: String(describing: e.underlying)
            )
        }
        if let e = error as? AuthResolutionError {
            return fromAuthResolution(e)
        }
        if let e = error as? SSHRequestRefusedError {
            return fromRefusedRequest(e)
        }
        if let e = error as? SSHLoginMethodUnavailableError {
            return SSHDiagnostic(
                kind: .authentication,
                title: "Login Method Not Supported",
                summary: e.errorDescription ?? "The server asks for a login method that Termex does not support.",
                detail: "Your password or key was not necessarily wrong. The server now accepts only: \(e.serverMethods.joined(separator: ", ")).",
                suggestion: e.serverMethods.contains("publickey")
                    ? "Use an SSH key that the server accepts, or ask its administrator to allow password login."
                    : "Ask the server's administrator to allow login with a password or an SSH key.",
                rawMessage: "SSHLoginMethodUnavailableError: \(e.serverMethods.joined(separator: ","))"
            )
        }
        if let e = error as? SSHKeySigningError {
            return SSHDiagnostic(
                kind: .authentication,
                title: "Key Not Used",
                summary: "The SSH key did not sign the login.",
                detail: e.reason,
                suggestion: "Connect again and confirm with Face ID, your passcode or your security key.",
                rawMessage: "SSHKeySigningError"
            )
        }
        if let e = error as? SSHConnectionFailure {
            return fromConnectionFailure(e)
        }
        if let e = error as? SSHCoreError {
            return fromSSHCore(e)
        }
        // POSIX errors (connection refused, timeout, etc.)
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return fromPOSIX(nsError)
        }
        if let summary = (error as? any LocalizedError)?.errorDescription {
            return SSHDiagnostic(
                kind: .general,
                title: "Connection Error",
                summary: summary,
                detail: "Termex could not complete the connection.",
                suggestion: "Check this server's settings, then try again.",
                rawMessage: error.localizedDescription
            )
        }
        return SSHDiagnostic(
            kind: .general,
            title: "Connection Error",
            summary: "An unexpected error occurred.",
            detail: "The SSH connection failed with an unrecognised error.",
            suggestion: "Check your server address and credentials, then try again.",
            rawMessage: error.localizedDescription
        )
    }

    // MARK: NIOSSHError

    /// Takes the parts of a `NIOSSHError`, which only SwiftNIO SSH can create.
    static func fromNIOSSH(_ type: NIOSSHError.ErrorType, raw: String) -> SSHDiagnostic {
        switch type {
        case .keyExchangeNegotiationFailure:
            return .init(
                kind: .handshake,
                title: "Algorithm Mismatch",
                summary: "No common cipher or key exchange algorithm.",
                detail: """
                The client and server could not agree on a common key exchange, cipher, or MAC algorithm.

                Termex supports:
                • Ciphers: aes256-gcm@openssh.com, aes128-gcm@openssh.com, aes256-ctr, aes128-ctr
                • MACs (for CTR): hmac-sha2-256-etm@openssh.com, hmac-sha2-512-etm@openssh.com
                • Key exchange: mlkem768x25519-sha256, curve25519-sha256, ecdh-sha2-nistp256/384/521

                Your server may require chacha20-poly1305 or another algorithm not yet supported.
                """,
                suggestion: "Modern OpenSSH defaults are already compatible. If you control a hardened server, ensure sshd offers one of the ciphers above (e.g. add 'Ciphers aes256-gcm@openssh.com,aes256-ctr') and restart sshd.",
                rawMessage: raw
            )
        case .invalidExchangeHashSignature:
            return .init(
                kind: .handshake,
                title: "Handshake Failed",
                summary: "The server could not prove its identity.",
                detail: "The server showed a host key but could not sign with it. Someone may be intercepting the connection, or the server's SSH software may be faulty. Termex ended the connection.",
                suggestion: "Keep any stored key for this server in Known Hosts, because it protects you here. Do not connect from this network until the server's administrator has confirmed that the server is working and which host key it uses.",
                rawMessage: raw
            )
        case .invalidUserAuthSignature:
            return .init(
                kind: .authentication,
                title: "Auth Signature Invalid",
                summary: "Your key's signature was rejected.",
                detail: "The server rejected the cryptographic signature produced by your private key during public-key authentication.",
                suggestion: "Ensure the correct private key is selected and that the matching public key is in ~/.ssh/authorized_keys on the server.",
                rawMessage: raw
            )
        case .channelSetupRejected:
            return .init(
                kind: .general,
                title: "Session Rejected",
                summary: "The server rejected the session channel.",
                detail: "After authentication succeeded, the server refused to open a shell channel. This can happen if the account has shell access disabled, or if the server hit its MaxSessions limit.",
                suggestion: "Verify the user account has shell access on the server (check /etc/passwd and sshd_config AllowUsers/DenyUsers).",
                rawMessage: raw
            )
        case .tcpShutdown:
            return .init(
                kind: .disconnected,
                title: "Connection Closed",
                summary: "The server closed the connection.",
                detail: "The TCP connection was shut down by the remote server without a clean SSH disconnect. This is often caused by the server restarting its SSH daemon, an idle timeout, or a firewall dropping the connection.",
                suggestion: "Check if the server is still online and if any idle-timeout settings are configured. Re-connect to continue.",
                rawMessage: raw
            )
        case .protocolViolation:
            return .init(
                kind: .general,
                title: "Protocol Violation",
                summary: "The server sent an unexpected message.",
                detail: "The remote server sent a message that violates the SSH protocol specification. This can happen with non-standard SSH servers or when connecting to a service that is not SSH on the given port.",
                suggestion: "Confirm you are connecting to an SSH service (not HTTP or another protocol) on the correct port.",
                rawMessage: raw
            )
        case .invalidSSHMessage:
            return .init(
                kind: .general,
                title: "Invalid Message",
                summary: "Received a malformed SSH message.",
                detail: "A packet received from the server could not be parsed as a valid SSH message.",
                suggestion: "The server may be sending garbage data. Try a different port or check if the host is actually running SSH.",
                rawMessage: raw
            )
        case .unsupportedVersion:
            return .init(
                kind: .general,
                title: "Unsupported SSH Version",
                summary: "The server uses an unsupported SSH version.",
                detail: "The server advertised an SSH protocol version that is not supported. Only SSH-2 is supported.",
                suggestion: "Upgrade the server's OpenSSH to a version that supports SSH-2.",
                rawMessage: raw
            )
        case .invalidHostKeyForKeyExchange:
            return .init(
                kind: .handshake,
                title: "Host Key Type Mismatch",
                summary: "Host key type doesn't match key exchange.",
                detail: "The server presented a different type of host key from the one it had just agreed to use. The server may be misconfigured, or someone may be intercepting the connection. Termex ended the connection.",
                suggestion: "Keep any stored key for this server in Known Hosts. Ask the server's administrator to check the HostKey and HostKeyAlgorithms settings in sshd_config.",
                rawMessage: raw
            )
        case .unknownPublicKey:
            return .init(
                kind: .general,
                title: "Unknown Key Type",
                summary: "The server uses an unrecognised public key type.",
                detail: "The server's host key is of an algorithm that this client does not recognise.",
                suggestion: "The server may be using a very old or non-standard key algorithm. Check the server's HostKey settings in sshd_config.",
                rawMessage: raw
            )
        case .invalidCertificate:
            return .init(
                kind: .general,
                title: "Invalid Certificate",
                summary: "The server's certificate is invalid.",
                detail: "Certificate validation failed for the server's presented certificate.",
                suggestion: "Check that the certificate authority and certificate on the server are correctly configured.",
                rawMessage: raw
            )
        case .weakSharedSecret:
            return .init(
                kind: .general,
                title: "Weak Key Exchange",
                summary: "Key exchange produced a weak shared secret.",
                detail: "The Diffie-Hellman key exchange resulted in a secret that is too weak to be secure. The connection was aborted to protect your security.",
                suggestion: "This is usually a server-side issue. Ask your server administrator to disable weak DH groups (add 'KexAlgorithms curve25519-sha256' to sshd_config).",
                rawMessage: raw
            )
        case .flowControlViolation:
            return .init(
                kind: .general,
                title: "Flow Control Error",
                summary: "SSH flow control was violated.",
                detail: "The remote peer sent more data than the negotiated window size allowed.",
                suggestion: "This is a server-side bug. Try reconnecting or report the issue to the server administrator.",
                rawMessage: raw
            )
        case .globalRequestRefused:
            return .init(
                kind: .refused,
                title: "Request Refused",
                summary: "A global SSH request was refused.",
                detail: "The server refused a global SSH request (such as a keepalive or port-forward request).",
                suggestion: "If this occurred during port forwarding, check that GatewayPorts and AllowTcpForwarding are enabled on the server.",
                rawMessage: raw
            )
        default:
            return .init(
                kind: .general,
                title: "SSH Error",
                summary: "An SSH protocol error occurred.",
                detail: "Error type: \(type)",
                suggestion: "Check the server is reachable and try again.",
                rawMessage: raw
            )
        }
    }

    // MARK: NIOCore ChannelError

    private static func fromChannel(_ e: ChannelError) -> SSHDiagnostic {
        switch e {
        case .connectTimeout:
            return .init(
                kind: .timeout,
                title: "Connection Timed Out",
                summary: "Could not reach the server in time.",
                detail: "The TCP connection attempt did not complete within the timeout period. The server may be offline, the address may be wrong, or a firewall is silently dropping packets.",
                suggestion: "Verify the hostname and port, check that the server is online, and ensure no firewall is blocking port 22 (or your custom SSH port). On a slow network, choose a longer Connection Timeout in Settings > Connections.",
                rawMessage: "ChannelError.connectTimeout"
            )
        case .eof:
            return .init(
                kind: .disconnected,
                title: "Connection Closed",
                summary: "The server closed the connection.",
                detail: "The remote peer closed its end of the connection (EOF). This can happen if the server terminates the session, an idle timeout fires, or the server process crashes.",
                suggestion: "Try reconnecting. If it keeps happening, check /var/log/auth.log on the server for clues.",
                rawMessage: "ChannelError.eof"
            )
        case .ioOnClosedChannel:
            return .init(
                kind: .disconnected,
                title: "Channel Closed",
                summary: "I/O attempted on a closed channel.",
                detail: "An SSH operation was attempted on a channel that was already closed. This usually means the connection dropped while an operation was in progress.",
                suggestion: "Reconnect to the server.",
                rawMessage: "ChannelError.ioOnClosedChannel"
            )
        case .outputClosed:
            return .init(
                kind: .disconnected,
                title: "Output Closed",
                summary: "The connection output was closed.",
                detail: "The output side of the connection was closed, preventing further data from being sent.",
                suggestion: "Reconnect to the server.",
                rawMessage: "ChannelError.outputClosed"
            )
        case .inputClosed:
            return .init(
                kind: .disconnected,
                title: "Input Closed",
                summary: "The connection input was closed.",
                detail: "The input side of the connection was closed by the remote peer.",
                suggestion: "Reconnect to the server.",
                rawMessage: "ChannelError.inputClosed"
            )
        case .connectPending:
            return .init(
                kind: .general,
                title: "Already Connecting",
                summary: "A connection attempt is already in progress.",
                detail: "A connection to this server is already being established.",
                suggestion: "Wait for the current connection attempt to complete or timeout.",
                rawMessage: "ChannelError.connectPending"
            )
        default:
            return .init(
                kind: .general,
                title: "Network Error",
                summary: "A network channel error occurred.",
                detail: String(describing: e),
                suggestion: "Check your network connection and try again.",
                rawMessage: String(describing: e)
            )
        }
    }

    // MARK: NIOPosix connect

    /// Takes the parts of a `NIOConnectionError`, which only SwiftNIO can create.
    static func fromConnect(lookupError: Error?, attemptErrors: [Error]) -> SSHDiagnostic {
        // One error per address. An address without a route, often the IPv6 one, says less
        // than the answer that another address gave.
        let answered = attemptErrors.first { error in
            guard let code = (error as? IOError)?.errnoCode else { return true }
            return code != ENETUNREACH && code != EHOSTUNREACH
        }
        if let attempt = answered ?? attemptErrors.first {
            return from(attempt)
        }
        return .init(
            kind: .general,
            title: "Host Not Found",
            summary: "No server was found under this host name.",
            detail: "The name lookup returned no address. The name may be misspelled, it may exist only on another network or VPN, or you may be offline.",
            suggestion: "Check the spelling of the host name and your network or VPN connection, or use the server's IP address.",
            rawMessage: lookupError.map { String(describing: $0) } ?? "The name lookup returned no address."
        )
    }

    // MARK: SSHFPError

    private static func fromSSHFP(_ e: SSHFPError) -> SSHDiagnostic {
        switch e {
        case .mismatch(let hostname):
            return .init(
                kind: .handshake,
                title: "Host Key Mismatch in DNS",
                summary: "The server's host key does not match its DNS records.",
                detail: "The SSHFP records for \(hostname) list a different host key from the one the server presented. The records may be out of date, or someone may be intercepting the connection. Termex did not connect.",
                suggestion: "Do not connect until you have compared the host key with the server's own. If the server's key is right, its SSHFP records need to be updated.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        }
    }

    // MARK: KnownHostsError

    private static func fromKnownHosts(_ e: KnownHostsError, routeNote: String = "") -> SSHDiagnostic {
        switch e {
        case .keyMismatch(let hostname, let port, let expected, let received):
            return .init(
                kind: .hostKeyChanged,
                title: "Host Key Changed",
                summary: "The server's identity has changed.",
                detail: """
                The host key for \(hostname):\(port) no longer matches what was previously trusted.

                Expected: \(expected)
                Received: \(received)

                This could indicate a legitimate server rebuild — or a man-in-the-middle attack. Do not proceed unless you are certain the server changed its key intentionally.\(routeNote)
                """,
                suggestion: "If you rebuilt or reinstalled the server, tap \"Update Key & Reconnect\" to accept the new key.",
                rawMessage: e.errorDescription ?? String(describing: e),
                autoFix: .updateHostKey(hostname: hostname, port: port),
                keyChange: KeyChange(hostname: hostname, port: port, expected: expected, received: received)
            )
        case .trustDenied(let hostname, let port):
            return .init(
                kind: .general,
                title: "Host Not Trusted",
                summary: "Connection refused — host key not accepted.",
                detail: "You chose not to trust the host key presented by \(hostname):\(port). The connection was aborted.",
                suggestion: "Tap the server again and approve the host key when prompted to establish a trusted connection.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        case .persistenceFailed:
            return .init(
                kind: .general,
                title: "Known Hosts Error",
                summary: "The host trust change could not be saved.",
                detail: "Termex could not update its saved known-hosts record, so the same trust prompt or mismatch may appear again.",
                suggestion: "Retry the action. If it persists, reopen the app and try again.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        }
    }

    // MARK: AuthResolutionError

    private static func fromAuthResolution(_ e: AuthResolutionError) -> SSHDiagnostic {
        switch e {
        case .missingPassword:
            return .init(
                kind: .authentication,
                title: "Missing Password",
                summary: "No saved password is available.",
                detail: "Termex has no password for this connection on this device, and no key that it could use instead.",
                suggestion: "Enter the password to connect. To keep it for a saved server, enter it under Edit Server, or choose a key there.",
                rawMessage: e.errorDescription ?? String(describing: e),
                autoFix: .retryWithPassword(password: "")
            )
        case .missingKeys:
            return .init(
                kind: .authentication,
                title: "Missing Key",
                summary: "No usable SSH key is available.",
                detail: "This server requires key-based authentication, but Termex could not resolve an imported key that matches the connection settings.",
                suggestion: "Import the correct private key and make sure any IdentityFile from SSH config matches an imported key name.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        case .keyUnlockFailed(let name):
            return .init(
                kind: .authentication,
                title: "Key Unlock Failed",
                summary: "A private key could not be unlocked.",
                detail: "Termex tried to use \(name), but the saved or entered passphrase did not unlock the key.",
                suggestion: "Update the passphrase for that key, or try a different key for this server.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        case .keyUnreadable(let failures):
            return .init(
                kind: .authentication,
                title: "Key Could Not Be Read",
                summary: failures.count == 1 ? "A configured key could not be used." : "None of the configured keys could be used.",
                detail: failures.map(\.message).joined(separator: " "),
                suggestion: "Re-import the key, correct its passphrase, or choose a different key for this server. Termex did not try to sign in without a key.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        case .missingProxyJumpCredentials(let host):
            return .init(
                kind: .authentication,
                title: "Proxy Jump Not Ready",
                summary: "The jump host has no usable credentials.",
                detail: "The connection requires a proxy jump through \(host), but Termex could not resolve saved credentials or matching config identities for that hop.",
                suggestion: "Save the jump host as a server and enter its password there, or import the key referenced by its SSH config.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        case .jumpHostNotFound(let serverName):
            return .init(
                kind: .general,
                title: "Jump Host Not Found",
                summary: "The saved jump host does not exist.",
                detail: "\"\(serverName)\" connects through a jump host that is no longer saved in Termex. Termex did not try a direct connection.",
                suggestion: "Edit \"\(serverName)\" and choose another jump host or a direct connection. If you use iCloud sync, the jump host may still be on its way.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        case .jumpHostCycle(let serverName):
            return .init(
                kind: .general,
                title: "Jump Host Cycle Detected",
                summary: "The proxy chain forms a loop.",
                detail: "Following the jump host chain leads back to \"\(serverName)\", creating an infinite loop that cannot be connected.",
                suggestion: "Edit the jump host configuration to break the cycle. Each hop must eventually reach a server with no further jump host.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        }
    }

    /// The user opened another server, so the jump host that needs the answer is named everywhere.
    private static func fromJumpHostCredentials(_ e: JumpHostCredentialsError) -> SSHDiagnostic {
        let reason = fromAuthResolution(e.reason)
        return .init(
            kind: .authentication,
            title: reason.title,
            summary: "Jump host \(e.name): \(reason.summary)",
            detail: "The connection goes through \(e.host.username)@\(e.host.hostname):\(e.host.port). \(reason.detail)",
            suggestion: "Enter the password of \(e.name) to connect. It is sent to this jump host only. To keep it, enter it under Edit Server of the jump host, or save the jump host as a server first.",
            rawMessage: e.errorDescription ?? String(describing: e),
            autoFix: .retryWithPassword(password: "")
        )
    }

    // MARK: SSHConnectionFailure

    /// Adds which server failed and what it had to say to the text for the reason.
    private static func fromConnectionFailure(_ e: SSHConnectionFailure) -> SSHDiagnostic {
        let base = fromSSHCore(e.reason)
        var summary = base.summary
        var detail = base.detail
        var suggestion = base.suggestion
        var rawMessage = base.rawMessage
        if let hop = e.jumpHost {
            let name = "\(hop.username)@\(hop.hostname):\(hop.port)"
            summary = base.autoFix != nil
                ? "The jump host \(hop.hostname) rejected your credentials."
                : "The jump host \(hop.hostname) could not be used. \(base.summary)"
            detail = "This happened at the jump host \(name), before the server itself was reached. \(base.detail)"
            if base.autoFix != nil {
                suggestion = "Enter the password for the jump host \(name) below, or correct its login where the jump host is set up."
            }
            rawMessage += " at jump host \(name)"
        }
        if let banner = e.banner {
            detail += "\n\nMessage from the server:\n\(banner)"
        }
        return .init(
            kind: base.kind,
            title: base.title,
            summary: summary,
            detail: detail,
            suggestion: suggestion,
            rawMessage: rawMessage,
            autoFix: base.autoFix
        )
    }

    // MARK: SSHRequestRefusedError

    private static func fromRefusedRequest(_ e: SSHRequestRefusedError) -> SSHDiagnostic {
        .init(
            kind: .refused,
            title: "Request Refused",
            summary: e.errorDescription ?? "The server refused what Termex asked for.",
            detail: "The login succeeded, but this account may not do what Termex asked for. Some accounts are limited to file transfers or to one fixed command.",
            suggestion: "Ask the server's administrator what this account is allowed to do, or log in with another account.",
            rawMessage: "SSHRequestRefusedError.\(e)"
        )
    }

    // MARK: SSHCoreError

    private static func fromSSHCore(_ e: SSHCoreError) -> SSHDiagnostic {
        switch e {
        case .invalidKey(let reason):
            return .init(
                kind: .authentication,
                title: "Key Could Not Be Used",
                summary: "None of the configured keys could be read.",
                detail: reason,
                suggestion: "Check the key in Keys, re-import it if needed, or enter its passphrase again.",
                rawMessage: "SSHCoreError.invalidKey"
            )
        case .timeout:
            return .init(
                kind: .timeout,
                title: "Operation Timed Out",
                summary: "The SSH operation timed out.",
                detail: "The connection took longer than allowed, for example because the network is slow or the server is under heavy load. A connection also ends when a question about a new host key stays unanswered for too long.",
                suggestion: "Try again. If you were still checking the host key, have the server's fingerprint ready first. Otherwise check your network connection.",
                rawMessage: "SSHCoreError.timeout"
            )
        case .connectionLost:
            return .init(
                kind: .disconnected,
                title: "Connection Lost",
                summary: "The SSH connection was lost.",
                detail: "The SSH session dropped unexpectedly. This can be caused by network instability, a server-side idle timeout, or the server restarting.",
                suggestion: "Tap Reconnect to try again. If idle sessions keep dropping, turn on Keep-Alive in Settings > Connections.",
                rawMessage: "SSHCoreError.connectionLost"
            )
        case .authenticationFailed:
            return .init(
                kind: .authentication,
                title: "Authentication Failed",
                summary: "The server rejected your credentials.",
                detail: "All offered authentication methods (password, keys) were rejected by the server. The server disconnected after exhausting authentication attempts.",
                suggestion: "Enter a password below to try again, or verify that your public key is in ~/.ssh/authorized_keys on the server.",
                rawMessage: "SSHCoreError.authenticationFailed",
                autoFix: .retryWithPassword(password: "")
            )
        case .hostKeyValidationUnavailable:
            return .init(
                kind: .general,
                title: "Not Ready",
                summary: "Host key validator not yet initialised.",
                detail: "The app's host key validation system has not finished starting up. This can happen if you connect immediately after launching the app.",
                suggestion: "Wait a moment and try connecting again.",
                rawMessage: "SSHCoreError.hostKeyValidationUnavailable"
            )
        case .connectionsDisabled:
            return .init(
                kind: .demoMode,
                title: "Demo Mode Active",
                summary: "Live connections are off in Demo Mode.",
                detail: "Demo Mode disables all live network connections.",
                suggestion: "Leave Demo Mode in Settings to connect.",
                rawMessage: "SSHCoreError.connectionsDisabled"
            )
        case .invalidChannel:
            return .init(
                kind: .general,
                title: "Invalid Channel",
                summary: "SSH channel type mismatch.",
                detail: "An internal error occurred while opening the session channel.",
                suggestion: "Try reconnecting. If this persists, please report it.",
                rawMessage: "SSHCoreError.invalidChannel"
            )
        }
    }

    // MARK: POSIX

    private static func fromPOSIX(_ e: NSError) -> SSHDiagnostic {
        switch Int32(e.code) {
        case ECONNREFUSED:
            return .init(
                kind: .refused,
                title: "Connection Refused",
                summary: "The server refused the connection.",
                detail: "The TCP connection was actively refused. The configured host is reachable, but nothing accepted the connection on that port.",
                suggestion: "Check the port number under Edit Server. Check that sshd is running: 'sudo systemctl status ssh' or 'sudo service ssh status' on the server.",
                rawMessage: "POSIX ECONNREFUSED (\(e.code)): \(e.localizedDescription)"
            )
        case ETIMEDOUT:
            return .init(
                kind: .timeout,
                title: "Connection Timed Out",
                summary: "No response from the server.",
                detail: "The connection attempt timed out. The server may be unreachable, offline, or a firewall is silently dropping the packets.",
                suggestion: "Check that the hostname/IP and port are correct. Ensure port 22 (or your SSH port) is open in the server's firewall.",
                rawMessage: "POSIX ETIMEDOUT (\(e.code))"
            )
        case ENETUNREACH, EHOSTUNREACH:
            return .init(
                kind: .general,
                title: "Host Unreachable",
                summary: "Cannot reach the server.",
                detail: "The network route to the server does not exist. You may be offline, on a different network, or the server's IP address may have changed.",
                suggestion: "Check your internet connection. If using a private IP, ensure you are on the same network or VPN and that Termex has Local Network access in the iOS Settings app.",
                rawMessage: "POSIX ENETUNREACH/EHOSTUNREACH (\(e.code))"
            )
        case ENOTCONN:
            return .init(
                kind: .general,
                title: "Not Connected",
                summary: "No active connection.",
                detail: "An operation was attempted on a socket that is not connected.",
                suggestion: "Reconnect to the server.",
                rawMessage: "POSIX ENOTCONN (\(e.code))"
            )
        case ECONNRESET:
            return .init(
                kind: .general,
                title: "Connection Reset",
                summary: "The server reset the connection.",
                detail: "The server forcibly closed the connection (TCP RST). This can happen if sshd crashes, the server reboots, or the connection is terminated by a firewall rule.",
                suggestion: "Check the server is still running. If using a firewall like fail2ban, verify your IP is not blocked.",
                rawMessage: "POSIX ECONNRESET (\(e.code))"
            )
        case EADDRINUSE:
            return .init(
                kind: .general,
                title: "Port in Use",
                summary: "The local port is already in use.",
                detail: "Another forward or app on this device is already listening on this port.",
                suggestion: "Stop the other forward, or choose a different local port.",
                rawMessage: "POSIX EADDRINUSE (\(e.code))"
            )
        default:
            return .init(
                kind: .general,
                title: "Network Error",
                summary: "A system network error occurred.",
                detail: e.localizedDescription,
                suggestion: "Check your network connection and server availability.",
                rawMessage: "POSIX error \(e.code): \(e.localizedDescription)"
            )
        }
    }
}

// MARK: - Rich Error Sheet View

struct SSHErrorView: View {
    let diagnostic: SSHDiagnostic
    /// Configured keys that were left out of this attempt, each with its reason.
    let skippedKeys: [String]
    /// Whether to keep the typed password for this server; nil where it cannot be kept.
    let savesPassword: Binding<Bool>?
    let onReconnect: (() -> Void)?
    let onAutoFix: ((SSHDiagnostic.AutoFix) -> Void)?
    let onDismiss: () -> Void

    @State private var copied = false
    @State private var enteredPassword = ""
    @State private var showingExplanation = false

    init(
        diagnostic: SSHDiagnostic,
        skippedKeys: [String] = [],
        savesPassword: Binding<Bool>? = nil,
        onReconnect: (() -> Void)? = nil,
        onAutoFix: ((SSHDiagnostic.AutoFix) -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.diagnostic = diagnostic
        self.skippedKeys = diagnostic.kind == .authentication ? skippedKeys : []
        self.savesPassword = savesPassword
        self.onReconnect = onReconnect
        self.onAutoFix = onAutoFix
        self.onDismiss = onDismiss
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Icon + summary
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: diagnostic.kind.iconName)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(diagnostic.kind.iconColor)
                            .frame(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(diagnostic.summary)
                                .font(TermexDesign.Typography.sheetTitle)
                            Text(diagnostic.title)
                                .font(TermexDesign.Typography.helper)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 2)

                    Divider()

                    if let change = diagnostic.keyChange {
                        keyChangeBlock(change)
                    } else {
                    // What happened
                    infoBlock(
                        icon: "info",
                        heading: "Likely cause (Termex explanation)",
                        body: diagnostic.detail
                    )
                    }

                    // A refused login is often explained by a key that was never offered.
                    if !skippedKeys.isEmpty {
                        infoBlock(
                            icon: "key.slash",
                            heading: skippedKeys.count == 1 ? "Key Not Used" : "Keys Not Used",
                            body: skippedKeys.joined(separator: "\n")
                        )
                        .accessibilityIdentifier("sshError.skippedKeys")
                    }

                    // What to do
                    infoBlock(
                        icon: "wrench.and.screwdriver",
                        heading: "Suggested next step (Termex explanation)",
                        body: diagnostic.suggestion
                    )

                    Divider()

                    // Auto-fix action button (e.g., Update & Reconnect for host key mismatch)
                    if let fix = diagnostic.autoFix, let autoFix = onAutoFix {
                        autoFixButton(fix: fix, action: autoFix)
                    }

                    // On-device "explain this" — only when the model is ready.
                    if OnDeviceAssistant.isAvailable {
                        Button {
                            showingExplanation = true
                        } label: {
                            Label("Explain with on-device AI", systemImage: "sparkles")
                                .font(TermexDesign.Typography.action)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("sshError.explain")
                    }

                    // Raw / technical detail
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Recorded error (as reported by the connection)", systemImage: "terminal")
                            .font(TermexDesign.Typography.badge)
                            .foregroundStyle(.secondary)
                        Text(diagnostic.rawMessage)
                            .font(TermexDesign.Typography.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    // Copy button
                    Button {
                        UIPasteboard.general.string = copyPayload
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    } label: {
                        Label(copied ? "Copied!" : "Copy Details", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(TermexDesign.Typography.action)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .animation(.default, value: copied)
                }
                .padding(16)
            }
            .navigationTitle("Connection Error")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Dismiss") { onDismiss() }
                }
                if diagnostic.autoFix == nil, let reconnect = onReconnect {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Reconnect") {
                            onDismiss()
                            reconnect()
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
        }
        .presentationDetents([.fraction(0.44), .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .sheet(isPresented: $showingExplanation) {
            AssistantResultSheet(title: "Generated Explanation") {
                try await OnDeviceAssistant.explainError(
                    summary: diagnostic.summary,
                    detail: diagnostic.detail,
                    raw: diagnostic.rawMessage
                )
            }
        }
    }

    @ViewBuilder
    private func autoFixButton(fix: SSHDiagnostic.AutoFix, action: @escaping (SSHDiagnostic.AutoFix) -> Void) -> some View {
        switch fix {
        case .updateHostKey:
            Button {
                onDismiss()
                action(fix)
            } label: {
                Label("Update Key & Reconnect", systemImage: "arrow.clockwise")
                    .font(TermexDesign.Typography.action)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)

        case .retryWithPassword:
            VStack(spacing: 12) {
                SecureField("Password", text: $enteredPassword)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.password)

                if let savesPassword {
                    Toggle("Save password for this server", isOn: savesPassword)
                        .font(TermexDesign.Typography.body)
                        .accessibilityIdentifier("sshError.savePassword")
                }
                Text(savesPassword?.wrappedValue == true
                    ? "Termex saves it in the Keychain once the server has accepted it."
                    : "Termex uses it until you disconnect and does not save it.")
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    let pw = enteredPassword
                    onDismiss()
                    action(.retryWithPassword(password: pw))
                } label: {
                    Label("Connect with Password", systemImage: "key.fill")
                        .font(TermexDesign.Typography.action)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(enteredPassword.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func keyChangeBlock(_ change: SSHDiagnostic.KeyChange) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Destination").font(TermexDesign.Typography.badge).foregroundStyle(.secondary)
                Text("\(change.hostname):\(change.port)")
                    .font(TermexDesign.Typography.body)
                    .textSelection(.enabled)
            }
            fingerprintBlock(title: "Expected (trusted)", value: change.expected)
            fingerprintBlock(title: "Received (offered now)", value: change.received)
            Text("This could be a legitimate server rebuild, or someone intercepting the connection. Compare both fingerprints with the server's own before approving.")
                .font(TermexDesign.Typography.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Update Key & Reconnect replaces the stored key for \(change.hostname):\(change.port) with the received one, then reconnects and continues the connection. Dismiss leaves the stored key unchanged.")
                .font(TermexDesign.Typography.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func fingerprintBlock(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(TermexDesign.Typography.badge).foregroundStyle(.secondary)
            Text(value)
                .font(TermexDesign.Typography.body.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button("Copy", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = value
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func infoBlock(icon: String, heading: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(heading, systemImage: icon)
                .font(TermexDesign.Typography.action)
            Text(body)
                .font(TermexDesign.Typography.body)
                .foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var copyPayload: String {
        let recorded = """
        Error: \(diagnostic.title)
        Summary: \(diagnostic.summary)
        Termex explanation (generated, not recorded): \(diagnostic.detail)
        Termex suggestion (generated, not recorded): \(diagnostic.suggestion)
        Recorded error: \(diagnostic.rawMessage)
        """
        guard !skippedKeys.isEmpty else { return recorded }
        return recorded + "\nKeys not used: " + skippedKeys.joined(separator: " ")
    }
}
