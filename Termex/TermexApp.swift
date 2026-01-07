import SSHCore
import SwiftData
import SwiftUI

@main
struct TermexApp: App {
    private let container: ModelContainer

    init() {
        let schema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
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
            ContentGate()
                .environment(SubscriptionManager.shared)
        }
        .modelContainer(container)
    }
}
