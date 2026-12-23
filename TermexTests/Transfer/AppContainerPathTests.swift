import XCTest
@testable import Termex

final class AppContainerPathTests: XCTestCase {
    private let home = "/var/mobile/Containers/Data/Application/11111111-1111-1111-1111-111111111111"
    private let earlier = "/var/mobile/Containers/Data/Application/22222222-2222-2222-2222-222222222222"

    func testPathFollowsTheContainer() {
        XCTAssertEqual(
            AppContainerPath.current("\(earlier)/Library/Application Support/UploadStaging/a/b/report 1.txt", home: home),
            "\(home)/Library/Application Support/UploadStaging/a/b/report 1.txt"
        )
        XCTAssertEqual(AppContainerPath.current("\(home)/Downloads/a.txt", home: home), "\(home)/Downloads/a.txt")
    }

    func testOtherPathsStayAsTheyAre() {
        for path in ["", "/remote/a.txt", "a.txt", "\(earlier)/Downloads/../a.txt", "/Containers/Data/Application/x/a.txt"] {
            XCTAssertEqual(AppContainerPath.current(path, home: home), path)
        }
    }
}
