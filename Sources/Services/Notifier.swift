import Foundation
import UserNotifications

/// macOS notifications. Permission is requested only when the person turns notifications on, never at launch;
/// without it, posting does nothing.
enum Notifier {
    /// Notification and hot key APIs need a real app bundle; tests and `swift run` don't have one.
    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    static let callCategory = "call"
    static let endingCategory = "ending"
    static let recordAction = "record"
    static let keepAction = "keep"

    @discardableResult
    static func requestPermission() async -> Bool {
        guard available else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
    /// The buttons on call notifications: Record on a call that started, Keep Recording on one that ended.
    static func registerCategories() {
        guard available else { return }
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: callCategory, actions: [UNNotificationAction(identifier: recordAction, title: "Record", options: [])], intentIdentifiers: []),
            UNNotificationCategory(identifier: endingCategory, actions: [UNNotificationAction(identifier: keepAction, title: "Keep Recording", options: [])], intentIdentifiers: [])
        ])
    }

    static func post(id: String, title: String, body: String, info: [String: String], category: String? = nil) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = info
        if let category { content.categoryIdentifier = category }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
    static func remove(_ id: String) {
        guard available else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}
