import Foundation
import NIOCore
import NIOPosix
import SSHCore
import XCTest

final class SSHClientConnectionFailureTests: XCTestCase {
    func testRefusedLocalhostConnectionThrowsWithoutCrashingDebugFutureChecks() async throws {
        let listener = try TCPPortReservation()
        let port = listener.port
        try listener.close()

        let client = SSHClient()
        addTeardownBlock {
            try? await client.shutdown()
        }

        do {
            _ = try await client.openShell(
                on: SSHHost(hostname: "127.0.0.1", port: port, username: "nobody"),
                auth: .none,
                timeouts: SSHConnectionTimeouts(
                    transportConnect: 1,
                    interactiveHandshake: 1,
                    shellChannelOpen: 1
                )
            )
            XCTFail("Connection should fail when no server is listening.")
        } catch {
            assertRefused(error, port: port)
        }
    }

    func testRefusedLocalhostNameConnectionThrowsWithoutCrashingDebugFutureChecks() async throws {
        let listener = try TCPPortReservation()
        let port = listener.port
        try listener.close()

        let client = SSHClient()
        addTeardownBlock {
            try? await client.shutdown()
        }

        do {
            _ = try await client.openShell(
                on: SSHHost(hostname: "localhost", port: port, username: "nobody"),
                auth: .none,
                timeouts: SSHConnectionTimeouts(
                    transportConnect: 1,
                    interactiveHandshake: 1,
                    shellChannelOpen: 1
                )
            )
            XCTFail("Connection should fail when no server is listening.")
        } catch {
            assertRefused(error, port: port)
        }
    }

    private func assertRefused(_ error: Error, port: Int, line: UInt = #line) {
        guard let failure = error as? NIOConnectionError else {
            return XCTFail("Unexpected error: \(error)", line: line)
        }
        XCTAssertEqual(failure.port, port, line: line)
        // A name can stand for an IPv6 address too, which fails in its own way where there is no IPv6.
        let isRefused = failure.connectionErrors.contains { ($0.error as? IOError)?.errnoCode == ECONNREFUSED }
        XCTAssertTrue(isRefused, "\(failure)", line: line)
    }
}

private final class TCPPortReservation {
    private var socketFD: Int32
    private(set) var port: Int = 0

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        socketFD = fd
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EINVAL) }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(0).bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let error = POSIXError(.init(rawValue: errno) ?? .EINVAL)
            Darwin.close(fd)
            throw error
        }

        var boundAddress = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(fd, sockaddrPointer, &length)
            }
        }
        guard nameResult == 0 else {
            let error = POSIXError(.init(rawValue: errno) ?? .EINVAL)
            Darwin.close(fd)
            throw error
        }
        port = Int(in_port_t(bigEndian: boundAddress.sin_port))
    }

    func close() throws {
        guard socketFD >= 0 else { return }
        let fd = socketFD
        socketFD = -1
        guard Darwin.close(fd) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EINVAL)
        }
    }

    deinit {
        if socketFD >= 0 {
            Darwin.close(socketFD)
        }
    }
}
