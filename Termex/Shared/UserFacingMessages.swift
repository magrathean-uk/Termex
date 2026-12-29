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
                return "Select your ~/.ssh/config file or .ssh folder to import SSH config hosts."
            case .accessDenied:
                return "Termex couldn't access the selected SSH config location. Re-import it and allow access."
            case .configFileMissing:
                return "The selected SSH config location does not contain a config file."
            case .removalFailed:
                return "Termex couldn't remove the imported SSH config, so it is still in use. Try again."
            case .changedDuringImport:
                return "The SSH config changed while this file was being read. Import it again to replace the newer change."
            }
        }

        return "Couldn't read SSH config. \(error.localizedDescription)"
    }

    static func keyImport(_ error: Error) -> String {
        if let parserError = error as? OpenSSHKeyParserError {
            switch parserError {
            case .invalidFormat:
                return "This is not a private key that Termex can read. To convert an older key, run ssh-keygen -p -f <file> on a computer and import the result."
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

        if let fileError = error as? OpenSSHKeyFileError {
            return fileError.localizedDescription
        }

        return "Couldn't import the key. \(error.localizedDescription)"
    }

    static func certificateImport(_ error: Error) -> String {
        if let importError = error as? CertificateImportError {
            switch importError {
            case .empty:
                return "Certificate text is required."
            case .invalidFormat:
                return "This file is not a valid OpenSSH certificate. Import an OpenSSH certificate ending in -cert-v01@openssh.com."
            }
        }

        if let typeError = error as? UnsupportedCertificateTypeError {
            return typeError.localizedDescription
        }

        return "Couldn't import the certificate. \(error.localizedDescription)"
    }
}
