import Crypto
import Foundation
@preconcurrency import NIOSSH
import SSHCore
import XCTest

final class LiveSFTPIntegrationTests: XCTestCase {
    func testUploadDownloadAgainstConfiguredLiveHost() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["TERMEX_UI_TEST_LIVE_HOST"],
              let username = env["TERMEX_UI_TEST_LIVE_USERNAME"],
              let keyText = env["TERMEX_UI_TEST_KEY_TEXT"]
        else {
            throw XCTSkip("Set TERMEX_UI_TEST_LIVE_HOST, TERMEX_UI_TEST_LIVE_USERNAME, and TERMEX_UI_TEST_KEY_TEXT.")
        }

        let port = Int(env["TERMEX_UI_TEST_LIVE_PORT"] ?? "22") ?? 22
        let client = SSHClient()
        await client.setHostKeyValidator(LiveSFTPAcceptAllHostKeyValidator())
        addTeardownBlock {
            try? await client.shutdown()
        }

        let session = try await client.openSFTP(
            on: SSHHost(hostname: host, port: port, username: username),
            auth: .keys([SSHKeyMaterial(keyData: Data(keyText.utf8))]),
            timeouts: SSHConnectionTimeouts(
                transportConnect: 15,
                interactiveHandshake: 30,
                shellChannelOpen: 15
            )
        )
        addTeardownBlock {
            await session.close()
        }

        let sftp = SFTPClient(session: session)
        let remoteBase = "/tmp/termex-sftp-\(UUID().uuidString)"
        let remoteUpload = "\(remoteBase).txt"
        let downloadURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-sftp-\(UUID().uuidString).txt")
        let uploadURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-sftp-source-\(UUID().uuidString).txt")
        let payload = Data("termex-sftp-live-\(UUID().uuidString)\n".utf8)
        try payload.write(to: uploadURL)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: uploadURL)
            try? FileManager.default.removeItem(at: downloadURL)
            try? await session.remove(path: remoteUpload)
        }

        let uploadHash = try await sftp.upload(localURL: uploadURL, remotePath: remoteUpload)
        let downloadHash = try await sftp.download(remotePath: remoteUpload, localURL: downloadURL)

        XCTAssertEqual(try Data(contentsOf: downloadURL), payload)
        XCTAssertEqual(uploadHash, SHA256Digest(data: payload).hexString)
        XCTAssertEqual(downloadHash, SHA256Digest(data: payload).hexString)
    }
}

private struct LiveSFTPAcceptAllHostKeyValidator: SSHHostKeyValidating {
    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        _ = host
        _ = key
    }
}

private struct SHA256Digest {
    let data: Data

    var hexString: String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
