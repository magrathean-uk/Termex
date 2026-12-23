import NIOCore
import NIOPosix
import SwiftUI
import SSHCore
@preconcurrency import NIOSSH

// MARK: - Structured SSH Error

struct SSHDiagnostic {
    let title: String
    let summary: String        // one-liner shown in bold
    let detail: String         // paragraph explaining what this error means
    let suggestion: String     // what the user should try
    let rawMessage: String     // technical string for "Copy details"
    var isAuthFailure: Bool = false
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
            return fromNIOSSH(e)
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
        if let e = error as? SSHFPError {
            return fromSSHFP(e)
        }
        if let e = error as? AuthResolutionError {
            return fromAuthResolution(e)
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
                title: "Connection Error",
                summary: summary,
                detail: "Termex could not complete the connection.",
                suggestion: "Check this server's settings, then try again.",
                rawMessage: error.localizedDescription
            )
        }
        return SSHDiagnostic(
            title: "Connection Error",
            summary: "An unexpected error occurred.",
            detail: "The SSH connection failed with an unrecognised error.",
            suggestion: "Check your server address and credentials, then try again.",
            rawMessage: error.localizedDescription
        )
    }

    // MARK: NIOSSHError

    private static func fromNIOSSH(_ e: NIOSSHError) -> SSHDiagnostic {
        let raw = e.description
        switch e.type {
        case .keyExchangeNegotiationFailure:
            return .init(
                title: "Algorithm Mismatch",
                summary: "No common cipher or key exchange algorithm.",
                detail: """
                The client and server could not agree on a common key exchange, cipher, or MAC algorithm.

                Termex supports:
                • Ciphers: aes256-gcm@openssh.com, aes128-gcm@openssh.com, aes256-ctr, aes128-ctr
                • MACs (for CTR): hmac-sha2-256-etm@openssh.com, hmac-sha2-512-etm@openssh.com
                • Key exchange: curve25519-sha256, ecdh-sha2-nistp256/384/521

                Your server may require chacha20-poly1305 or another algorithm not yet supported.
                """,
                suggestion: "Modern OpenSSH defaults are already compatible. If you control a hardened server, ensure sshd offers one of the ciphers above (e.g. add 'Ciphers aes256-gcm@openssh.com,aes256-ctr') and restart sshd.",
                rawMessage: raw
            )
        case .invalidExchangeHashSignature:
            return .init(
                title: "Handshake Failed",
                summary: "Invalid exchange hash signature.",
                detail: "The server sent a signature during key exchange that could not be verified. This can indicate a misconfigured server, a man-in-the-middle attack, or a bug in the server's SSH implementation.",
                suggestion: "Verify the server's host key is trusted. If the key changed recently, remove the old entry in Known Hosts and reconnect.",
                rawMessage: raw
            )
        case .invalidUserAuthSignature:
            return .init(
                title: "Auth Signature Invalid",
                summary: "Your key's signature was rejected.",
                detail: "The server rejected the cryptographic signature produced by your private key during public-key authentication.",
                suggestion: "Ensure the correct private key is selected and that the matching public key is in ~/.ssh/authorized_keys on the server.",
                rawMessage: raw,
                isAuthFailure: true
            )
        case .channelSetupRejected:
            return .init(
                title: "Session Rejected",
                summary: "The server rejected the session channel.",
                detail: "After authentication succeeded, the server refused to open a shell channel. This can happen if the account has shell access disabled, or if the server hit its MaxSessions limit.",
                suggestion: "Verify the user account has shell access on the server (check /etc/passwd and sshd_config AllowUsers/DenyUsers).",
                rawMessage: raw
            )
        case .tcpShutdown:
            return .init(
                title: "Connection Closed",
                summary: "The server closed the connection.",
                detail: "The TCP connection was shut down by the remote server without a clean SSH disconnect. This is often caused by the server restarting its SSH daemon, an idle timeout, or a firewall dropping the connection.",
                suggestion: "Check if the server is still online and if any idle-timeout settings are configured. Re-connect to continue.",
                rawMessage: raw
            )
        case .protocolViolation:
            return .init(
                title: "Protocol Violation",
                summary: "The server sent an unexpected message.",
                detail: "The remote server sent a message that violates the SSH protocol specification. This can happen with non-standard SSH servers or when connecting to a service that is not SSH on the given port.",
                suggestion: "Confirm you are connecting to an SSH service (not HTTP or another protocol) on the correct port.",
                rawMessage: raw
            )
        case .invalidSSHMessage:
            return .init(
                title: "Invalid Message",
                summary: "Received a malformed SSH message.",
                detail: "A packet received from the server could not be parsed as a valid SSH message.",
                suggestion: "The server may be sending garbage data. Try a different port or check if the host is actually running SSH.",
                rawMessage: raw
            )
        case .unsupportedVersion:
            return .init(
                title: "Unsupported SSH Version",
                summary: "The server uses an unsupported SSH version.",
                detail: "The server advertised an SSH protocol version that is not supported. Only SSH-2 is supported.",
                suggestion: "Upgrade the server's OpenSSH to a version that supports SSH-2.",
                rawMessage: raw
            )
        case .invalidHostKeyForKeyExchange:
            return .init(
                title: "Host Key Type Mismatch",
                summary: "Host key type doesn't match key exchange.",
                detail: "The server provided a host key whose type does not match the algorithm negotiated during key exchange.",
                suggestion: "This may indicate a server misconfiguration. Try removing the known host entry and reconnecting.",
                rawMessage: raw
            )
        case .unknownPublicKey:
            return .init(
                title: "Unknown Key Type",
                summary: "The server uses an unrecognised public key type.",
                detail: "The server's host key is of an algorithm that this client does not recognise.",
                suggestion: "The server may be using a very old or non-standard key algorithm. Check the server's HostKey settings in sshd_config.",
                rawMessage: raw
            )
        case .invalidCertificate:
            return .init(
                title: "Invalid Certificate",
                summary: "The server's certificate is invalid.",
                detail: "Certificate validation failed for the server's presented certificate.",
                suggestion: "Check that the certificate authority and certificate on the server are correctly configured.",
                rawMessage: raw
            )
        case .weakSharedSecret:
            return .init(
                title: "Weak Key Exchange",
                summary: "Key exchange produced a weak shared secret.",
                detail: "The Diffie-Hellman key exchange resulted in a secret that is too weak to be secure. The connection was aborted to protect your security.",
                suggestion: "This is usually a server-side issue. Ask your server administrator to disable weak DH groups (add 'KexAlgorithms curve25519-sha256' to sshd_config).",
                rawMessage: raw
            )
        case .flowControlViolation:
            return .init(
                title: "Flow Control Error",
                summary: "SSH flow control was violated.",
                detail: "The remote peer sent more data than the negotiated window size allowed.",
                suggestion: "This is a server-side bug. Try reconnecting or report the issue to the server administrator.",
                rawMessage: raw
            )
        case .globalRequestRefused:
            return .init(
                title: "Request Refused",
                summary: "A global SSH request was refused.",
                detail: "The server refused a global SSH request (such as a keepalive or port-forward request).",
                suggestion: "If this occurred during port forwarding, check that GatewayPorts and AllowTcpForwarding are enabled on the server.",
                rawMessage: raw
            )
        default:
            return .init(
                title: "SSH Error",
                summary: "An SSH protocol error occurred.",
                detail: "Error type: \(e.type)",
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
                title: "Connection Timed Out",
                summary: "Could not reach the server in time.",
                detail: "The TCP connection attempt did not complete within the timeout period. The server may be offline, the address may be wrong, or a firewall is silently dropping packets.",
                suggestion: "Verify the hostname and port, check that the server is online, and ensure no firewall is blocking port 22 (or your custom SSH port).",
                rawMessage: "ChannelError.connectTimeout"
            )
        case .eof:
            return .init(
                title: "Connection Closed",
                summary: "The server closed the connection.",
                detail: "The remote peer closed its end of the connection (EOF). This can happen if the server terminates the session, an idle timeout fires, or the server process crashes.",
                suggestion: "Try reconnecting. If it keeps happening, check /var/log/auth.log on the server for clues.",
                rawMessage: "ChannelError.eof"
            )
        case .ioOnClosedChannel:
            return .init(
                title: "Channel Closed",
                summary: "I/O attempted on a closed channel.",
                detail: "An SSH operation was attempted on a channel that was already closed. This usually means the connection dropped while an operation was in progress.",
                suggestion: "Reconnect to the server.",
                rawMessage: "ChannelError.ioOnClosedChannel"
            )
        case .outputClosed:
            return .init(
                title: "Output Closed",
                summary: "The connection output was closed.",
                detail: "The output side of the connection was closed, preventing further data from being sent.",
                suggestion: "Reconnect to the server.",
                rawMessage: "ChannelError.outputClosed"
            )
        case .inputClosed:
            return .init(
                title: "Input Closed",
                summary: "The connection input was closed.",
                detail: "The input side of the connection was closed by the remote peer.",
                suggestion: "Reconnect to the server.",
                rawMessage: "ChannelError.inputClosed"
            )
        case .connectPending:
            return .init(
                title: "Already Connecting",
                summary: "A connection attempt is already in progress.",
                detail: "A connection to this server is already being established.",
                suggestion: "Wait for the current connection attempt to complete or timeout.",
                rawMessage: "ChannelError.connectPending"
            )
        default:
            return .init(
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
                title: "Host Key Mismatch in DNS",
                summary: "The server's host key does not match its DNS records.",
                detail: "The SSHFP records for \(hostname) list a different host key from the one the server presented. The records may be out of date, or someone may be intercepting the connection. Termex did not connect.",
                suggestion: "Do not connect until you have compared the host key with the server's own. If the server's key is right, its SSHFP records need to be updated.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        }
    }

    // MARK: KnownHostsError

    private static func fromKnownHosts(_ e: KnownHostsError) -> SSHDiagnostic {
        switch e {
        case .keyMismatch(let hostname, let port, let expected, let received):
            return .init(
                title: "⚠️ Host Key Changed",
                summary: "The server's identity has changed.",
                detail: """
                The host key for \(hostname):\(port) no longer matches what was previously trusted.

                Expected: \(expected)
                Received: \(received)

                This could indicate a legitimate server rebuild — or a man-in-the-middle attack. Do not proceed unless you are certain the server changed its key intentionally.
                """,
                suggestion: "If you rebuilt or reinstalled the server, tap \"Update & Reconnect\" to accept the new key.",
                rawMessage: e.errorDescription ?? String(describing: e),
                autoFix: .updateHostKey(hostname: hostname, port: port),
                keyChange: KeyChange(hostname: hostname, port: port, expected: expected, received: received)
            )
        case .trustDenied(let hostname, let port):
            return .init(
                title: "Host Not Trusted",
                summary: "Connection refused — host key not accepted.",
                detail: "You chose not to trust the host key presented by \(hostname):\(port). The connection was aborted.",
                suggestion: "Tap the server again and approve the host key when prompted to establish a trusted connection.",
                rawMessage: e.errorDescription ?? String(describing: e)
            )
        case .persistenceFailed:
            return .init(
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
                title: "Missing Password",
                summary: "No saved password is available.",
                detail: "Termex has no password for this connection on this device, and no key that it could use instead.",
                suggestion: "Enter the password to connect. To keep it for a saved server, enter it under Edit Server, or choose a key there.",
                rawMessage: e.errorDescription ?? String(describing: e),
                isAuthFailure: true,
                autoFix: .retryWithPassword(password: "")
            )
        case .missingKeys:
            return .init(
                title: "Missing Key",
                summary: "No usable SSH key is available.",
                detail: "This server requires key-based authentication, but Termex could not resolve an imported key that matches the connection settings.",
                suggestion: "Import the correct private key and make sure any IdentityFile from SSH config matches an imported key name.",
                rawMessage: e.errorDescription ?? String(describing: e),
                isAuthFailure: true
            )
        case .keyUnlockFailed(let name):
            return .init(
                title: "Key Unlock Failed",
                summary: "A private key could not be unlocked.",
                detail: "Termex tried to use \(name), but the saved or entered passphrase did not unlock the key.",
                suggestion: "Update the passphrase for that key, or try a different key for this server.",
                rawMessage: e.errorDescription ?? String(describing: e),
                isAuthFailure: true
            )
        case .keyUnreadable(let failures):
            return .init(
                title: "Key Could Not Be Read",
                summary: failures.count == 1 ? "A configured key could not be used." : "None of the configured keys could be used.",
                detail: failures.map(\.message).joined(separator: " "),
                suggestion: "Re-import the key, correct its passphrase, or choose a different key for this server. Termex did not try to sign in without a key.",
                rawMessage: e.errorDescription ?? String(describing: e),
                isAuthFailure: true
            )
        case .missingProxyJumpCredentials(let host):
            return .init(
                title: "Proxy Jump Not Ready",
                summary: "The jump host has no usable credentials.",
                detail: "The connection requires a proxy jump through \(host), but Termex could not resolve saved credentials or matching config identities for that hop.",
                suggestion: "Save the jump host as a server and enter its password there, or import the key referenced by its SSH config.",
                rawMessage: e.errorDescription ?? String(describing: e),
                isAuthFailure: true
            )
        case .jumpHostNotFound(let serverName):
            return .init(
                title: "Jump Host Not Found",
                summary: "The configured jump host does not exist.",
                detail: "The connection references a jump host \"\(serverName)\" that is no longer saved in Termex.",
                suggestion: "Edit this server's proxy/jump host setting and choose an existing server, or re-create the missing jump host.",
                rawMessage: e.errorDescription ?? String(describing: e),
                isAuthFailure: false
            )
        case .jumpHostCycle(let serverName):
            return .init(
                title: "Jump Host Cycle Detected",
                summary: "The proxy chain forms a loop.",
                detail: "Following the jump host chain leads back to \"\(serverName)\", creating an infinite loop that cannot be connected.",
                suggestion: "Edit the jump host configuration to break the cycle. Each hop must eventually reach a server with no further jump host.",
                rawMessage: e.errorDescription ?? String(describing: e),
                isAuthFailure: false
            )
        }
    }

    // MARK: SSHCoreError

    private static func fromSSHCore(_ e: SSHCoreError) -> SSHDiagnostic {
        switch e {
        case .invalidKey(let reason):
            return .init(
                title: "Key Could Not Be Used",
                summary: "None of the configured keys could be read.",
                detail: reason,
                suggestion: "Check the key in Keys, re-import it if needed, or enter its passphrase again.",
                rawMessage: "SSHCoreError.invalidKey",
                isAuthFailure: true
            )
        case .timeout:
            return .init(
                title: "Operation Timed Out",
                summary: "The SSH operation timed out.",
                detail: "The connection took longer than allowed. The limit includes the time in which you check a new host key. It can also run out on a slow network or when the server is under heavy load.",
                suggestion: "Try again. If you were still checking the host key, have the server's fingerprint ready first. Otherwise check your network connection.",
                rawMessage: "SSHCoreError.timeout"
            )
        case .connectionLost:
            return .init(
                title: "Connection Lost",
                summary: "The SSH connection was lost.",
                detail: "The SSH session dropped unexpectedly. This can be caused by network instability, a server-side idle timeout, or the server restarting.",
                suggestion: "Enable Keep-Alive in server settings to prevent idle timeouts. Tap Reconnect to try again.",
                rawMessage: "SSHCoreError.connectionLost"
            )
        case .authenticationFailed:
            return .init(
                title: "Authentication Failed",
                summary: "The server rejected your credentials.",
                detail: "All offered authentication methods (password, keys) were rejected by the server. The server disconnected after exhausting authentication attempts.",
                suggestion: "Enter a password below to try again, or verify that your public key is in ~/.ssh/authorized_keys on the server.",
                rawMessage: "SSHCoreError.authenticationFailed",
                isAuthFailure: true,
                autoFix: .retryWithPassword(password: "")
            )
        case .hostKeyValidationUnavailable:
            return .init(
                title: "Not Ready",
                summary: "Host key validator not yet initialised.",
                detail: "The app's host key validation system has not finished starting up. This can happen if you connect immediately after launching the app.",
                suggestion: "Wait a moment and try connecting again.",
                rawMessage: "SSHCoreError.hostKeyValidationUnavailable"
            )
        case .connectionsDisabled:
            return .init(
                title: "Demo Mode Active",
                summary: "Live connections are off in Demo Mode.",
                detail: "Demo Mode disables all live network connections.",
                suggestion: "Leave Demo Mode in Settings to connect.",
                rawMessage: "SSHCoreError.connectionsDisabled"
            )
        case .invalidChannel:
            return .init(
                title: "Invalid Channel",
                summary: "SSH channel type mismatch.",
                detail: "An internal error occurred while opening the session channel.",
                suggestion: "Try reconnecting. If this persists, please report it.",
                rawMessage: "SSHCoreError.invalidChannel"
            )
        case .unsupportedFeature:
            return .init(
                title: "Not Supported",
                summary: "This SSH feature is not supported.",
                detail: "The requested SSH feature is not implemented in this version of the app.",
                suggestion: "Check for app updates.",
                rawMessage: "SSHCoreError.unsupportedFeature"
            )
        }
    }

    // MARK: POSIX

    private static func fromPOSIX(_ e: NSError) -> SSHDiagnostic {
        switch Int32(e.code) {
        case ECONNREFUSED:
            return .init(
                title: "Connection Refused",
                summary: "The server refused the connection.",
                detail: "The TCP connection was actively refused. The configured host is reachable, but nothing accepted the connection on that port.",
                suggestion: "Verify the port number in server settings. Check that sshd is running: 'sudo systemctl status ssh' or 'sudo service ssh status' on the server.",
                rawMessage: "POSIX ECONNREFUSED (\(e.code)): \(e.localizedDescription)"
            )
        case ETIMEDOUT:
            return .init(
                title: "Connection Timed Out",
                summary: "No response from the server.",
                detail: "The connection attempt timed out. The server may be unreachable, offline, or a firewall is silently dropping the packets.",
                suggestion: "Check that the hostname/IP and port are correct. Ensure port 22 (or your SSH port) is open in the server's firewall.",
                rawMessage: "POSIX ETIMEDOUT (\(e.code))"
            )
        case ENETUNREACH, EHOSTUNREACH:
            return .init(
                title: "Host Unreachable",
                summary: "Cannot reach the server.",
                detail: "The network route to the server does not exist. You may be offline, on a different network, or the server's IP address may have changed.",
                suggestion: "Check your internet connection. If using a private IP, ensure you are on the same network or VPN and that Termex has Local Network access in the iOS Settings app.",
                rawMessage: "POSIX ENETUNREACH/EHOSTUNREACH (\(e.code))"
            )
        case ENOTCONN:
            return .init(
                title: "Not Connected",
                summary: "No active connection.",
                detail: "An operation was attempted on a socket that is not connected.",
                suggestion: "Reconnect to the server.",
                rawMessage: "POSIX ENOTCONN (\(e.code))"
            )
        case ECONNRESET:
            return .init(
                title: "Connection Reset",
                summary: "The server reset the connection.",
                detail: "The server forcibly closed the connection (TCP RST). This can happen if sshd crashes, the server reboots, or the connection is terminated by a firewall rule.",
                suggestion: "Check the server is still running. If using a firewall like fail2ban, verify your IP is not blocked.",
                rawMessage: "POSIX ECONNRESET (\(e.code))"
            )
        case EADDRINUSE:
            return .init(
                title: "Port in Use",
                summary: "The local port is already in use.",
                detail: "Another forward or app on this device is already listening on this port.",
                suggestion: "Stop the other forward, or choose a different local port.",
                rawMessage: "POSIX EADDRINUSE (\(e.code))"
            )
        default:
            return .init(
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
    let onReconnect: (() -> Void)?
    let onAutoFix: ((SSHDiagnostic.AutoFix) -> Void)?
    let onDismiss: () -> Void

    @State private var copied = false
    @State private var enteredPassword = ""
    @State private var showingExplanation = false

    init(
        diagnostic: SSHDiagnostic,
        onReconnect: (() -> Void)? = nil,
        onAutoFix: ((SSHDiagnostic.AutoFix) -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.diagnostic = diagnostic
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
                        Image(systemName: iconName)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(iconColor)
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

    private var iconName: String {
        if diagnostic.title.contains("⚠️") { return "exclamationmark.triangle.fill" }
        if diagnostic.isAuthFailure { return "key.slash" }
        switch diagnostic.title {
        case _ where diagnostic.title.contains("Timed Out"), _ where diagnostic.title.contains("Timeout"):
            return "clock.badge.xmark"
        case _ where diagnostic.title.contains("Refused"):
            return "network.slash"
        case _ where diagnostic.title.contains("Algorithm"), _ where diagnostic.title.contains("Mismatch"):
            return "lock.trianglebadge.exclamationmark"
        case _ where diagnostic.title.contains("Closed"), _ where diagnostic.title.contains("Lost"):
            return "wifi.slash"
        default:
            return "exclamationmark.triangle.fill"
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

    private var iconColor: Color {
        if diagnostic.title.contains("⚠️") { return .orange }
        if diagnostic.isAuthFailure { return .red }
        switch diagnostic.title {
        case _ where diagnostic.title.contains("Demo"): return .yellow
        case _ where diagnostic.title.contains("Closed"), _ where diagnostic.title.contains("Lost"): return .orange
        default: return .red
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
            Text("Update Key & Reconnect replaces the stored key for \(change.hostname):\(change.port) with the received one, then reconnects and continues the connection. Cancel leaves the stored key unchanged.")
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

    private var copyPayload: String {
        """
        Error: \(diagnostic.title)
        Summary: \(diagnostic.summary)
        Termex explanation (generated, not recorded): \(diagnostic.detail)
        Termex suggestion (generated, not recorded): \(diagnostic.suggestion)
        Recorded error: \(diagnostic.rawMessage)
        """
    }
}
