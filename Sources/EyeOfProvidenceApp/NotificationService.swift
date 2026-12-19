import EyeOfProvidenceCore
import Foundation
import UserNotifications

/// Thin wrapper around UserNotifications. When the app is not running from a
/// signed `.app` bundle, or the user declined notifications, `canDeliver` is
/// false and the model shows the in-app banner + amber menu bar dot instead.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    private(set) var authorizationStatus: UNAuthorizationStatus = .denied
    /// Invoked on the main actor when the user clicks a delivered notification.
    var onTap: (@MainActor () -> Void)?

    private var configured = false

    private override init() {
        super.init()
    }

    var canDeliver: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    /// Registers the delegate and requests authorization once. Safe to call
    /// repeatedly. No-ops (stays denied → fallback path) when not bundled.
    func configure() async {
        guard !configured else { return }
        configured = true

        // UNUserNotificationCenter requires a real app bundle; the bare SwiftPM
        // binary (used for off-screen previews) must not touch it.
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app",
              Bundle.main.bundleIdentifier != nil
        else {
            authorizationStatus = .denied
            return
        }

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            authorizationStatus = .denied
            return
        }
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    /// Attempts to deliver a system notification. Returns false when not
    /// authorized or adding fails, so the caller can fall back to the banner.
    func deliver(_ alert: AlertNotification) async -> Bool {
        guard canDeliver else { return false }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.userInfo = ["rule": alert.rule.rawValue]
        let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    // Show the banner + sound even if the popover is open when an alert fires.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run {
            self.onTap?()
        }
    }
}
