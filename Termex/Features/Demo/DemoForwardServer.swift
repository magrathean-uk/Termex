import Foundation
import Network

/// Serves the demo web page on a loopback port so a simulated local forward
/// can be opened in the web preview. It never listens beyond 127.0.0.1.
final class DemoForwardServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.magrathean.TermexApp.demoForward")

    init?(port: Int) {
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
        listener.newConnectionHandler = { [queue] connection in
            Self.serve(connection, on: queue)
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener.cancel()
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
