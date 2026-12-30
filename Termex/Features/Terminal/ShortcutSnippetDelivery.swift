import Foundation
import SwiftData

/// Hands the snippet of a Shortcuts or Siri request to the terminal of its server, full screen or in a pane.
@MainActor
struct ShortcutSnippetDelivery {
    let viewModel: TerminalSessionViewModel
    let modelContext: ModelContext
    /// Where the request is read and claimed. A test passes its own.
    var store = TermexShortcutRequestStore()
    /// Sends the snippet, or asks for its values first.
    let run: (Snippet) -> Void
    /// Reads the snippet from the store. A test replaces it to make the read fail.
    var fetchSnippets: (ModelContext, FetchDescriptor<Snippet>) throws -> [Snippet] = { try $0.fetch($1) }

    /// The shortcut request handed over to a terminal. It is stored in user defaults, which a view does not
    /// observe; its feedback changes right after the hand-over, so reading that first makes a terminal
    /// already on screen notice the request.
    static var activeRequestID: UUID? {
        guard ShortcutFeedbackCenter.shared.current != nil else { return nil }
        return TermexShortcutRequestStore().activeEnvelope()?.id
    }

    /// Delivers the active shortcut snippet request, if it targets this
    /// terminal's server. Waits for the connection, claims the request id once
    /// and never reports remote success: only that the text was sent.
    func deliver() async {
        let serverID = viewModel.server.id
        guard case .pending(let envelope) = store.activeStatus(for: serverID),
              let snippetID = envelope.request.snippetID
        else { return }
        let feedback = ShortcutFeedbackCenter.shared
        let serverName = viewModel.server.displayName

        // A terminal that is on screen already gets no onAppear, which would connect it. This does
        // nothing while the session is connected or an attempt is under way.
        viewModel.connect(using: modelContext)
        while !viewModel.isConnected {
            if Task.isCancelled { return }
            // Superseded, expired or abandoned: whoever dropped it reports.
            guard case .pending = store.activeStatus(for: serverID, requestID: envelope.id) else { return }
            feedback.show(.progress, "Waiting for \(serverName) to connect…", requestID: envelope.id)
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        if Task.isCancelled { return }

        // The one-time claim: fails if superseded, expired or already taken.
        guard store.claim(requestID: envelope.id, serverID: serverID) != nil else { return }

        let descriptor = FetchDescriptor<Snippet>(
            predicate: #Predicate { $0.id == snippetID },
            sortBy: ShortcutRecords.snippetOrder
        )
        let found: Snippet?
        do {
            found = try fetchSnippets(modelContext, descriptor).first
        } catch {
            // The snippet may still exist. The claim stays used, so only a new request can send it.
            feedback.show(.failure, "The snippet for this shortcut could not be loaded. Nothing was sent to \(serverName). Run the shortcut again to retry.", requestID: envelope.id)
            return
        }
        guard let snippet = found else {
            feedback.show(.failure, "The snippet for this shortcut no longer exists. Nothing was sent to \(serverName).", requestID: envelope.id)
            return
        }
        let snippetName = snippet.displayName
        feedback.show(.progress, "Sending \(snippetName) to \(serverName)…", requestID: envelope.id)
        // Asked before the snippet runs, because sending can change the modes of the terminal.
        let asksFirst = snippetAsksFirst(snippet, in: viewModel)
        run(snippet)
        if asksFirst {
            feedback.show(.success, "Check \(snippetName) in the terminal before it is sent to \(serverName).", requestID: envelope.id)
        } else {
            feedback.show(
                .success,
                viewModel.input.state.isHoldingLine
                    ? "\(snippetName) is waiting on the line for \(serverName). Press Return in the terminal to send it."
                    : "Sent \(snippetName) to \(serverName). Check the terminal for the result.",
                requestID: envelope.id
            )
        }
    }

    /// Closing the terminal abandons a shortcut request still waiting for it.
    static func abandon(for server: ServerProfile) {
        let store = TermexShortcutRequestStore()
        if case .pending(let envelope) = store.activeStatus(for: server.id),
           store.discardActive(requestID: envelope.id) {
            ShortcutFeedbackCenter.shared.show(.failure, "The shortcut was cancelled before it was sent to \(server.displayName).", requestID: envelope.id)
        }
    }
}
