import Foundation
import UserNotifications

/// Local notifications: success (with a thumbnail when there is one), failure, and "tap to finish in SaveIt".
/// Used by both the app and the share extension (notification permission is granted to the app and covers both).
enum Notifier {
    static let failedCategory = "SAVEIT_FAILED"
    static let retryAction = "SAVEIT_RETRY"
    /// userInfo key that holds a link the app should (re)start when the notification is tapped.
    static let retryURLKey = "retryURL"

    /// Asks once; later calls just report the current answer.
    @discardableResult
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        default:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    /// Registers the "Retry" action. Call from the app at launch.
    static func registerCategories() {
        let retry = UNNotificationAction(identifier: retryAction, title: "Retry", options: [])
        let category = UNNotificationCategory(identifier: failedCategory, actions: [retry], intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    static func saved(title: String, body: String, thumbnail: Data?, id: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = "saveit.saved"
        if let thumbnail, let attachment = attachment(for: thumbnail) { content.attachments = [attachment] }
        await post(content, id: id)
    }

    static func failed(link: URL, message: String, id: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Couldn't save from \(link.host ?? "link")"
        content.body = message
        content.sound = .default
        content.threadIdentifier = "saveit.failed"
        content.categoryIdentifier = failedCategory
        content.userInfo = [retryURLKey: link.absoluteString]
        await post(content, id: id)
    }

    /// The share extension ran out of background time: tapping this opens SaveIt, which finishes the download.
    static func needsApp(link: URL, id: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Tap to finish saving"
        content.body = "iOS stopped the share sheet before this finished. SaveIt will finish it in the background."
        content.sound = .default
        content.threadIdentifier = "saveit.failed"
        content.userInfo = [retryURLKey: link.absoluteString]
        await post(content, id: id)
    }

    private static func post(_ content: UNMutableNotificationContent, id: String) async {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    private static func attachment(for jpeg: Data) -> UNNotificationAttachment? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("thumb-\(UUID().uuidString).jpg")
        guard (try? jpeg.write(to: url)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "thumb", url: url, options: nil)
    }
}
