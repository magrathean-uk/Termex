import Combine
import Foundation

@MainActor
final class UploadPickerCoordinator: ObservableObject {
    struct WarningPrompt: Identifiable {
        let id = UUID()
        let fileName: String
        let bytesTotal: Int64
        let serverID: String
        let urls: [URL]
    }

    private enum Defaults {
        static let hideLargeTransferWarning = "TermexHideLargeTransferWarning"
        static let largeTransferThreshold: Int64 = 50 * 1024 * 1024
    }

    let engine: TransferEngine
    let resolveCWD: () -> String
    @Published var warningPrompt: WarningPrompt?

    init(engine: TransferEngine, resolveCWD: @escaping () -> String) {
        self.engine = engine
        self.resolveCWD = resolveCWD
    }

    func enqueue(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let warning = warning(for: urls),
           !UserDefaults.standard.bool(forKey: Defaults.hideLargeTransferWarning)
        {
            warningPrompt = warning
            return
        }
        engine.enqueueUpload(localFiles: urls, to: resolveCWD())
    }

    func proceedAfterWarning(dontShowAgain: Bool) {
        guard let prompt = warningPrompt else { return }
        if dontShowAgain {
            UserDefaults.standard.set(true, forKey: Defaults.hideLargeTransferWarning)
        }
        warningPrompt = nil
        engine.enqueueUpload(localFiles: prompt.urls, to: resolveCWD())
    }

    func cancelWarning() {
        warningPrompt = nil
    }

    private func warning(for urls: [URL]) -> WarningPrompt? {
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
            let size = Int64(values?.fileSize ?? values?.totalFileAllocatedSize ?? 0)
            guard size >= Defaults.largeTransferThreshold else { continue }
            return WarningPrompt(
                fileName: url.lastPathComponent,
                bytesTotal: size,
                serverID: engine.serverID,
                urls: urls
            )
        }
        return nil
    }
}
