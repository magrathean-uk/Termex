import Foundation

#if canImport(ActivityKit)
    import ActivityKit

    struct TermexLiveActivityAttributes: ActivityAttributes {
        struct ContentState: Codable, Hashable {
            var summary: String
            var activeSessions: Int
            var runningTransfers: Int
            var latestRenderHealth: String?
        }

        var title: String
    }
#endif
