import Foundation

struct ConnectionReportRecorder {
    private(set) var report: ConnectionReport

    init(report: ConnectionReport) {
        self.report = report
    }

    mutating func markConnected() {
        report.lastStatus = "Connected"
        report.lastError = nil
    }

    mutating func markFailed(summary: String) {
        report.lastStatus = "Failed"
        report.lastError = summary
    }

    mutating func markPreparing(authSummary: String? = nil) {
        report.lastStatus = "Preparing connection"
        if let authSummary {
            report.authSummary = authSummary
        }
        report.lastError = nil
    }
}

