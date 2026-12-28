import Foundation

struct LiveSSHTestConfiguration {
    let host: String
    let username: String
    let name: String
    let port: String
    let keyName: String
    let keyText: String?
    let jumpHost: String?
    let password: LiveSSHPasswordConfiguration?
    let certificate: LiveSSHCertificateConfiguration?
    let jump: LiveSSHJumpConfiguration?

    static func load(read: (String) -> String?) -> LiveSSHTestConfiguration? {
        guard
            let host = read("TERMEX_UI_TEST_LIVE_HOST"),
            let username = read("TERMEX_UI_TEST_LIVE_USERNAME")
        else {
            return nil
        }

        let password = LiveSSHPasswordConfiguration.load(read: read)
        let certificate = LiveSSHCertificateConfiguration.load(read: read)
        let jump = LiveSSHJumpConfiguration.load(
            read: read,
            defaultUsername: username,
            defaultPort: read("TERMEX_UI_TEST_LIVE_PORT") ?? "22"
        )

        return LiveSSHTestConfiguration(
            host: host,
            username: username,
            name: read("TERMEX_UI_TEST_LIVE_NAME") ?? host,
            port: read("TERMEX_UI_TEST_LIVE_PORT") ?? "22",
            keyName: read("TERMEX_UI_TEST_KEY_NAME") ?? "test_id_ed25519",
            keyText: read("TERMEX_UI_TEST_KEY_TEXT"),
            jumpHost: read("TERMEX_UI_TEST_LIVE_JUMP_HOST"),
            password: password,
            certificate: certificate,
            jump: jump
        )
    }
}

struct LiveSSHPasswordConfiguration {
    let host: String
    let username: String
    let name: String
    let port: String
    let password: String

    static func load(read: (String) -> String?) -> LiveSSHPasswordConfiguration? {
        guard
            let host = read("TERMEX_UI_TEST_PASSWORD_HOST"),
            let username = read("TERMEX_UI_TEST_PASSWORD_USERNAME"),
            let password = read("TERMEX_UI_TEST_PASSWORD")
        else {
            return nil
        }

        return LiveSSHPasswordConfiguration(
            host: host,
            username: username,
            name: read("TERMEX_UI_TEST_PASSWORD_NAME_FOR_SERVER") ?? "\(host) password",
            port: read("TERMEX_UI_TEST_PASSWORD_PORT") ?? "22",
            password: password
        )
    }
}

struct LiveSSHCertificateConfiguration {
    let host: String
    let username: String
    let name: String
    let port: String
    let keyName: String
    let keyText: String?
    let certName: String
    let certText: String

    /// What the app imports. It gets the resolved name, because it has another fallback of its own.
    var launchEnvironment: [String: String] {
        ["TERMEX_UI_TEST_CERT_NAME": certName, "TERMEX_UI_TEST_CERT_TEXT": certText]
    }

    static func load(read: (String) -> String?) -> LiveSSHCertificateConfiguration? {
        guard
            let host = read("TERMEX_UI_TEST_CERT_HOST"),
            let username = read("TERMEX_UI_TEST_CERT_USERNAME"),
            let certText = read("TERMEX_UI_TEST_CERT_TEXT")
        else {
            return nil
        }
        // The app trims the name too, and takes an empty one for a missing one.
        let certName = read("TERMEX_UI_TEST_CERT_NAME")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return LiveSSHCertificateConfiguration(
            host: host,
            username: username,
            name: read("TERMEX_UI_TEST_CERT_NAME_FOR_SERVER") ?? "\(host) cert",
            port: read("TERMEX_UI_TEST_CERT_PORT") ?? "22",
            keyName: read("TERMEX_UI_TEST_CERT_KEY_NAME") ?? "cert_id_ed25519",
            keyText: read("TERMEX_UI_TEST_CERT_KEY_TEXT"),
            certName: certName.isEmpty ? "test_id_ed25519-cert.pub" : certName,
            certText: certText
        )
    }
}

struct LiveSSHJumpConfiguration {
    let host: String
    let username: String
    let name: String
    let port: String
    let targetHost: String
    let targetPort: String

    static func load(
        read: (String) -> String?,
        defaultUsername: String,
        defaultPort: String
    ) -> LiveSSHJumpConfiguration? {
        guard let host = read("TERMEX_UI_TEST_JUMP_HOST") ?? read("TERMEX_UI_TEST_LIVE_JUMP_HOST") else {
            return nil
        }

        return LiveSSHJumpConfiguration(
            host: host,
            username: read("TERMEX_UI_TEST_JUMP_USERNAME") ?? defaultUsername,
            name: read("TERMEX_UI_TEST_JUMP_NAME") ?? "\(host) jump",
            port: read("TERMEX_UI_TEST_JUMP_PORT") ?? defaultPort,
            targetHost: read("TERMEX_UI_TEST_JUMP_TARGET_HOST") ?? read("TERMEX_UI_TEST_LIVE_HOST") ?? host,
            targetPort: read("TERMEX_UI_TEST_JUMP_TARGET_PORT") ?? read("TERMEX_UI_TEST_LIVE_PORT") ?? defaultPort
        )
    }
}
