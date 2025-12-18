import Foundation
import UserNotifications

/// Convenience helper for delivering user-facing notifications
enum NotificationHelper {

    /// Checks if we're running in a test environment
    private static var isRunningTests: Bool {
        // Check for XCTest configuration (Xcode tests)
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return true
        }
        // Check for XCTest bundle loaded (swift test)
        if NSClassFromString("XCTestCase") != nil {
            return true
        }
        // Check for common test environment variables
        if ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil {
            return true
        }
        return false
    }

    /// Shows a one-off notification with the given body
    /// Skips when running under XCTest to avoid dialog prompts in CI
    static func showNotification(title: String = "ContextScribe", body: String, userInfo: [AnyHashable: Any]? = nil) {
        guard !isRunningTests else {
            return
        }

        Task {
            let center = UNUserNotificationCenter.current()
            guard await requestAuthorizationIfNeeded(center: center) else {
                return
            }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            if let info = userInfo {
                content.userInfo = info
            }
            content.sound = .default

            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )

            do {
                try await center.add(request)
            } catch {
                NSLog("Failed to show notification: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Private

    private static func requestAuthorizationIfNeeded(center: UNUserNotificationCenter) async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                NSLog("Notification authorization failed: \(error.localizedDescription)")
                return false
            }
        default:
            return false
        }
    }
}
