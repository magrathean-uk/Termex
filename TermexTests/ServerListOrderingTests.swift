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
        let staging = [
            server("Staging west", host: "west.example", user: "root", favorite: true),
            server("Staging east", host: "east.example", user: "deploy", favorite: false),
        ]
        XCTAssertEqual(ServerListOrdering.ordered(staging, sort: .name, search: "Staging").map(\.name),
                       ["Staging west", "Staging east"])
    }

    func testRecentSearchOnlySortsMatchesAndKeepsTiesStable() {
        let first = server("Z", user: "deploy")
        let second = server("A", user: "deploy")
        let hidden = server("Other")
        let pinned = server("Pinned", host: "Deploy.local", favorite: true)
        let rows = ServerListOrdering.ordered(
            [first, hidden, second, pinned], sort: .recent, search: " deploy "
        ) { item in
            XCTAssertFalse(item === hidden)
            return Date(timeIntervalSince1970: 100)
        }
        XCTAssertEqual(rows.map(\.name), ["Pinned", "Z", "A"])
    }

    // MARK: - Row presentation

    func testSubtitleOmitsStandardPortButShowsNonStandard() {
        let plain = ServerProfile(name: "A", hostname: "a.example", port: 22, username: "root")
        let odd = ServerProfile(name: "B", hostname: "b.example", port: 2222, username: "root")
        let colliding = ServerRowFormatter.collidingNames([plain, odd])
        XCTAssertEqual(ServerRowFormatter.subtitle(for: plain, collidingNames: colliding), "root@a.example")
        XCTAssertEqual(ServerRowFormatter.subtitle(for: odd, collidingNames: colliding), "root@b.example:2222")
    }

    func testCollidingNamesAlwaysShowPortCaseInsensitively() {
        let one = ServerProfile(name: "Prod", hostname: "one.example", port: 22, username: "root")
        let two = ServerProfile(name: "prod", hostname: "two.example", port: 22, username: "root")
        let colliding = ServerRowFormatter.collidingNames([one, two])
        XCTAssertEqual(ServerRowFormatter.subtitle(for: one, collidingNames: colliding), "root@one.example:22")
        XCTAssertEqual(ServerRowFormatter.subtitle(for: two, collidingNames: colliding), "root@two.example:22")
    }

    func testRowStateComesFromRealPhase() {
        XCTAssertEqual(ServerRowState.resolve(isConnected: true, phase: .connected), .connected)
        XCTAssertEqual(ServerRowState.resolve(isConnected: false, phase: .authenticating), .connecting)
        XCTAssertEqual(ServerRowState.resolve(isConnected: false, phase: .reconnecting), .connecting)
        XCTAssertEqual(ServerRowState.resolve(isConnected: false, phase: .failed), .idle)
        XCTAssertEqual(ServerRowState.resolve(isConnected: false, phase: .suspended), .idle)
        XCTAssertEqual(ServerRowState.resolve(isConnected: false, phase: nil), .idle)
    }

    // MARK: - Dashboard layout

    func testContentModes() {
        XCTAssertEqual(DashboardLayout.content(serverCount: 0, workplaceCount: 0, search: ""), .empty)
        XCTAssertEqual(DashboardLayout.content(serverCount: 0, workplaceCount: 1, search: ""), .library)
        XCTAssertEqual(DashboardLayout.content(serverCount: 3, workplaceCount: 0, search: "  "), .library)
        XCTAssertEqual(DashboardLayout.content(serverCount: 3, workplaceCount: 0, search: "pro"), .search)
        XCTAssertEqual(DashboardLayout.content(serverCount: 0, workplaceCount: 0, search: "x"), .search)
    }

    func testZeroSummariesAreHidden() {
        XCTAssertEqual(DashboardLayout.summaries(transfersNeedingAttention: 0, credentialIssues: 0), [])
        XCTAssertEqual(
            DashboardLayout.summaries(transfersNeedingAttention: 2, credentialIssues: 0),
            [.transfersNeedingAttention(2)]
        )
        XCTAssertEqual(
            DashboardLayout.summaries(transfersNeedingAttention: 1, credentialIssues: 3),
            [.transfersNeedingAttention(1), .credentialIssues(3)]
        )
    }

    func testWorkplaceSearchMatchesNameOrMemberServer() {
        let prod = server("Prod", host: "prod.example")
        let other = server("Other")
        let byName = Workplace(name: "Production Estate")
        let byMember = Workplace(name: "Team")
        byMember.serverIDs = [prod.id]
        let unrelated = Workplace(name: "Lab")
        unrelated.serverIDs = [other.id]
        let matching = ServerListOrdering.ordered([prod, other], sort: .name, search: "prod")
        let result = DashboardLayout.workplaces(
            [unrelated, byMember, byName],
            matching: "prod",
            matchingServers: matching
        )
        XCTAssertEqual(result.map(\.name), ["Production Estate", "Team"])
        XCTAssertEqual(DashboardLayout.workplaces([unrelated], matching: "zzz", matchingServers: []).count, 0)
    }
}
