import UserNotifications

/// Local-only notifications for transfer lifecycle events. Nothing leaves the
/// device — consistent with the no-external-telemetry invariant. Provisional
/// authorization keeps delivery quiet and avoids a permission dialog.
enum TransferNotifier {
    static func notifyBackgroundRetry(count: Int) {
        post(
            identifier: "transfer.backgroundRetry",
            title: "Transfers resuming",
            body: count == 1
                ? "1 paused transfer is resuming."
                : "\(count) paused transfers are resuming."
        )
    }

    static func notifyTransfersPaused(count: Int) {
        post(
            identifier: "transfer.paused",
            title: "Transfers paused",
            body: count == 1
                ? "1 transfer was paused in the background. Reopen Termex to resume."
                : "\(count) transfers were paused in the background. Reopen Termex to resume."
        )
    }

    static func notifyTransferFinished(fileName: String, succeeded: Bool) {
        post(
            identifier: "transfer.finished.\(fileName)",
            title: succeeded ? "Transfer complete" : "Transfer failed",
            body: fileName
        )
    }

    private static func post(identifier: String, title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .provisional]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }
}
