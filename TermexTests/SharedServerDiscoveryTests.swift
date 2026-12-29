import Network
import XCTest
@testable import Termex

@MainActor
final class SharedServerDiscoveryTests: XCTestCase {
    func testDemoModeListsASampleWithoutSearchingTheNetwork() {
        let discovery = SharedServerDiscovery(isDemoMode: { true })
        defer { discovery.stop() }

        discovery.start()

        XCTAssertFalse(discovery.isBrowsing)
        XCTAssertEqual(discovery.state, .ready)
        XCTAssertFalse(discovery.services.isEmpty)
    }

    func testAFailedLookupIsNotShownAsResolving() {
        var service = DiscoveredSSHService(id: "s", serviceName: "Office", hostName: nil, port: nil)
        XCTAssertEqual(service.endpointDescription, "Resolving")

        service.finishLookup(hostName: nil, port: nil)
        XCTAssertTrue(service.lookupFailed)
        XCTAssertFalse(service.canSave)
        XCTAssertNotEqual(service.endpointDescription, "Resolving")

        service.finishLookup(hostName: "office.local", port: 22)
        XCTAssertFalse(service.lookupFailed)
        XCTAssertEqual(service.endpointDescription, "office.local:22")

        // A late failure does not take away an address that was found.
        service.finishLookup(hostName: nil, port: nil)
        XCTAssertFalse(service.lookupFailed)
        XCTAssertTrue(service.canSave)
    }

    func testQueuedCallbacksOfAReplacedBrowserAreIgnored() async throws {
        let network = FakeNetwork()
        let discovery = network.makeDiscovery()
        defer { discovery.stop() }
        discovery.start()
        let first = try XCTUnwrap(network.browsers.last)

        // Both callbacks have fired, but their work still waits for the main actor.
        first.deliver(["Old"])
        first.report(.failed(.posix(.ENETDOWN)))
        discovery.refresh()
        let second = try XCTUnwrap(network.browsers.last)
        XCTAssertTrue(first.isCancelled)
        XCTAssertFalse(second === first)
        second.report(.ready)
        second.deliver(["New"])
        await network.settle()

        XCTAssertEqual(discovery.services.map(\.serviceName), ["New"])
        XCTAssertEqual(discovery.state, .ready)
        XCTAssertEqual(network.lookedUpNames, ["New"])
    }

    func testLateCallbacksOfAReplacedBrowserChangeNothing() async throws {
        let network = FakeNetwork()
        let discovery = network.makeDiscovery()
        defer { discovery.stop() }
        discovery.start()
        let first = try XCTUnwrap(network.browsers.last)
        discovery.refresh()
        let second = try XCTUnwrap(network.browsers.last)
        second.report(.ready)
        second.deliver(["New"])
        await network.settle()
        let lookup = try XCTUnwrap(network.resolvers.last)

        for late in [NWBrowser.State.failed(.posix(.ENETDOWN)), .waiting(.posix(.ENETDOWN)), .ready] {
            first.report(late)
            await network.settle()
            XCTAssertEqual(discovery.state, .ready)
        }
        for late in [["Old"], []] {
            first.deliver(late)
            await network.settle()
            XCTAssertEqual(discovery.services.map(\.serviceName), ["New"])
            XCTAssertEqual(discovery.state, .ready)
        }
        XCTAssertEqual(network.lookedUpNames, ["New"])
        XCTAssertFalse(lookup.isStopped)

        // The current lookup still gets its answer.
        lookup.answer("new.example", 22)
        await network.settle()
        XCTAssertEqual(discovery.services.first?.endpointDescription, "new.example:22")
    }

    func testARetryAfterAFailureStartsClean() async throws {
        let network = FakeNetwork()
        let discovery = network.makeDiscovery()
        defer { discovery.stop() }
        discovery.start()
        let first = try XCTUnwrap(network.browsers.last)
        first.report(.failed(.posix(.ENETDOWN)))
        await network.settle()
        guard case .failed = discovery.state else {
            return XCTFail("The current browser's failure is not shown: \(discovery.state)")
        }

        discovery.refresh()
        first.report(.failed(.posix(.ENETDOWN)))
        await network.settle()
        XCTAssertEqual(discovery.state, .searching)

        let second = try XCTUnwrap(network.browsers.last)
        second.report(.ready)
        second.deliver([])
        await network.settle()
        XCTAssertEqual(discovery.state, .empty)
    }

