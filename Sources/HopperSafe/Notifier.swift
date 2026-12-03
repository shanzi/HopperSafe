import AppKit
import UserNotifications

/// System notifications (Notification Center) for refresh results, status changes, warnings and new releases.
/// Buttons on a notification come back through `onAction`.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    enum Category: String {
        case refresh = "refresh"
        case change = "change"
        case warning = "warning"
        case warningBlock = "warning-block"     // warning that can offer blocking
        case unblock = "unblock"
        case release = "release"
    }

    enum Action: String {
        case showReport = "show-report"
        case block = "block"
        case snooze = "snooze"
        case unblock = "unblock"
        case install = "install"
        case open = "open"                      // the notification itself was clicked
    }

    /// Called for a click on a notification or one of its buttons, with the notification's category.
    var onAction: ((Action, Category?) -> Void)?

    /// Whether notifications can be shown (the user allowed them in System Settings).
    private(set) var isAuthorized = false

    /// Notifications need a real app bundle; `swift run` and CLI helpers skip them.
    private var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    /// Must run before the app finishes launching (applicationWillFinishLaunching), or macOS may not
    /// ask the delegate how to present notifications while HopperSafe is the active app.
    func attachDelegate() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func setUp() {
        guard isAvailable else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        func act(_ a: Action, _ title: String, _ options: UNNotificationActionOptions = []) -> UNNotificationAction {
            UNNotificationAction(identifier: a.rawValue, title: title, options: options)
        }
        let report = act(.showReport, "Show Report", [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Category.refresh.rawValue, actions: [report], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.change.rawValue, actions: [report], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.warning.rawValue,
                                   actions: [report, act(.snooze, "Snooze 4 Hours")], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.warningBlock.rawValue,
                                   actions: [act(.block, "Block AI Services…", [.foreground]), report,
                                             act(.snooze, "Snooze 4 Hours")], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.unblock.rawValue,
                                   actions: [act(.unblock, "Unblock All…", [.foreground])], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.release.rawValue,
                                   actions: [act(.install, "Install and Relaunch", [.foreground])], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            Task { @MainActor in self.isAuthorized = granted }
        }
        refreshAuthorization()
    }

    /// Re-reads the permission (the user can change it in System Settings at any time).
    func refreshAuthorization() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let ok = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
            Task { @MainActor in self.isAuthorized = ok }
        }
    }

    /// Posts a notification. `id` replaces an earlier one with the same id (e.g. one per release).
    func post(_ category: Category, title: String, body: String, id: String? = nil, sound: Bool = false) {
        guard isAvailable, isAuthorized else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category.rawValue
        if sound { content.sound = .default }
        let request = UNNotificationRequest(identifier: id ?? UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Show banners even though HopperSafe counts as the active app while its menu is in use.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let category = Category(rawValue: response.notification.request.content.categoryIdentifier)
        let id = response.actionIdentifier
        let action: Action? = id == UNNotificationDefaultActionIdentifier ? .open : Action(rawValue: id)
        Task { @MainActor in
            if let action { self.onAction?(action, category) }
            completionHandler()
        }
    }
}
