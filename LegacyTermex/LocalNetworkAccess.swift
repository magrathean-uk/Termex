import Foundation
import Network
import Combine

@MainActor
final class LocalNetworkAccessManager: ObservableObject {
    enum AccessState: Equatable {
        case idle
        case requesting
        case requested
        case failed(message: String)
    }

    @Published private(set) var state: AccessState = .idle

    private var browser: NWBrowser?
    private var hasRequested = false

    func requestLocalNetworkPromptIfNeeded() {
        guard !hasRequested else { return }
        hasRequested = true
        state = .requesting

        let parameters = NWParameters.tcp
        let browser = NWBrowser(for: .bonjour(type: "_ssh._tcp", domain: nil), using: parameters)

        self.browser = browser

        browser.stateUpdateHandler = { newState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch newState {
                case .ready:
                    self.state = .requested
                    self.stop()
                case .failed(let error):
                    self.state = .failed(message: error.localizedDescription)
                    self.stop()
                case .cancelled:
                    self.stop()
                default:
                    break
                }
            }
        }

        browser.start(queue: .main)

        // If browser doesn't transition quickly, consider that the request was sent.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if case .requesting = state {
                state = .requested
            }
        }
    }

    private func stop() {
        browser?.cancel()
        browser = nil
    }
}
