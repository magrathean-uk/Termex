import XCTest
@testable import Termex

final class PluralisationTests: XCTestCase {
    func testSingularOnlyForExactlyOne() {
        XCTAssertEqual(TermexDesign.plural(1, "server"), "1 server")
        XCTAssertEqual(TermexDesign.plural(0, "server"), "0 servers")
        XCTAssertEqual(TermexDesign.plural(2, "server"), "2 servers")
    }

    func testExplicitPluralAndMultiWordNoun() {
        XCTAssertEqual(TermexDesign.plural(1, "credential issue"), "1 credential issue")
        XCTAssertEqual(TermexDesign.plural(3, "credential issue"), "3 credential issues")
        XCTAssertEqual(TermexDesign.plural(2, "entry", "entries"), "2 entries")
    }

    func testCertificateSummaryUsesHelper() {
        XCTAssertNil(KeyIdentityPresentation.certificateSummary(count: 0))
        XCTAssertEqual(KeyIdentityPresentation.certificateSummary(count: 1), "1 certificate attached")
        XCTAssertEqual(KeyIdentityPresentation.certificateSummary(count: 2), "2 certificates attached")
    }
}
