import ActivityKit
import Foundation

struct TermexLiveActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var summary: String
        var activeSessions: Int
        var runningTransfers: Int
        var latestRenderHealth: String?
        var activeServerName: String?
        var transferFileName: String?
        var transferBytesTransferred: Int64?
        var transferBytesTotal: Int64?
        var transferDirection: String?
    }

    var title: String
}
