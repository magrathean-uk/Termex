import Foundation
import SSHCore
@testable import Termex
import XCTest

/// Locks in `SFTPSessionGate`'s contract: under N concurrent `open(using:)`
/// callers, the underlying `opener` closure is invoked exactly once and every
/// caller receives the same session.
///
/// The race the gate prevents: in `LiveTransferBackend.sftpSession()` (and
/// `LiveRemoteFileBrowserBackend`), the bare lazy-init pattern
///
///     if let session { return session }
///     let opened = try await client.openSFTP(...)   // suspends; reentrant
///     session = opened
///     return opened
///
/// allows two concurrent callers to both observe `session == nil`, both kick
/// off `client.openSFTP`, both write to `session` — leaking one of the two
/// sessions and racing on which value is observed by a third caller.
final class SFTPSessionGateTests: XCTestCase {
    func testGateInvokesOpenerExactlyOnceUnderConcurrentCallers() async throws {
        let counter = OpenerInvocationCounter()
        let gate = SFTPSessionGate()
        let mockSession = SFTPSession(writer: NoopSFTPWriter())

        let opens = await withTaskGroup(of: Bool.self) { group -> [Bool] in
            for _ in 0..<8 {
                group.addTask {
                    do {
                        let session = try await gate.open(using: {
                            await counter.increment()
                            // Sleep briefly so concurrent callers actually
                            // race on the in-flight open instead of seeing it
                            // resolved before they enter.
                            try? await Task.sleep(nanoseconds: 50_000_000)
                            return mockSession
                        })
                        return session === mockSession
                    } catch {
                        return false
                    }
                }
            }
            var results: [Bool] = []
            for await ok in group { results.append(ok) }
            return results
        }

        let invocationCount = await counter.count
        XCTAssertEqual(
            invocationCount,
            1,
            "Gate must serialize concurrent opens to exactly one underlying `opener` call; observed \(invocationCount)."
        )
        XCTAssertEqual(opens.filter { $0 }.count, 8, "All 8 callers must receive the cached session.")
    }

    func testGateReusesCachedSessionAfterFirstOpen() async throws {
        let counter = OpenerInvocationCounter()
        let gate = SFTPSessionGate()
        let mockSession = SFTPSession(writer: NoopSFTPWriter())

        for _ in 0..<5 {
            let session = try await gate.open(using: {
                await counter.increment()
                return mockSession
            })
            XCTAssertTrue(session === mockSession)
        }

        let invocationCount = await counter.count
        XCTAssertEqual(invocationCount, 1, "After the first successful open, subsequent calls must reuse the cached session.")
    }

    func testGateRetriesOpenAfterFailure() async throws {
        let counter = OpenerInvocationCounter()
        let gate = SFTPSessionGate()
        let mockSession = SFTPSession(writer: NoopSFTPWriter())
        struct OpenerFailure: Error {}

        // First open fails — gate must not cache the failure.
        do {
            _ = try await gate.open(using: {
                await counter.increment()
                throw OpenerFailure()
            })
            XCTFail("Expected OpenerFailure")
        } catch is OpenerFailure {
            // expected
        }

        // Second open succeeds — gate retries, opener runs again.
        let session = try await gate.open(using: {
            await counter.increment()
            return mockSession
        })
        XCTAssertTrue(session === mockSession)

        let invocationCount = await counter.count
        XCTAssertEqual(invocationCount, 2, "Gate must NOT cache a failed open; the second call must invoke `opener` again.")
    }
}

private actor OpenerInvocationCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private struct NoopSFTPWriter: SFTPWriter {
    func write(_ packet: SFTPPacket) async throws { }
}
