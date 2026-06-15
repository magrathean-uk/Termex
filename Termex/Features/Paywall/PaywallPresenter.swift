import Foundation
import Observation

/// Lets any view request the upgrade sheet for a specific gated feature. The
/// app shell observes `requestedFeature` and presents the paywall. Keeps the
/// freemium gates decoupled from where the paywall is hosted.
@MainActor
@Observable
final class PaywallPresenter {
    static let shared = PaywallPresenter()

    var requestedFeature: PremiumFeature?

    private init() {}

    func requestUpgrade(for feature: PremiumFeature) {
        requestedFeature = feature
    }

    func clear() {
        requestedFeature = nil
    }
}
