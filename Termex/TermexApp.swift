import SwiftUI
import SwiftData
import SSHCore

@main
struct TermexApp: App {
    private let container: ModelContainer

    init() {
        let schema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self
        ])
        let modelContainer = try! ModelContainer(for: schema)
        container = modelContainer
        RSAKeySupport.registerAlgorithms()
        Task { [modelContainer] in
            await KnownHostsStore.shared.configure(container: modelContainer)
            await SSHClient.shared.setHostKeyValidator(KnownHostsValidator())
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(container)
    }
}
