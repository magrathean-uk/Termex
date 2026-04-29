import Foundation

@MainActor
final class DownloadCoordinator {
    let engine: TransferEngine
    let resolveCWD: () -> String

    init(engine: TransferEngine, resolveCWD: @escaping () -> String) {
        self.engine = engine
        self.resolveCWD = resolveCWD
    }

    func start(remotePath input: String, defaultLocalDir: URL) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let remotePath = trimmed.hasPrefix("/") ? trimmed : join(resolveCWD(), trimmed)
        let local = defaultLocalDir.appendingPathComponent((remotePath as NSString).lastPathComponent)
        engine.enqueueDownload(remotePath: remotePath, to: local)
        return true
    }

    private func join(_ directory: String, _ path: String) -> String {
        let base = directory.isEmpty ? "~" : directory
        return base.hasSuffix("/") ? base + path : base + "/" + path
    }
}
