import Foundation
import Observation

/// The devices and the selection of the Tailnet import form. They belong to the request that fetched
/// them: once the form names another tailnet or token they are dropped, and a fetch that ends after a
/// newer one, an edit or the end of the form changes nothing. Otherwise the user could import the
/// devices of a tailnet that the form no longer shows.
@MainActor @Observable
final class TailnetDeviceList {
    private(set) var devices: [TailnetDevice] = []
    var selectedIDs: Set<String> = []
    private(set) var summaryMessage: String?
    private(set) var loadError: String?
    private(set) var outcome: ImportOutcome?
    private(set) var hasFetched = false
    private(set) var isLoading = false

    /// What the running fetch or the present list was asked for, or nil when there is neither.
    @ObservationIgnored private var source: TailnetImportRequest?
    /// Raised by every fetch and reset; a completion of an older one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Replaces the list. `preselecting` is asked when the devices arrive, because the SSH user and the
    /// saved servers may change while the fetch runs.
    @discardableResult
    func fetch(
        _ request: TailnetImportRequest,
        load: @escaping @MainActor () async throws -> [TailnetDevice],
        preselecting: @escaping @MainActor ([TailnetDevice]) -> Set<String>
    ) -> Task<Void, Never> {
        reset()
        source = request.normalized
        isLoading = true
        let current = generation
        let task = Task { [weak self] in
            let result: Result<[TailnetDevice], any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await load())
            } catch {
                result = .failure(error)
            }
            guard let self, current == self.generation else { return }
            self.isLoading = false
            switch result {
            case let .success(fetched):
                self.show(fetched, preselecting: preselecting)
            case let .failure(error):
                self.loadError = error.localizedDescription
            }
        }
        self.task = task
        return task
    }

    /// Call when the form changes. Spaces around a value do not count: they are not sent.
    func sourceChanged(to request: TailnetImportRequest) {
        guard let source, source != request.normalized else { return }
        reset()
    }

    /// Ends a running fetch and empties the list. Call it when the form closes.
    func reset() {
        task?.cancel()
        task = nil
        generation += 1
        source = nil
        devices = []
        selectedIDs = []
        summaryMessage = nil
        loadError = nil
        outcome = nil
        hasFetched = false
        isLoading = false
    }

    /// Saves the selected devices that are not in `savedServers`, which the caller reads just before.
    /// Skipped and failed ones stay selected.
    func importSelected(
        username: String,
        savedServers: [ServerProfile],
        insert: ([TailnetServerImportCandidate]) throws -> Int
    ) {
        let plan = TailnetImportPlan.plan(
            selectedIDs: selectedIDs,
            devices: devices,
            username: username,
            existingServers: savedServers
        )
        var result = ImportOutcome(skipped: plan.skipped)
        do {
            // One batch: it commits whole or not at all, so a failure is reported for every entry.
            result.imported = try insert(plan.toImport)
        } catch {
            result.failed = plan.toImport.map {
                ImportOutcome.Entry(id: $0.id, label: $0.name, reason: error.localizedDescription)
            }
        }
        outcome = result
        summaryMessage = nil
        selectedIDs = result.retainedSelectionIDs
    }

    private func show(_ fetched: [TailnetDevice], preselecting: ([TailnetDevice]) -> Set<String>) {
        // Keep the first of any repeated device id; duplicates would collide in the list.
        var seenIDs = Set<String>()
        devices = fetched.filter { seenIDs.insert($0.stableID).inserted }
        hasFetched = true
        selectedIDs = preselecting(devices)
        var message = "\(devices.count) devices fetched, \(selectedIDs.count) ready."
        if devices.count < fetched.count {
            message += " \(fetched.count - devices.count) repeated entries ignored."
        }
        summaryMessage = message
    }
}
