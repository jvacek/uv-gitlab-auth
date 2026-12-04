import UserNotifications

public enum Notifier {
    static func requestPermission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            log.error("Notification permission failed: \(error, privacy: .public)")
            return false
        }
    }

    /// Whether `requestPermission` will show macOS's prompt rather than answer straight away.
    static func willAsk() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined
    }

    public static func post(_ body: String) async {
        let content = UNMutableNotificationContent()
        content.title = "uv GitLab Auth"
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            log.error("Notification failed: \(error, privacy: .public)")
        }
    }
}
