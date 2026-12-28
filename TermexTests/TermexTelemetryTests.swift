@testable import MagratheanStats
import XCTest
@testable import Termex

/// The stats package drops a value that is not one short token, and says nothing. Every value that Termex can send
/// has to come through its filter unchanged.
final class TermexTelemetryTests: XCTestCase {
    func testEverySetupPassesTheFilter() {
        for modes in [[], ["password"], ["key"], ["password", "key"], ["agent"]] {
            for count in [0, 1, 2, 6, 21] {
                let authModes = modes.isEmpty ? [] : (0..<max(count, modes.count)).map { modes[$0 % modes.count] }
                assertPasses(TermexTelemetry.setupData(authModes: authModes), keys: modes.isEmpty || modes == ["agent"]
                    ? ["count"] : ["count", "auth"])
            }
        }
    }

    func testEveryFeaturePassesTheFilter() {
        XCTAssertEqual(Set(TermexTelemetry.Feature.allCases.map(\.rawValue)), ["sftp", "tmux", "snippets", "port_forward"])
        for feature in TermexTelemetry.Feature.allCases { assertPasses(feature.data, keys: ["name"]) }
    }

    func testEveryConnectionResultPassesTheFilter() {
        for ok in [true, false] { assertPasses(TermexTelemetry.connectionData(ok: ok), keys: ["result"]) }
        XCTAssertTrue(UsageReporter.isName(TermexTelemetry.connectionFailed))
    }

    func testEverySessionLengthPassesTheFilter() {
        let expected: [(seconds: TimeInterval, length: String)] = [
            (0, "<1m"), (59, "<1m"),
            (60, "1-10m"), (599, "1-10m"),
            (600, "10-60m"), (3599, "10-60m"),
            (3600, ">1h"), (90_000, ">1h"),
        ]
        for (seconds, length) in expected {
            let data = TermexTelemetry.sessionData(lasted: seconds)
            assertPasses(data, keys: ["length"])
            XCTAssertEqual(data["length"], .string(length), "a session of \(seconds) seconds")
        }
    }

    /// The filter does drop what this test guards against.
    func testAValueWithASpaceOrADotIsDropped() {
        for value in ["iOS 27", "27.3"] { XCTAssertEqual(UsageReporter.cleaned(["os": .string(value)]), [:]) }
    }

    private func assertPasses(
        _ data: [String: UsageValue], keys: Set<String>, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(Set(data.keys), keys, file: file, line: line)
        XCTAssertEqual(UsageReporter.cleaned(data), data, file: file, line: line)
    }
}
