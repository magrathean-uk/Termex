import XCTest
@testable import Termex

@MainActor
final class AppSettingsFontCacheTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        AppSettings.resetDetectedMonospacedFontsCacheForTesting()
    }

    override func tearDown() async throws {
        // The made-up fonts must not reach another test.
        AppSettings.resetDetectedMonospacedFontsCacheForTesting()
        try await super.tearDown()
    }

    func testInstalledFontsAreLookedUpOnceUntilTheCacheIsReset() {
        var lookups = 0
        func fonts() -> [String] {
            TerminalFontCatalog.detectedMonospacedFonts {
                lookups += 1
                return ["Lookup \(lookups)"]
            }
        }

        XCTAssertEqual(fonts(), ["Lookup 1"])
        XCTAssertEqual(fonts(), ["Lookup 1"])
        XCTAssertEqual(AppSettings.detectedMonospacedFonts(), ["Lookup 1"], "the app reads the same cache")
        XCTAssertEqual(lookups, 1)

        AppSettings.resetDetectedMonospacedFontsCacheForTesting()

        XCTAssertEqual(fonts(), ["Lookup 2"])
        XCTAssertEqual(lookups, 2)
    }
}
