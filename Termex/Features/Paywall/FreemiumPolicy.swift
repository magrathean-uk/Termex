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

/// Whether the free-tier server limit applies right now (D29). An entitlement that is unknown or
/// still loading never refuses (fail open); only a settled non-Pro state enforces the limit.
enum ServerLimitAccess: Equatable, Sendable {
    /// Pro, trial or demo: no limit.
    case unlimited
    /// StoreKit has not finished its first entitlement refresh: do not refuse.
    case pendingEntitlement
    /// Settled non-Pro: the free limit applies.
    case freeTier

    init(isPro: Bool, entitlementSettled: Bool) {
        if isPro {
            self = .unlimited
        } else {
            self = entitlementSettled ? .freeTier : .pendingEntitlement
        }
    }

    var enforcesLimit: Bool { self == .freeTier }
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
        remainingServerSlots(isPro: isPro, currentServerCount: currentServerCount) >= 1
    }

    /// Servers that may still be saved (`Int.max` for Pro).
    static func remainingServerSlots(isPro: Bool, currentServerCount: Int) -> Int {
        isPro ? Int.max : max(0, freeServerLimit - currentServerCount)
    }
}

extension PaywallPresenter {
    /// The paywall sheet is hosted by the app shell, so it cannot appear over a sheet that is
    /// still up. Call this right after dismissing the sheet that was refused.
    func requestUpgradeAfterSheetDismissal(for feature: PremiumFeature) {
        Task { @MainActor [self] in
            try? await Task.sleep(for: .milliseconds(450))
            // The user may have upgraded in the meantime.
            guard !SubscriptionManager.shared.isEntitled(to: feature) else { return }
            requestUpgrade(for: feature)
        }
    }
}
