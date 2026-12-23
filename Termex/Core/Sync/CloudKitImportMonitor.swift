import CoreData
import Foundation

/// What this process has seen of CloudKit imports into the synced store (#40).
struct CloudKitImportState: Equatable, Sendable {
    /// An import has started and not yet ended.
    var importInProgress = false
    /// At least one import has ended successfully since launch.
    var importSucceededThisLaunch = false

    /// Nothing seen yet: the safe default, under which no reference is removed.
    static let unknown = CloudKitImportState()
    /// An import finished successfully and none is running.
    static let settled = CloudKitImportState(importInProgress: false, importSucceededThisLaunch: true)

    /// The store is only trusted to be complete when an import has succeeded in this
    /// launch and no other import is running.
    var isSettled: Bool { importSucceededThisLaunch && !importInProgress }
}

/// Observes `NSPersistentCloudKitContainer.eventChangedNotification`, which the
/// SwiftData CloudKit store posts for setup, import and export events, and keeps the
/// import state for the startup repair. Process-wide; started before the shared
/// container is built.
@MainActor
final class CloudKitImportMonitor {
    struct ImportEvent: Equatable, Sendable {
        var id: UUID
        var ended: Bool
        var succeeded: Bool
    }

    static let shared = CloudKitImportMonitor()

    private(set) var state = CloudKitImportState.unknown
    private var running: Set<UUID> = []
    private var ended: Set<UUID> = []

    init() {}

    /// Registers the observer once per process; callable from any thread. The
    /// observer runs on the main queue, so events reach `record` in posting order.
    nonisolated static func start() {
        _ = registration
    }

    nonisolated private static let registration: Void = {
        // The token is deliberately discarded: the observer lives for the process.
        _ = NotificationCenter.default.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                as? NSPersistentCloudKitContainer.Event
            else { return }
            // Copy the Sendable fields here; the event object stays on this side.
            // Only imports count for the repair. The status in Settings takes every kind.
            let update = event.type == .import
                ? ImportEvent(id: event.identifier, ended: event.endDate != nil, succeeded: event.succeeded)
                : nil
            let ended = CloudKitSyncStatus.EndedEvent(event)
            MainActor.assumeIsolated {
                if let update {
                    CloudKitImportMonitor.shared.record(update)
                    // Also when no repair runs again before sync is switched off.
                    DanglingReferenceLedger.standard.hasUnfinishedImport = !CloudKitImportMonitor.shared.state.isSettled
                }
                if let ended { CloudKitSyncStatus.shared.record(ended) }
            }
        }
    }()

    func record(_ event: ImportEvent) {
        if event.ended {
            running.remove(event.id)
            ended.insert(event.id)
            if event.succeeded {
                state.importSucceededThisLaunch = true
            }
        } else if !ended.contains(event.id) {
            // A start that arrives after its own end is stale and ignored.
            running.insert(event.id)
        }
        state.importInProgress = !running.isEmpty
    }
}
