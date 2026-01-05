import Foundation
import SwiftUI
import SwiftData
import Combine
import os

@MainActor
final class ModelContainerProvider: ObservableObject {
    @Published private(set) var container: ModelContainer?
    @Published private(set) var errorMessage: String = ""

    private let schema = Schema([ServerRecord.self, ClipRecord.self, ThemeRecord.self, KnownHostRecord.self])
    private let storeURL: URL?
    private let logger = Logger(subsystem: "com.magrathean.Termex", category: "ModelContainer")

    init() {
        storeURL = Self.resolveStoreURL()
        load()
    }

    func retry() {
        load()
    }

    func resetAndRetry() {
        removeStoreFiles()
        load()
    }

    // MARK: - Private Helpers

    private func load() {
        errorMessage = ""

        let configuration: ModelConfiguration
        if let storeURL {
            configuration = ModelConfiguration(schema: schema, url: storeURL)
        } else {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        }

        do {
            let container = try ModelContainer(for: schema, configurations: [configuration])
            self.container = container
            ThemeCatalog.seedIfNeeded(modelContext: container.mainContext)
            Task { await KnownHostsStore.shared.configure(container: container) }
            return
        } catch {
            logger.error("Failed to load model container: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }

        if storeURL != nil {
            removeStoreFiles()

            do {
                let container = try ModelContainer(for: schema, configurations: [configuration])
                self.container = container
                ThemeCatalog.seedIfNeeded(modelContext: container.mainContext)
                Task { await KnownHostsStore.shared.configure(container: container) }
                errorMessage = ""
                return
            } catch {
                logger.error("Recovery attempt failed: \(error.localizedDescription, privacy: .public)")
                errorMessage = error.localizedDescription
            }
        }

        container = nil
        if errorMessage.isEmpty {
            errorMessage = "Unable to load the app database."
        }
    }

    private static func resolveStoreURL() -> URL? {
        do {
            let appSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            return appSupport.appendingPathComponent("default.store")
        } catch {
            return nil
        }
    }

    private func removeStoreFiles() {
        guard let storeURL else { return }
        let fileManager = FileManager.default
        let sidecars = [
            storeURL,
            URL(fileURLWithPath: storeURL.path + "-shm"),
            URL(fileURLWithPath: storeURL.path + "-wal")
        ]

        for url in sidecars where fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: url)
        }
    }
}
