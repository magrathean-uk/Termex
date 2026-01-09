import Foundation
import os

/// Centralized logging for Termex
enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.magrathean.Termex"

    static let keyImport = Logger(subsystem: subsystem, category: "KeyImport")
    static let certImport = Logger(subsystem: subsystem, category: "CertImport")
    static let ssh = Logger(subsystem: subsystem, category: "SSH")
    static let picker = Logger(subsystem: subsystem, category: "DocumentPicker")
    static let general = Logger(subsystem: subsystem, category: "General")
}
