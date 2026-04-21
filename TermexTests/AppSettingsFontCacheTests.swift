import XCTest
@testable import Termex

@MainActor
final class AppSettingsFontCacheTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        AppSettings.resetDetectedMonospacedFontsCacheForTesting()
    }

    func testDetectedMonospacedFontsCacheReturnsStableValues() {
        let first = AppSettings.detectedMonospacedFonts()
        let second = AppSettings.detectedMonospacedFonts()

        XCTAssertEqual(first, second)
    }
}
