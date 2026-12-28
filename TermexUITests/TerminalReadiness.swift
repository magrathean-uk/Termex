import Foundation

/// What a UI test sees while it waits for the terminal of one server.
struct TerminalReadiness: Equatable {
    enum State: Equatable {
        case waiting
        case ready
        case failed
    }

    /// The recovery button below a stopped terminal has a longer spoken label than its title.
    static let reconnectLabels = ["Reconnect", "Reconnect to server"]
    /// The close button has this label only while the session is connected.
    static let connectedCloseLabel = "Disconnect"

    var showsConnectionError = false
    var offersReconnect = false
    /// The label of the close button in the navigation bar titled with the expected server name. Nil when no
    /// such bar is on screen, for example because the terminal of another server is.
    var closeLabel: String?

    /// A visible failure counts first: it can lie over a terminal that still looks connected.
    var state: State {
        if showsConnectionError || offersReconnect { return .failed }
        return closeLabel == Self.connectedCloseLabel ? .ready : .waiting
    }
}
