import Foundation

enum TransferUITestFixtures {
    private static let argument = "-TERMEX_UI_TEST_SEED_TRANSFERS"
    private static let environmentKey = "TERMEX_UI_TEST_SEED_TRANSFERS"
    private static let demoServerID = "ui-test-demo"

    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains(argument)
            || ProcessInfo.processInfo.environment[environmentKey] == "1"
    }

    @MainActor
    static func includes(_ record: TransferRecord, serverFilter: String?) -> Bool {
        guard let serverFilter else { return true }
        return record.serverID == serverFilter || (isEnabled && record.serverID == demoServerID)
    }

    @MainActor
    static var active: [TransferRecord] {
        guard isEnabled else { return [] }
        let record = TransferRecord(
            serverID: demoServerID,
            kind: .upload,
            localPath: "/tmp/upload-demo.bin",
            remotePath: "~/upload-demo.bin",
            bytesTotal: 100,
            createdAt: Date()
        )
        record.state = .running
        record.bytesTransferred = 37
        return [record]
    }

    /// A real file, so that the row of the finished download offers what a real one does.
    private static let finishedDownload: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("verified.log")
        try? Data(repeating: UInt8(ascii: "."), count: 4096).write(to: url)
        return url
    }()

    @MainActor
    static var recent: [TransferRecord] {
        guard isEnabled else { return [] }
        let verified = TransferRecord(
            serverID: demoServerID,
            kind: .download,
            localPath: finishedDownload.path,
            remotePath: "~/verified.log",
            bytesTotal: 4096,
            createdAt: Date().addingTimeInterval(-60)
        )
        verified.state = .completedVerified
        verified.bytesTransferred = 4096
        verified.finishedAt = Date().addingTimeInterval(-50)

        let failed = TransferRecord(
            serverID: demoServerID,
            kind: .upload,
            localPath: "/tmp/failed.tar",
            remotePath: "~/failed.tar",
            bytesTotal: 2048,
            createdAt: Date().addingTimeInterval(-120)
        )
        failed.state = .failed
        failed.bytesTransferred = 1024
        failed.failureReason = "network lost"
        failed.finishedAt = Date().addingTimeInterval(-110)
        return [verified, failed]
    }
}
