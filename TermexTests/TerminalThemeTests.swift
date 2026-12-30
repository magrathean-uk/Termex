import XCTest
import UIKit
@preconcurrency import SwiftTerm
@testable import TerminalKit
@testable import Termex

@MainActor
final class TerminalThemeTests: XCTestCase {
    private let terminalColorSchemeKey = SavedTheme.key
    private var savedTheme: SavedTheme!

    override func setUp() async throws {
        try await super.setUp()
        savedTheme = SavedTheme()
    }

    override func tearDown() async throws {
        savedTheme.restore()
        TerminalScreenAwakeCoordinator.shared.resetForTesting()
        try await super.tearDown()
    }

    func testEveryThemeHasADistinguishablePalette() {
        for scheme in TerminalColorScheme.allCases {
            let palette = scheme.terminalPalette
            XCTAssertEqual(palette.ansi.count, 16, scheme.rawValue)
            let issues = palette.issues(foreground: scheme.foregroundRGB, background: scheme.backgroundRGB)
            XCTAssertTrue(issues.isEmpty, "\(scheme.rawValue): \(issues.map(\.description))")
        }
    }

    func testSelectedTextIsReadableInTheTerminalForEveryTheme() {
        for scheme in TerminalColorScheme.allCases {
            let controller = TerminalController()
            // Its view has a display link, which keeps the view alive until then.
            defer { controller.dispose() }
            let coordinator = TerminalEmulatorView(controller: controller, onInput: { _ in }, onResize: { _, _ in })
                .makeCoordinator()
            let view = controller.makeOrReuseView(
                delegate: coordinator,
                fontName: "Menlo",
                fontSize: 14,
                foregroundColor: scheme.foregroundColor,
                backgroundColor: scheme.backgroundColor,
                palette: scheme.terminalPalette,
                rendererBackend: .swiftTerm,
                allowMouseReporting: true,
                optionAsMetaKey: true,
                allowClipboardWriting: true
            )
            let contrast = rgb(view.selectedTextForegroundColor)
                .contrastRatio(with: rgb(view.selectedTextBackgroundColor))
            XCTAssertGreaterThanOrEqual(contrast, 3.0, scheme.rawValue)
        }
    }

    private func rgb(_ color: UIColor) -> TerminalRGB {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        return TerminalRGB(
            red: UInt8((red * 255).rounded()),
            green: UInt8((green * 255).rounded()),
            blue: UInt8((blue * 255).rounded())
        )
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
        UserDefaults.standard.set("unknown-theme", forKey: terminalColorSchemeKey)

        XCTAssertEqual(AppSettingsDefaultsStore.live.load().terminalColorScheme, .whiteOnBlack)
    }

    func testDetectedFontsAreMonospaced() {
        let fonts = AppSettings.detectedMonospacedFonts()
        XCTAssertTrue(fonts.contains("Menlo-Regular"), "\(fonts)")
        XCTAssertTrue(fonts.contains("CourierNewPSMT"), "\(fonts)")
        XCTAssertFalse(fonts.contains("HelveticaNeue"))
        XCTAssertFalse(fonts.contains("Georgia"))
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

/// The theme that the app shows and the one that its preferences hold.
@MainActor
private struct SavedTheme {
    static let key = "terminalColorScheme"
    private let selected = AppSettings.shared.terminalColorScheme
    private let stored = UserDefaults.standard.string(forKey: key)

    /// Selecting a theme also stores it, so the stored one comes last.
    func restore() {
        AppSettings.shared.terminalColorScheme = selected
        Self.store(stored)
    }

    static func store(_ rawValue: String?) {
        if let rawValue {
            UserDefaults.standard.set(rawValue, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
