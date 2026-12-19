import UserNotifications

/// Local-only notification for transfers resuming in the background. It is the
/// only notice the engine raises: there are no completion or failure notices. Nothing leaves the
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
