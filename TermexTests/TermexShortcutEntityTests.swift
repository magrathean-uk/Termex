import XCTest
@testable import Termex

final class TermexShortcutEntityTests: XCTestCase {
    private func server(name: String) -> ServerProfile {
        ServerProfile(name: name, hostname: "web.example.com", port: 2222, username: "deploy")
    }

    func testAppLockLeavesOnlyTheNameOfAServer() {
        let open = TermexServerEntity(server(name: "Web"), hidesDetails: false)
        XCTAssertEqual(open.name, "Web")
        XCTAssertEqual(open.host, "deploy@web.example.com:2222")

        let locked = TermexServerEntity(server(name: "Web"), hidesDetails: true)
        XCTAssertEqual(locked.name, "Web")
        XCTAssertNil(locked.host)
    }

    func testAppLockDoesNotShowTheHostOrCommandInPlaceOfAMissingName() {
        XCTAssertEqual(TermexServerEntity(server(name: ""), hidesDetails: false).name, "web.example.com")
        XCTAssertEqual(TermexServerEntity(server(name: ""), hidesDetails: true).name, "Unnamed Server")

        let snippet = Snippet(name: "", command: "uptime --pretty")
        XCTAssertEqual(TermexSnippetEntity(snippet, hidesDetails: true).name, "Unnamed Snippet")
    }

    func testOfferedNamesChangeWithARenameASnippetAndAppLock() {
        let web = server(name: "Web")
        let snippet = Snippet(name: "Uptime", command: "uptime")
        func offered(hidesDetails: Bool = false, snippets: [Snippet]) -> OfferedShortcutNames {
            OfferedShortcutNames(servers: [web], snippets: snippets, hidesDetails: hidesDetails)
        }
        let before = offered(snippets: [snippet])
        XCTAssertEqual(offered(snippets: [snippet]), before)
        XCTAssertNotEqual(offered(hidesDetails: true, snippets: [snippet]), before)
        XCTAssertNotEqual(offered(snippets: []), before)

        snippet.name = "Load"
        let renamedSnippet = offered(snippets: [snippet])
        XCTAssertNotEqual(renamedSnippet, before)

        web.name = "Web 2"
        XCTAssertNotEqual(offered(snippets: [snippet]), renamedSnippet)
    }
}