    func testNothingChangesWhileTheScreenIsGone() async throws {
        let network = FakeNetwork()
        let discovery = network.makeDiscovery()
        defer { discovery.stop() }
        discovery.start()
        let first = try XCTUnwrap(network.browsers.last)
        first.report(.ready)
        first.deliver(["Queued"])
        discovery.stop()
        first.deliver(["Late"])
        first.report(.failed(.posix(.ENETDOWN)))
        await network.settle()

        XCTAssertFalse(discovery.isBrowsing)
        XCTAssertEqual(discovery.state, .idle)
        XCTAssertTrue(discovery.services.isEmpty)
        XCTAssertTrue(network.lookedUpNames.isEmpty)

        discovery.start()
        let second = try XCTUnwrap(network.browsers.last)
        XCTAssertFalse(second === first)
        first.deliver(["Late"])
        second.report(.ready)
        second.deliver(["Back"])
        await network.settle()
        XCTAssertEqual(discovery.services.map(\.serviceName), ["Back"])
        XCTAssertEqual(discovery.state, .ready)
        XCTAssertEqual(network.lookedUpNames, ["Back"])
    }

    func testLateCallbacksDoNotReplaceTheSample() async throws {
        let network = FakeNetwork()
        let discovery = network.makeDiscovery()
        defer { discovery.stop() }
        discovery.start()
        let browser = try XCTUnwrap(network.browsers.last)
        browser.deliver(["Queued"])

        network.isDemoMode = true
        discovery.refresh()
        let sample = discovery.services
        XCTAssertFalse(sample.isEmpty)
        browser.deliver([])
        browser.report(.failed(.posix(.ENETDOWN)))
        await network.settle()

        XCTAssertEqual(network.browsers.count, 1)
        XCTAssertFalse(discovery.isBrowsing)
        XCTAssertEqual(discovery.services, sample)
        XCTAssertEqual(discovery.state, .ready)
        XCTAssertTrue(network.lookedUpNames.isEmpty)
    }
}

/// Stands in for Bonjour. It records what the discovery starts and delivers only what a test asks for.
@MainActor
private final class FakeNetwork {
    var isDemoMode = false
    private(set) var browsers: [FakeBrowser] = []
    private(set) var resolvers: [FakeResolver] = []

    var lookedUpNames: [String] { resolvers.map(\.name) }

    func makeDiscovery() -> SharedServerDiscovery {
        SharedServerDiscovery(
            isDemoMode: { self.isDemoMode },
            makeBrowser: {
                let browser = FakeBrowser()
                self.browsers.append(browser)
                return browser
            },
            makeResolver: { service, onUpdate in
                let resolver = FakeResolver(name: service.serviceName, onUpdate: onUpdate)
                self.resolvers.append(resolver)
                return resolver
            }
        )
    }

    /// Lets the callbacks that are already queued on the main actor run.
    func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }
}

private final class FakeBrowser: SharedServerBrowsing {
    private var onState: (@Sendable (NWBrowser.State) -> Void)?
    private var onEndpoints: (@Sendable (Set<NWEndpoint>) -> Void)?
    private(set) var isCancelled = false

    func start(
        onState: @escaping @Sendable (NWBrowser.State) -> Void,
        onEndpoints: @escaping @Sendable (Set<NWEndpoint>) -> Void
    ) {
        self.onState = onState
        self.onEndpoints = onEndpoints
    }

    /// Keeps the callbacks, because a cancelled browser can still have some on their way.
    func cancel() {
        isCancelled = true
    }

    func report(_ state: NWBrowser.State) {
        onState?(state)
    }

    func deliver(_ names: [String]) {
        onEndpoints?(Set(names.map {
            NWEndpoint.service(name: $0, type: "_ssh._tcp", domain: "local.", interface: nil)
        }))
    }
}

private final class FakeResolver: SharedServerResolving {
    let name: String
    private let onUpdate: (String?, Int?) -> Void
    private(set) var isStopped = false

    init(name: String, onUpdate: @escaping (String?, Int?) -> Void) {
        self.name = name
        self.onUpdate = onUpdate
    }

    func start() {}

    func stop() {
        isStopped = true
    }

    func answer(_ hostName: String?, _ port: Int?) {
        onUpdate(hostName, port)
    }
}
