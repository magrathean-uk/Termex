import XCTest
@testable import Termex

final class ServerListOrderingTests: XCTestCase {
    private func server(_ name: String, host: String = "h", user: String = "u", favorite: Bool = false) -> ServerProfile {
        ServerProfile(name: name, hostname: host, username: user, isFavorite: favorite)
    }

    func testFavoritesComeFirstThenSorted() {
        let servers = [
            server("Charlie"),
            server("alpha", favorite: true),
            server("Bravo"),
            server("zeta", favorite: true),
        ]
        let ordered = ServerListOrdering.ordered(servers, sort: .name, search: "")
        XCTAssertEqual(ordered.map(\.name), ["alpha", "zeta", "Bravo", "Charlie"])
    }

    func testSortByHost() {
        let servers = [
            server("A", host: "zulu.example"),
            server("B", host: "alpha.example"),
        ]
        let ordered = ServerListOrdering.ordered(servers, sort: .host, search: "")
        XCTAssertEqual(ordered.map(\.hostname), ["alpha.example", "zulu.example"])
    }

    func testSearchFiltersAcrossNameHostUser() {
        let servers = [
            server("Prod", host: "prod.example", user: "root"),
            server("Staging", host: "stg.example", user: "deploy"),
        ]
        XCTAssertEqual(ServerListOrdering.ordered(servers, sort: .name, search: "deploy").map(\.name), ["Staging"])
        XCTAssertEqual(ServerListOrdering.ordered(servers, sort: .name, search: "prod.ex").map(\.name), ["Prod"])
        XCTAssertEqual(ServerListOrdering.ordered(servers, sort: .name, search: "zzz").count, 0)
    }

    func testFavoriteOrderingHoldsUnderSearch() {
        let servers = [
            server("api-west", favorite: false),
            server("api-east", favorite: true),
        ]
        let ordered = ServerListOrdering.ordered(servers, sort: .name, search: "api")
        XCTAssertEqual(ordered.map(\.name), ["api-east", "api-west"])
    }
}
