import XCTest
import UIKit
import TerminalKit
@testable import Termex

@MainActor
final class TerminalThemeTests: XCTestCase {
    private let terminalColorSchemeKey = "terminalColorScheme"

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: terminalColorSchemeKey)
        TerminalScreenAwakeCoordinator.shared.resetForTesting()
        try await super.tearDown()
    }

    func testThemePackHasTenCuratedThemes() {
        XCTAssertEqual(TerminalColorScheme.allCases.count, 10)
    }

    func testEveryThemeProvidesThreePreviewSwatches() {
        for scheme in TerminalColorScheme.allCases {
            XCTAssertEqual(scheme.swatches.count, 3, "\(scheme.rawValue)")
        }
    }

    func testEveryThemeHasADistinguishablePalette() {
        for scheme in TerminalColorScheme.allCases {
            let palette = scheme.terminalPalette
            XCTAssertEqual(palette.ansi.count, 16, scheme.rawValue)
            let issues = palette.issues(foreground: scheme.foregroundRGB, background: scheme.backgroundRGB)
            XCTAssertTrue(issues.isEmpty, "\(scheme.rawValue): \(issues.map(\.description))")
        }
    }

    func testPaletteTablesAreDistinctBetweenLightAndDarkThemes() {
        XCTAssertNotEqual(TerminalColorScheme.whiteOnBlack.terminalPalette.ansi,
                          TerminalColorScheme.blackOnWhite.terminalPalette.ansi)
    }

    func testPreviewTextStatesAreAllDistinct() {
        for scheme in TerminalColorScheme.allCases {
            let states = TerminalPreviewSample.stateColours(for: scheme)
            XCTAssertEqual(Set(states.map { "\($0.foreground)\($0.background)" }).count, states.count, scheme.rawValue)
        }
    }

    func testSavingThemeWritesRawValueToDefaults() {
        AppSettings.shared.terminalColorScheme = .solarizedDark

        XCTAssertEqual(
            UserDefaults.standard.string(forKey: terminalColorSchemeKey),
            TerminalColorScheme.solarizedDark.rawValue
        )
    }

    func testUnknownThemeRawValueFallsBackToWhiteOnBlack() {
        let restored = TerminalColorScheme(rawValue: "unknown-theme") ?? .whiteOnBlack

        XCTAssertEqual(restored, .whiteOnBlack)
    }

    func testDetectedFontsAreMonospaced() {
        for fontName in AppSettings.detectedMonospacedFonts() {
            XCTAssertTrue(AppSettings.isMonospacedFont(named: fontName), fontName)
        }
    }

    func testKnownFontMonospaceClassification() {
        XCTAssertTrue(AppSettings.isMonospacedFont(named: "Menlo"))
        XCTAssertFalse(AppSettings.isMonospacedFont(named: "HelveticaNeue"))
    }

    func testScreenAwakeCoordinatorTracksMultipleVisibleSessions() {
        let first = UUID()
        let second = UUID()

        TerminalScreenAwakeCoordinator.shared.setActive(true, for: first)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)

        TerminalScreenAwakeCoordinator.shared.setActive(true, for: second)
        TerminalScreenAwakeCoordinator.shared.setActive(false, for: first)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)

        TerminalScreenAwakeCoordinator.shared.setActive(false, for: second)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
    }
}
