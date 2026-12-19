import Foundation
import SSHCore

enum UserFacingMessage {
    static func ssh(_ error: Error, context: String? = nil) -> String {
        let diagnostic = SSHDiagnostic.from(error)
        let message = "\(diagnostic.summary) \(diagnostic.suggestion)"
        guard let context, !context.isEmpty else {
            return message
        }
        return "\(context). \(message)"
    }

    static func config(_ error: Error) -> String {
        if let configError = error as? ConfigStoreError {
            switch configError {
            case .missingBookmark:
                return "Select your `~/.ssh/config` file or `.ssh` folder to import SSH config hosts."
            case .accessDenied:
                return "Termex couldn't access the selected SSH config location. Re-import it and allow access."
            case .configFileMissing:
                return "The selected SSH config location does not contain a `config` file."
            }
        }

        return "Couldn't read SSH config. \(error.localizedDescription)"
    }

    static func keyImport(_ error: Error) -> String {
        if let parserError = error as? OpenSSHKeyParserError {
            switch parserError {
            case .invalidFormat:
                return "This key is not a valid OpenSSH private key."
            case .unsupportedCipher:
                return "This encrypted key uses a cipher that Termex does not support yet."
            case .invalidKeyType:
                return "This key type is not supported by Termex."
            case .invalidKeyData:
                return "The key data is incomplete or corrupted."
            case .encryptedKeyUnsupported:
                return "This key is encrypted. Enter its passphrase now, or import it and unlock it when you connect."
            case .unsupportedKDFRounds:
                return "This key asks for an unreasonable amount of key-derivation work, so Termex rejected it."
            }
        }

        return "Couldn't import the key. \(error.localizedDescription)"
    }

    static func certificateImport(_ error: Error) -> String {
        if let importError = error as? CertificateImportError {
            switch importError {
            case .empty:
                return "Certificate text is required."
            case .invalidFormat:
                return "This file is not a valid OpenSSH certificate. Import an OpenSSH certificate ending in `-cert-v01@openssh.com`."
            }
        }

        return "Couldn't import the certificate. \(error.localizedDescription)"
    }
}
