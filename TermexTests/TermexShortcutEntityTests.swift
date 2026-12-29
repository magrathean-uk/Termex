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

    func testCopiesWithOneIdentifierAreOfferedOnceAsTheFirstOne() {
        let id = UUID()
        let first = ServerProfile(id: id, name: "Web", hostname: "web.example.com", port: 22, username: "deploy")
        let second = ServerProfile(id: id, name: "Web old", hostname: "old.example.com", port: 22, username: "root")
        let snippet = Snippet(id: id, name: "Uptime", command: "uptime")
        let snippetCopy = Snippet(id: id, name: "Load", command: "uptime")

        for hidesDetails in [false, true] {
            let entities = ShortcutRecords.entities(from: [first, second]) {
                TermexServerEntity($0, hidesDetails: hidesDetails)
            }
            XCTAssertEqual(entities.map(\.name), ["Web"])
            let offered = OfferedShortcutNames(
                servers: [first, second], snippets: [snippet, snippetCopy], hidesDetails: hidesDetails
            )
            XCTAssertEqual(
                offered,
                OfferedShortcutNames(servers: [first], snippets: [snippet], hidesDetails: hidesDetails)
            )
            XCTAssertNotEqual(
                offered,
                OfferedShortcutNames(servers: [second], snippets: [snippetCopy], hidesDetails: hidesDetails)
            )
        }
    }

    /// Copies that share a name and a date must not be left to the order of the store.
    func testOrderDecidesBetweenCopiesThatDifferOnlyInTheirContent() {
        let id = UUID()
        let date = Date(timeIntervalSince1970: 1_000_000)
        let servers = [("b.example.com", 22, "root"), ("a.example.com", 22, "root"), ("a.example.com", 22, "ada"), ("a.example.com", 21, "ada")]
            .map { ServerProfile(id: id, name: "Web", hostname: $0.0, port: $0.1, username: $0.2) }
        let snippets = ["uptime", "date"].map { Snippet(id: id, name: "Check", command: $0, createdAt: date) }
        for shuffled in [servers, servers.reversed(), servers.shuffled()] {
            let first = shuffled.sorted(using: ShortcutRecords.serverOrder).first
            XCTAssertEqual(first.map { "\($0.username)@\($0.hostname):\($0.port)" }, "ada@a.example.com:21")
        }
        for shuffled in [snippets, snippets.reversed()] {
            XCTAssertEqual(shuffled.sorted(using: ShortcutRecords.snippetOrder).first?.command, "date")
        }
    }

    func testOnlyRequestedRecordsBecomeEntities() {
        struct Record: Identifiable {
            let id: UUID
            let name: String
        }
        let wanted = UUID()
        var records = (0 ..< 500).map { Record(id: UUID(), name: "Server \($0)") }
        records.insert(Record(id: wanted, name: "Copy one"), at: 20)
        records.append(Record(id: wanted, name: "Copy two"))
        var built = 0
        func names(for ids: Set<UUID>?) -> [String] {
            built = 0
            return ShortcutRecords.entities(from: records, for: ids) { record in
                built += 1
                return record.name
            }
        }

        XCTAssertEqual(names(for: [wanted]), ["Copy one"])
        XCTAssertEqual(built, 1)
        XCTAssertEqual(names(for: []), [])
        XCTAssertEqual(built, 0)
        XCTAssertEqual(names(for: nil), records.dropLast().map(\.name), "suggestions keep the order of the library")
    }
}
