import SwiftUI

struct RootView: View {
    @StateObject private var knownHostsPrompt = KnownHostsPromptCoordinator.shared

    var body: some View {
        ContentView()
            .overlay(KnownHostsPromptPresenter(coordinator: knownHostsPrompt))
    }
}
