import Foundation

struct TailnetImportRequest: Equatable, Sendable {
    var tailnet: String
    var apiToken: String

    var normalizedTailnet: String {
        let trimmed = tailnet.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "-" : trimmed
    }

    var normalizedToken: String {
        apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Equal for two requests that ask for the same list.
    var normalized: Self {
        Self(tailnet: normalizedTailnet, apiToken: normalizedToken)
    }
}

enum TailnetImportError: LocalizedError, Equatable {
    case missingToken
    case invalidTailnet
    case transport(String)
    case httpStatus(Int, String?)
    case malformedResponse
    case savedTokenNotDeleted

    var errorDescription: String? {
        switch self {
        case .missingToken:
            return "API token is required."
        case .invalidTailnet:
            return "Tailnet name is invalid."
        case let .transport(message):
            return "Tailscale API request failed. \(message)"
        case let .httpStatus(status, message):
            if let message, !message.isEmpty {
                return "Tailscale API returned HTTP \(status). \(message)"
            }
            return "Tailscale API returned HTTP \(status)."
        case .malformedResponse:
            return "Tailscale API response could not be read."
        case .savedTokenNotDeleted:
            return "The saved API token could not be deleted. Unlock the device and try again."
        }
    }
}

struct TailnetDevice: Decodable, Equatable, Identifiable, Sendable {
    var id: String
    var nodeID: String?
    var name: String?
    var hostname: String?
    var addresses: [String]
    var user: String?
    var os: String?
    var clientVersion: String?
    var blocksIncomingConnections: Bool?
    var authorized: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case nodeID = "nodeId"
        case name
        case hostname
        case addresses
        case user
        case os
        case clientVersion
        case blocksIncomingConnections
        case authorized
    }

    init(
        id: String,
        nodeID: String? = nil,
        name: String? = nil,
        hostname: String? = nil,
        addresses: [String] = [],
        user: String? = nil,
        os: String? = nil,
        clientVersion: String? = nil,
        blocksIncomingConnections: Bool? = nil,
        authorized: Bool? = nil
    ) {
        self.id = id
        self.nodeID = nodeID
        self.name = name
        self.hostname = hostname
        self.addresses = addresses
        self.user = user
        self.os = os
        self.clientVersion = clientVersion
        self.blocksIncomingConnections = blocksIncomingConnections
        self.authorized = authorized
    }

    var stableID: String {
        nodeID?.nilIfBlank ?? id.nilIfBlank ?? preferredSSHHost ?? "unidentified-device"
    }

    var displayName: String {
        hostname?.nilIfBlank
            ?? name?.split(separator: ".").first.map(String.init)
            ?? preferredSSHHost
            ?? "Tailnet Device"
    }

    var preferredSSHHost: String? {
        if let name = name?.nilIfBlank {
            return name
        }
        if let hostname = hostname?.nilIfBlank {
            return hostname
        }
        return addresses.first { $0.contains(".") } ?? addresses.first
    }

    var canImportForSSH: Bool {
        authorized != false && blocksIncomingConnections != true && preferredSSHHost != nil
    }
}

extension TailnetDevice {
    /// What demo mode lists in place of the devices of a real tailnet.
    static let demoDevices = [
        TailnetDevice(
            id: "demo-build", name: "build.demo.example.com", hostname: "build",
            addresses: ["192.0.2.21"], user: "demo@example.com", os: "linux"
        ),
        TailnetDevice(
            id: "demo-storage", name: "storage.demo.example.com", hostname: "storage",
            addresses: ["192.0.2.22"], user: "demo@example.com", os: "linux"
        ),
    ]
}

struct TailnetAPIClient {
    private struct WrappedDevicesResponse: Decodable {
        var devices: [TailnetDevice]
    }

    private struct ErrorResponse: Decodable {
        var message: String?
        var error: String?
    }

    var baseURL: URL
    var timeout: TimeInterval
    var session: URLSession?
    /// Demo mode never sends a request, whichever screen asks.
    var isDemoMode: Bool

    init(
        baseURL: URL = URL(string: "https://api.tailscale.com/api/v2")!,
        timeout: TimeInterval = 10,
        session: URLSession? = nil,
        isDemoMode: Bool = AppModeManager.isDemoModeEnabled()
    ) {
        self.baseURL = baseURL
        self.timeout = timeout
        self.session = session
        self.isDemoMode = isDemoMode
    }

