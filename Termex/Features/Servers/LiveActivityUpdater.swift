import SwiftUI

/// Keeps the Live Activity current. It is a view of its own because it follows the bytes of every
/// running transfer: read by the server list, each step would sort and draw the whole list again.
struct LiveActivityUpdater: View {
    /// Connected sessions only; connecting ones are not yet live for the Live Activity.
    let activeSessions: Int

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onAppear {
                Task {
                    await TermexLiveActivityController.shared.adoptOrEndOrphans()
                }
                scheduleUpdate()
            }
            .onChange(of: snapshot.updateKey) { _, _ in
                scheduleUpdate()
            }
            // Started again for a new number, because the loop keeps the one it began with.
            .task(id: activeSessions) {
                // Re-assert fresh evidence well inside the 120 s stale window
                // while the app is alive; if the app is suspended this stops and
                // the activity goes stale instead of claiming live state.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    if Task.isCancelled { break }
                    scheduleUpdate()
                }
            }
    }

    private var snapshot: TermexActivitySnapshot {
        let records = TransferEngineRegistry.shared.activeAcrossAllServers + TransferUITestFixtures.active
        let transfers: [TermexActivityTransfer] = records.compactMap { record in
            let phase: TermexActivityTransfer.Phase
            switch record.state {
            case .running: phase = .running
            case .retrying: phase = .retrying
            default: return nil
            }
            return TermexActivityTransfer(
                id: record.id.uuidString,
                phase: phase,
                isUpload: record.kind == .upload,
                bytesTransferred: record.bytesTransferred,
                bytesTotal: record.bytesTotal
            )
        }
        return TermexActivitySnapshot(activeSessions: activeSessions, transfers: transfers)
    }

    private func scheduleUpdate() {
        let current = snapshot
        Task {
            await TermexLiveActivityController.shared.update(snapshot: current)
        }
    }
}
