import Foundation
import XCTest
@testable import Termex

final class SSHFPResolverTests: XCTestCase {
    override func tearDown() {
        StubDNSProtocol.reset()
        super.tearDown()
    }

    func testADFalseWithAnswerThrowsDNSSECError() async throws {
        StubDNSProtocol.requestHandler = { _ in
            let response = HTTPURLResponse(url: URL(string: "https://resolver.test")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"Status":0,"AD":false,"Answer":[{"type":44,"data":"4 2 aabb"}]}
            """
            return (response, Data(body.utf8))
        }

        let resolver = makeResolver()
        do {
            _ = try await resolver.records(hostname: "example.com")
            XCTFail("Expected dnssecNotAuthenticated")
        } catch let error as SSHFPResolverError {
            XCTAssertEqual(error, .dnssecNotAuthenticated(hostname: "example.com"))
        }
    }

    func testADFalseWithNoAnswersReturnsEmpty() async throws {
        StubDNSProtocol.requestHandler = { _ in
            let response = HTTPURLResponse(url: URL(string: "https://resolver.test")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"Status":0,"AD":false,"Answer":[]}
            """
            return (response, Data(body.utf8))
        }

        let resolver = makeResolver()
        let records = try await resolver.records(hostname: "example.com")
        XCTAssertTrue(records.isEmpty)
    }

    /// The answer for an alias lists the CNAME even when the target has no SSHFP record.
    func testUnsignedAliasWithoutSSHFPRecordReturnsEmpty() async throws {
        stubResponse(#"{"Status":0,"AD":false,"Answer":[{"type":5,"data":"host.example.net."}]}"#)

        let records = try await makeResolver().records(hostname: "example.com")
        XCTAssertTrue(records.isEmpty)
    }

    func testUnsignedSSHFPRecordBehindAnAliasIsNotUsed() async throws {
        stubResponse(#"{"Status":0,"AD":false,"Answer":[{"type":5,"data":"host.example.net."},{"type":44,"data":"4 2 aabb"}]}"#)

        do {
            _ = try await makeResolver().records(hostname: "example.com")
            XCTFail("Expected dnssecNotAuthenticated")
        } catch let error as SSHFPResolverError {
            XCTAssertEqual(error, .dnssecNotAuthenticated(hostname: "example.com"))
        }
    }

    func testEveryECDSACurveHasTheSameSSHFPAlgorithm() {
        for curve in ["nistp256", "nistp384", "nistp521"] {
            XCTAssertEqual(KnownHostsStore.sshfpAlgorithm(for: "ecdsa-sha2-\(curve)"), 3, curve)
        }
    }

    /// SERVFAIL is what a validating resolver answers when the records fail DNSSEC.
    func testFailedDNSStatusIsNotReportedAsNoRecord() async throws {
        stubResponse(#"{"Status":2,"AD":false}"#)

        do {
            _ = try await makeResolver().records(hostname: "example.com")
            XCTFail("Expected dnsStatus")
        } catch let error as SSHFPResolverError {
            XCTAssertEqual(error, .dnsStatus(hostname: "example.com", status: 2))
        }
    }

    func testUnknownNameReturnsEmpty() async throws {
        stubResponse(#"{"Status":3,"AD":false}"#)

        let records = try await makeResolver().records(hostname: "example.com")
        XCTAssertTrue(records.isEmpty)
    }

    func testAuthenticatedAnswerReturnsTheRecordOfTheRequestedName() async throws {
        stubResponse(
            #"{"Status":0,"AD":true,"Answer":[{"type":44,"data":"4 2 AABB CCDD"}]}"#,
            expectedQuery: "name=example.com&type=SSHFP"
        )

        let records = try await makeResolver().records(hostname: "example.com")
        XCTAssertEqual(records, [SSHFPRecord(algorithm: 4, fingerprintType: 2, fingerprintHex: "aabbccdd")])
    }

    func testTimeoutThrowsTimedOutError() async throws {
        StubDNSProtocol.responseError = URLError(.timedOut)
        let resolver = makeResolver()

        do {
            _ = try await resolver.records(hostname: "example.com")
            XCTFail("Expected timedOut")
        } catch let error as SSHFPResolverError {
            XCTAssertEqual(error, .timedOut(hostname: "example.com"))
        }
    }

    func testMalformedSSHFPAnswerThrowsMalformedResponseError() async throws {
        StubDNSProtocol.requestHandler = { _ in
            let response = HTTPURLResponse(url: URL(string: "https://resolver.test")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {"Status":0,"AD":true,"Answer":[{"type":44,"data":"broken"}]}
            """
            return (response, Data(body.utf8))
        }

        let resolver = makeResolver()
        do {
            _ = try await resolver.records(hostname: "example.com")
            XCTFail("Expected malformedResponse")
        } catch let error as SSHFPResolverError {
            XCTAssertEqual(error, .malformedResponse(hostname: "example.com"))
        }
    }

    private func stubResponse(_ body: String, expectedQuery: String? = nil) {
        StubDNSProtocol.requestHandler = { request in
            if let expectedQuery {
                XCTAssertEqual(request.url?.query(), expectedQuery)
            }
            let response = HTTPURLResponse(url: URL(string: "https://resolver.test")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(body.utf8))
        }
    }

    private func makeResolver() -> DNSOverHTTPSSSHFPResolver {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDNSProtocol.self]
        let session = URLSession(configuration: configuration)
        return DNSOverHTTPSSSHFPResolver(
            endpoint: URL(string: "https://resolver.test/dns-query")!,
            timeout: 0.2,
            session: session
        )
    }
}

private final class StubDNSProtocol: URLProtocol {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var responseError: Error?

    static func reset() {
        requestHandler = nil
        responseError = nil
    }

    override class func canInit(with request: URLRequest) -> Bool {
        _ = request
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        if let responseError = Self.responseError {
            client?.urlProtocol(self, didFailWithError: responseError)
            return
        }
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
