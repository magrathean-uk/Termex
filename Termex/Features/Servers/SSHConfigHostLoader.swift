import ConfigKit
import Foundation
import Observation
import SwiftData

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

    func presentCommitted(_ overview: SSHConfigOverview) {
        newestRead?.cancel()
        newestRead = nil
        hosts = overview.hosts
        errorMessage = nil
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

/// Prepares a selected config away from the form. Only its newest selection can commit file or model changes.
@MainActor
final class SSHConfigImportJob {
    private let prepare: @Sendable (URL) throws -> ConfigStore.PreparedImport
    private var pendingRead: Task<ConfigStore.PreparedImport, any Error>?

    init(prepare: @escaping @Sendable (URL) throws -> ConfigStore.PreparedImport = ConfigStore.prepareImport) {
        self.prepare = prepare
    }

    @discardableResult
    func start(
        from url: URL,
        in context: ModelContext,
        storage: ConfigStorage = .standard,
        completion: @escaping @MainActor (Result<ConfigStore.CommittedImport, any Error>) -> Void
    ) -> Task<Void, Never> {
        cancel()
        let earlierDate = ConfigStore.lastImportDate(storage: storage)
        let read = Task<ConfigStore.PreparedImport, any Error> { [prepare] in
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try prepare(url) })
                }
            }
        }
        pendingRead = read
        return Task { [weak self] in
            let result = await read.result
            guard let self, pendingRead == read else { return }
            pendingRead = nil
            do {
                let prepared = try result.get()
                guard ConfigStore.lastImportDate(storage: storage) == earlierDate else {
                    throw ConfigStoreError.changedDuringImport
                }
                completion(.success(try ConfigStore.commitImport(prepared, in: context, storage: storage)))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func cancel() {
        pendingRead?.cancel()
        pendingRead = nil
    }
}
