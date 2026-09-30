import Foundation

/// StoreKit identities and access rules shared by purchase, restore and cache reads.
enum TermexPurchaseCatalog {
    // Existing approved non-consumable; previous owners keep access.
    static let fullAccessProductID = "06"
    static let trialProductID = "com.magrathean.TermexApp.trial7days"
    static let legacySubscriptionProductIDs: Set<String> = ["03", "04"]
    static let trialDuration: TimeInterval = 7 * 24 * 60 * 60
}

enum PurchaseEntitlement: Equatable, Codable, Sendable {
    case unlocked
    case active(renewalDate: Date?)
    case trial(endDate: Date)
    case inactive

    var isTrial: Bool {
        if case .trial = self { return true }
        return false
    }

    var expirationDate: Date? {
        switch self {
        case .active(let date): return date
        case .trial(let date): return date
        case .unlocked, .inactive: return nil
        }
    }

    func hasAccess(at date: Date) -> Bool {
        switch self {
        case .unlocked: return true
        case .active(let expiration): return expiration.map { $0 > date } ?? false
        case .trial(let expiration): return expiration > date
        case .inactive: return false
        }
    }

    static func resolve(
        productID: String,
        originalPurchaseDate: Date,
        expirationDate: Date?,
        isRevoked: Bool,
        isUpgraded: Bool = false,
        isIntroductoryOffer: Bool = false,
        now: Date
    ) -> Self {
        guard !isRevoked, !isUpgraded else { return .inactive }
        if productID == TermexPurchaseCatalog.fullAccessProductID { return .unlocked }
        if productID == TermexPurchaseCatalog.trialProductID {
            let endDate = originalPurchaseDate.addingTimeInterval(TermexPurchaseCatalog.trialDuration)
            return endDate > now ? .trial(endDate: endDate) : .inactive
        }
        guard TermexPurchaseCatalog.legacySubscriptionProductIDs.contains(productID),
              let expirationDate, expirationDate > now else { return .inactive }
        return isIntroductoryOffer ? .trial(endDate: expirationDate) : .active(renewalDate: expirationDate)
    }

    /// Permanent unlock wins over a subscription, which wins over a trial.
    func preferred(over other: Self) -> Self {
        switch (self, other) {
        case (.unlocked, _): return self
        case (_, .unlocked): return other
        case (.active, .trial), (.active, .inactive): return self
        case (.trial, .active), (.inactive, .active): return other
        case (.active(let lhs), .active(let rhs)):
            return (lhs ?? .distantPast) >= (rhs ?? .distantPast) ? self : other
        case (.trial(let lhs), .trial(let rhs)): return lhs >= rhs ? self : other
        case (.trial, .inactive): return self
        default: return other
        }
    }
}
