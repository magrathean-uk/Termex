import Foundation
import os

/// Centralized logging for Termex
enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.magrathean.Termex"

    static let keyImport = Logger(subsystem: subsystem, category: "KeyImport")
    static let certImport = Logger(subsystem: subsystem, category: "CertImport")
    static let ssh = Logger(subsystem: subsystem, category: "SSH")
    static let session = Logger(subsystem: subsystem, category: "Session")
    static let forward = Logger(subsystem: subsystem, category: "Forward")
    static let diagnostics = Logger(subsystem: subsystem, category: "Diagnostics")
    static let picker = Logger(subsystem: subsystem, category: "DocumentPicker")
    static let general = Logger(subsystem: subsystem, category: "General")

    static func sshDebug(_ message: String, serverID: UUID? = nil) {
        capture(ssh, category: "SSH", level: "debug", message: message, serverID: serverID)
    }

    static func sessionDebug(_ message: String, serverID: UUID? = nil) {
        capture(session, category: "Session", level: "debug", message: message, serverID: serverID)
    }

    static func sessionInfo(_ message: String, serverID: UUID? = nil) {
        capture(session, category: "Session", level: "info", message: message, serverID: serverID)
    }

    static func forwardInfo(_ message: String, serverID: UUID? = nil) {
        capture(forward, category: "Forward", level: "info", message: message, serverID: serverID)
    }

    static func forwardError(_ message: String, serverID: UUID? = nil) {
        capture(forward, category: "Forward", level: "error", message: message, serverID: serverID)
    }

    static func diagnosticsInfo(_ message: String, serverID: UUID? = nil) {
        capture(diagnostics, category: "Diagnostics", level: "info", message: message, serverID: serverID)
    }

    static func diagnosticsError(_ message: String, serverID: UUID? = nil) {
        capture(diagnostics, category: "Diagnostics", level: "error", message: message, serverID: serverID)
    }

    private static func capture(_ logger: Logger, category: String, level: String, message: String, serverID: UUID?) {
        Task { @MainActor in
            DiagnosticsLogStore.shared.record(category: category, level: level, message: message, serverID: serverID)
        }
        switch level {
        case "debug":
            logger.debug("\(message, privacy: .public)")
        case "error":
            logger.error("\(message, privacy: .public)")
        default:
            logger.info("\(message, privacy: .public)")
        }
    }
}
