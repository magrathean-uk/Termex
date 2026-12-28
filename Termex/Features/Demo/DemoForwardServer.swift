import Foundation
import Network

enum DemoForwardListenerEvent: Sendable {
    /// The port is open and the page can be loaded.
    case ready
    /// The listener could not start, or it ended later without being stopped.
    case failed
}

/// The listener behind the web preview of a simulated local forward.
protocol DemoForwardListener: Sendable {
    func stop()
    /// Returns when the listener has let go of its port. Call it after `stop()`.
    func waitUntilClosed() async
}

/// Opens a listener on a port, or returns nil when that is not possible. Events arrive on the main actor,
/// and never before the factory has returned.
typealias DemoForwardListenerFactory = @MainActor (
    _ port: Int,
    _ onEvent: @escaping @MainActor @Sendable (DemoForwardListenerEvent) -> Void
) -> (any DemoForwardListener)?

/// Serves the demo web page on a loopback port so a simulated local forward
/// can be opened in the web preview. It never listens beyond 127.0.0.1.
final class DemoForwardServer: DemoForwardListener, @unchecked Sendable {
    private let listener: NWListener
    /// Ends when the listener has failed or its cancellation is complete.
    private let closed: AsyncStream<Void>
    private let queue = DispatchQueue(label: "com.magrathean.TermexApp.demoForward")

    init?(port: Int, onEvent: @escaping @MainActor @Sendable (DemoForwardListenerEvent) -> Void = { _ in }) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else {
            return nil
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else {
            return nil
        }
        self.listener = listener
        let (closed, closing) = AsyncStream.makeStream(of: Void.self)
        self.closed = closed
        listener.newConnectionHandler = { [queue] connection in
            Self.serve(connection, on: queue)
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: closing.finish()
            default: break
            }
            let event: DemoForwardListenerEvent
            switch state {
            case .ready:
                event = .ready
            // A listener on this device's own address has no network to wait for, so waiting is a failure too.
            case .waiting, .failed:
                event = .failed
            default:
                return
            }
            Task { @MainActor in onEvent(event) }
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener.cancel()
    }

    func waitUntilClosed() async {
        for await _ in closed {}
    }

    private static func serve(_ connection: NWConnection, on queue: DispatchQueue) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { _, _, _, _ in
            let body = DemoServerContent.webPage
            var response = Data("""
            HTTP/1.1 200 OK\r
            Content-Type: text/html; charset=utf-8\r
            Content-Length: \(body.count)\r
            Connection: close\r
            \r

            """.utf8)
            response.append(body)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}