    func devices(for request: TailnetImportRequest) async throws -> [TailnetDevice] {
        if isDemoMode { return TailnetDevice.demoDevices }
        let token = request.normalizedToken
        guard !token.isEmpty else {
            throw TailnetImportError.missingToken
        }
        guard let url = devicesURL(tailnet: request.normalizedTailnet) else {
            throw TailnetImportError.invalidTailnet
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.timeoutInterval = timeout
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.setValue(basicAuthorizationHeader(token: token), forHTTPHeaderField: "Authorization")

        let activeSession: URLSession
        if let session {
            activeSession = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = timeout
            configuration.timeoutIntervalForResource = max(timeout, 15)
            configuration.waitsForConnectivity = false
            activeSession = URLSession(configuration: configuration)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await activeSession.data(for: urlRequest)
        } catch let error as URLError {
            throw TailnetImportError.transport(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TailnetImportError.malformedResponse
        }
        guard httpResponse.statusCode == 200 else {
            throw TailnetImportError.httpStatus(httpResponse.statusCode, errorMessage(from: data))
        }

        let decoder = JSONDecoder()
        if let wrapped = try? decoder.decode(WrappedDevicesResponse.self, from: data) {
            return wrapped.devices
        }
        if let devices = try? decoder.decode([TailnetDevice].self, from: data) {
            return devices
        }
        throw TailnetImportError.malformedResponse
    }

    func devicesURL(tailnet: String) -> URL? {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        let pathBase = components?.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        guard let encodedTailnet = tailnet.addingPercentEncoding(withAllowedCharacters: .termexURLPathComponent),
              !encodedTailnet.isEmpty
        else {
            return nil
        }
        // Already encoded: `path` would encode the percent signs once more.
        components?.percentEncodedPath = "/\(pathBase)/tailnet/\(encodedTailnet)/devices"
        components?.queryItems = [URLQueryItem(name: "fields", value: "default")]
        return components?.url
    }

    private func basicAuthorizationHeader(token: String) -> String {
        let encoded = Data("\(token):".utf8).base64EncodedString()
        return "Basic \(encoded)"
    }

    private func errorMessage(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if let decoded = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
            return decoded.message?.nilIfBlank ?? decoded.error?.nilIfBlank
        }
        return String(data: data.prefix(512), encoding: .utf8)?.nilIfBlank
    }
}

struct TailnetCredentialStore {
    private static let tailnetDefaultsKey = "termex.tailnet.defaultTailnet"
    private static let tokenKeychainID = "termex.tailnet.apiToken"

    var defaults: UserDefaults
    var secureStore: SecureStoreAdapter

    init(
        defaults: UserDefaults = .standard,
        secureStore: SecureStoreAdapter = .live
    ) {
        self.defaults = defaults
        self.secureStore = secureStore
    }

    func loadTailnet() -> String {
        defaults.string(forKey: Self.tailnetDefaultsKey)?.nilIfBlank ?? "-"
    }

    func loadToken() -> String {
        guard let data = secureStore.read(Self.tokenKeychainID),
              let token = String(data: data, encoding: .utf8)?.nilIfBlank
        else {
            return ""
        }
        return token
    }

    /// The name follows only when the token has changed, so that a saved token is never shown with the name of
    /// another tailnet.
    func save(tailnet: String, apiToken: String, rememberToken: Bool) throws {
        if rememberToken {
            try secureStore.save(Self.tokenKeychainID, Data(apiToken.utf8))
        } else {
            secureStore.delete(Self.tokenKeychainID)
            guard secureStore.presenceStatus(Self.tokenKeychainID) == .missing else {
                throw TailnetImportError.savedTokenNotDeleted
            }
        }
        defaults.set(TailnetImportRequest(tailnet: tailnet, apiToken: apiToken).normalizedTailnet, forKey: Self.tailnetDefaultsKey)
    }

}

struct TailnetServerImportCandidate: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var detail: String
    var isDuplicate: Bool
    /// Display name of the saved profile this device matches, when it is already saved.
    var savedName: String?
}

enum TailnetServerImportPlanner {
    static func candidates(
        from devices: [TailnetDevice],
        username: String,
        existingServers: [ServerProfile]
    ) -> [TailnetServerImportCandidate] {
        let normalizedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedUser.isEmpty else { return [] }
        return devices.compactMap {
            candidate(from: $0, username: normalizedUser, existingServers: existingServers)
        }
    }

    static func candidate(
        from device: TailnetDevice,
        username: String,
        existingServers: [ServerProfile]
    ) -> TailnetServerImportCandidate? {
        let normalizedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedUser.isEmpty,
              device.canImportForSSH,
              let host = device.preferredSSHHost?.nilIfBlank
        else {
            return nil
        }

        // Tailnet keeps its existing rule: host and user without case, port 22.
        let saved = SavedServerMatcher.savedServer(
            host: host, port: 22, user: normalizedUser, caseSensitiveUser: false, in: existingServers
        )
        let detailParts = [
            device.os?.nilIfBlank,
            device.user?.nilIfBlank,
            device.addresses.first
        ].compactMap { $0 }
        return TailnetServerImportCandidate(
            id: device.stableID,
            name: device.displayName,
            hostname: host,
            port: 22,
            username: normalizedUser,
            detail: detailParts.joined(separator: " · "),
            isDuplicate: saved != nil,
            savedName: saved?.displayName
        )
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private extension CharacterSet {
    static var termexURLPathComponent: CharacterSet {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#[]@!$&'()*+,;=")
        return allowed
    }
}
