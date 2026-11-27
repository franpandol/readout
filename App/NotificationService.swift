import Foundation
import os
import UserNotifications
import CloudflareKit

/// Posts alerts as macOS notifications. The alert logic itself lives (and is tested) in CloudflareKit.
final class NotificationService: NSObject, Notifier, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            Log.alerts.info("notification authorization granted: \(granted, privacy: .public)")
            return granted
        } catch {
            Log.alerts.error("notification authorization failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func post(_ alert: Alert) async {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.threadIdentifier = "cloudflare-status"
        if alert.severity != .info { content.sound = .default }
        // Same key replaces an earlier notification for the same problem.
        let request = UNNotificationRequest(identifier: alert.key, content: content, trigger: nil)
        do {
            try await center.add(request)
        } catch {
            Log.alerts.error("could not post notification \(alert.key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    // Accessory apps are always "foreground": still show banners.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
