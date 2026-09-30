import Foundation

/// Premium capabilities unlocked by Full Access or the seven-day trial. The free tier
/// gets the terminal and a small number of saved hosts so users reach the
/// "works on my real server" moment before paying.
enum PremiumFeature: String, CaseIterable, Sendable {
    case unlimitedServers
    case sftp
    case portForwarding
    case jumpHost
    case snippets
    case iCloudSync

    var title: String {
        switch self {
        case .unlimitedServers: return "Unlimited Servers"
        case .sftp: return "File Transfer (SFTP)"
        case .portForwarding: return "Port Forwarding"
        case .jumpHost: return "Jump Hosts"
        case .snippets: return "Snippets"
        case .iCloudSync: return "iCloud Sync"
        }
    }

    /// Short reason shown when the upgrade sheet is presented for this feature.
    var upgradeReason: String {
        switch self {
        case .unlimitedServers:
            return "You've reached the free limit of \(FreemiumPolicy.freeServerLimit) saved servers. Upgrade to add more."
        case .sftp:
            return "Upload and download files over SFTP with Full Access."
        case .portForwarding:
            return "Local, remote, and dynamic port forwarding are part of Full Access."
        case .jumpHost:
            return "Connect through jump hosts with Full Access."
        case .snippets:
            return "Save and run command snippets with Full Access."
        case .iCloudSync:
            return "Sync your servers across devices with Full Access."
        }
    }
}

/// Pure entitlement rules — kept free of `SubscriptionManager` and the DEBUG
/// override so the freemium logic is deterministically testable.
enum FreemiumPolicy {
    /// Saved servers allowed on the free tier.
    static let freeServerLimit = 2

    static func isEntitled(to feature: PremiumFeature, isPro: Bool) -> Bool {
        isPro
    }

    /// Whether another server may be saved given the current count.
    static func canAddServer(isPro: Bool, currentServerCount: Int) -> Bool {
        isPro || currentServerCount < freeServerLimit
    }
}
