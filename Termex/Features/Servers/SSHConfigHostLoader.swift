import ConfigKit
import Foundation
import Observation

/// The hosts of the imported SSH config for a server form. Only the read that was started last is shown: an
/// older one can end later, and its rows or its error would replace those of a newer import. A read never
/// keeps the form alive, so one that ends after the form has gone changes nothing.
@MainActor @Observable
final class SSHConfigHostLoader {
    private(set) var hosts: [ResolvedHostConfig] = []
    /// Set when a config is there but cannot be read.
    private(set) var errorMessage: String?

    @ObservationIgnored private let load: @Sendable () async throws -> [ResolvedHostConfig]
    @ObservationIgnored private var newestRead: Task<[ResolvedHostConfig], any Error>?

    init(load: @escaping @Sendable () async throws -> [ResolvedHostConfig] = { try ConfigStore.resolveHosts() }) {
        self.load = load
    }

    /// The present rows stay until the new ones are there.
    func refresh() {
        newestRead?.cancel()
        // Reads files, so not on the main actor.
        let read = Task.detached(priority: .userInitiated) { [load] in
            try Task.checkCancellation()
            return try await load()
        }
        newestRead = read
        Task { [weak self] in
            let result = await read.result
            guard let self, self.newestRead == read else { return }
            switch result {
            case let .success(hosts):
                self.hosts = hosts
                self.errorMessage = nil
            case .failure(ConfigStoreError.missingBookmark):
                // Nothing is imported yet, which needs no attention.
                self.hosts = []
                self.errorMessage = nil
            case let .failure(error):
                self.hosts = []
                self.errorMessage = UserFacingMessage.config(error)
            }
        }
    }
}
