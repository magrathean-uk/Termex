import Foundation

struct LiveSSHTestConfiguration {
    let host: String
    let username: String
    let name: String
    let port: String
    let keyName: String
    let keyText: String?
    let jumpHost: String?

    static func load(read: (String) -> String?) -> LiveSSHTestConfiguration? {
        guard
            let host = read("TERMEX_UI_TEST_LIVE_HOST"),
            let username = read("TERMEX_UI_TEST_LIVE_USERNAME")
        else {
            return nil
        }

        return LiveSSHTestConfiguration(
            host: host,
            username: username,
            name: read("TERMEX_UI_TEST_LIVE_NAME") ?? host,
            port: read("TERMEX_UI_TEST_LIVE_PORT") ?? "22",
            keyName: read("TERMEX_UI_TEST_KEY_NAME") ?? "test_id_ed25519",
            keyText: read("TERMEX_UI_TEST_KEY_TEXT"),
            jumpHost: read("TERMEX_UI_TEST_LIVE_JUMP_HOST")
        )
    }
}
