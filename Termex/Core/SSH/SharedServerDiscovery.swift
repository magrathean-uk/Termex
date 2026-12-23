import Foundation
import Network
import Observation

struct DiscoveredSSHService: Identifiable, Hashable {
    var id: String
    var serviceName: String
    var hostName: String?
    var port: Int?
    var type = "_ssh._tcp"
    var domain = "local."
    /// The last lookup ended without an address. Another one can be started.
    var lookupFailed = false

    var endpointDescription: String {
        if let hostName, let port {
            return "\(hostName):\(port)"
        }
        return lookupFailed ? "Address not found" : "Resolving"
    }

    /// Takes the answer of a finished lookup. Without both a host and a port it found nothing usable.
    mutating func finishLookup(hostName: String?, port: Int?) {
        guard let hostName, !hostName.isEmpty, let port else {
            lookupFailed = !canSave
            return
        }
        self.hostName = hostName
        self.port = port
        lookupFailed = false
    }

    var canSave: Bool {
        hostName != nil && port != nil
    }

    var serverSeed: ServerDraftSeed? {
        guard let hostName, let port else { return nil }
        return ServerDraftSeed(name: serviceName, hostname: hostName, port: port)
    }
}

@MainActor @Observable
final class SharedServerDiscovery {
    private static let fakeSharedServersArgument = "-TERMEX_UI_TEST_FAKE_SHARED_SERVERS"

    enum State: Equatable {
        case idle
        case searching
        case ready
        case empty
        case offline(String)
        case failed(String)
    }

    var services: [DiscoveredSSHService] = []
    var state: State = .idle

    private var browser: NWBrowser?
    private var browserIsReady = false
    /// True once the browser has delivered a result set. Until then an empty list means "still
    /// searching", never "found nothing".
    private var hasDeliveredResults = false
    private var servicesByID: [String: DiscoveredSSHService] = [:]
    private var lookups: [String: Lookup] = [:]
    private let isDemoMode: () -> Bool

    /// One attempt. The number tells its answer from that of an earlier attempt for the same service.
    private struct Lookup {
        let number: UUID
        let resolver: SharedServerResolver
    }

    init(isDemoMode: @escaping () -> Bool = { AppModeManager.isDemoModeEnabled() }) {
        self.isDemoMode = isDemoMode
    }

    /// Whether a search of the real network is running.
    var isBrowsing: Bool { browser != nil }

    /// The state once the browser is ready: empty only after a result set has really arrived.
    static func readyState(hasServices: Bool, hasDeliveredResults: Bool) -> State {
        if hasServices { return .ready }
        return hasDeliveredResults ? .empty : .searching
    }

    func start() {
        guard browser == nil else { return }
        browserIsReady = false
        hasDeliveredResults = false

        // Demo mode must not search the network, which would also ask for the local network permission.
        if isDemoMode() || Self.usesSampleForUITest {
            showSampleServices()
            return
        }

        state = .searching

        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_ssh._tcp", domain: "local."), using: parameters)

        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleBrowserState(state)
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.handleResults(results)
            }
        }

        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        browserIsReady = false
        hasDeliveredResults = false
        state = .idle

        for lookup in lookups.values {
            lookup.resolver.stop()
        }
        lookups.removeAll()
    }

    func refresh() {
        stop()
        servicesByID.removeAll()
        services.removeAll()
        start()
    }

    private static var usesSampleForUITest: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains(fakeSharedServersArgument)
        #else
        false
        #endif
    }

    private func showSampleServices() {
        let service = DiscoveredSSHService(
            id: "demo.termex.shared|_ssh._tcp|local.",
            serviceName: "Demo Bastion",
            hostName: "bastion.demo.local",
            port: 22
        )
        servicesByID = [service.id: service]
        services = [service]
        browserIsReady = true
        state = .ready
    }

    private func handleBrowserState(_ state: NWBrowser.State) {
        switch state {
        case .failed(let error):
            browserIsReady = false
            self.state = .failed(error.localizedDescription)
        case .waiting(let error):
            browserIsReady = false
            self.state = .offline(error.localizedDescription)
        case .ready:
            browserIsReady = true
            self.state = Self.readyState(
                hasServices: !servicesByID.isEmpty,
                hasDeliveredResults: hasDeliveredResults
            )
        default:
            break
        }
    }

    private func handleResults(_ results: Set<NWBrowser.Result>) {
        hasDeliveredResults = true
        var seenIDs = Set<String>()

        for result in results {
            guard case let .service(name: name, type: type, domain: domain, interface: _) = result.endpoint else {
                continue
            }

            let id = serviceID(name: name, type: type, domain: domain)
            seenIDs.insert(id)

            if servicesByID[id] == nil {
                servicesByID[id] = DiscoveredSSHService(
                    id: id,
                    serviceName: name,
                    hostName: nil,
                    port: nil,
                    type: type,
                    domain: domain
                )
            }

            startLookup(for: id)
        }

        let staleIDs = servicesByID.keys.filter { !seenIDs.contains($0) }
        for id in staleIDs {
            servicesByID.removeValue(forKey: id)
            lookups.removeValue(forKey: id)?.resolver.stop()
        }

        publishServices()
    }

    /// Looks up a service again after its address was not found.
    func retryLookup(for id: DiscoveredSSHService.ID) {
        startLookup(for: id)
        publishServices()
    }

    private func startLookup(for id: String) {
        guard lookups[id] == nil, let service = servicesByID[id] else { return }
        servicesByID[id]?.lookupFailed = false
        let number = UUID()
        // Network framework would give the address of the moment. The host name still works after
        // the server gets another address, and only this interface reports it.
        let resolver = SharedServerResolver(
            name: service.serviceName, type: service.type, domain: service.domain
        ) { [weak self] hostName, port in
            Task { @MainActor [weak self] in
                self?.finishLookup(for: id, number: number, hostName: hostName, port: port)
            }
        }
        lookups[id] = Lookup(number: number, resolver: resolver)
        resolver.start()
    }

    private func finishLookup(for id: String, number: UUID, hostName: String?, port: Int?) {
        guard lookups[id]?.number == number else { return }
        servicesByID[id]?.finishLookup(hostName: hostName, port: port)
        if servicesByID[id]?.canSave != true {
            // Without this, neither Retry nor a new announcement could start another lookup.
            lookups.removeValue(forKey: id)?.resolver.stop()
        }
        publishServices()
    }

    private func publishServices() {
        services = servicesByID.values.sorted {
            if $0.canSave != $1.canSave {
                return $0.canSave && !$1.canSave
            }
            return $0.serviceName.localizedCaseInsensitiveCompare($1.serviceName) == .orderedAscending
        }

        guard browserIsReady else { return }
        state = services.isEmpty ? .empty : .ready
    }

    private func serviceID(name: String, type: String, domain: String) -> String {
        [name, type, domain].joined(separator: "|")
    }
}

private final class SharedServerResolver: NSObject, NetServiceDelegate {
    private var service: NetService?
    private let onUpdate: (String?, Int?) -> Void

    init(name: String, type: String, domain: String, onUpdate: @escaping (String?, Int?) -> Void) {
        self.onUpdate = onUpdate
        super.init()
        let service = NetService(domain: domain, type: type, name: name)
        service.delegate = self
        self.service = service
    }

    func start() {
        service?.resolve(withTimeout: 5)
    }

    func stop() {
        service?.stop()
        service = nil
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        let hostName = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        onUpdate(hostName, sender.port > 0 ? sender.port : nil)
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String : NSNumber]) {
        onUpdate(nil, nil)
    }
}
