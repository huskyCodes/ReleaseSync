import Foundation
import Observation
import UserNotifications

/// Notifications from macOS. Permission is asked for when the person turns them on, or the first time there is something to say.
@MainActor
@Observable
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Permission { case unknown, allowed, denied }
    private(set) var permission = Permission.unknown
    /// What a click on a notification, or on one of its buttons, does.
    @ObservationIgnored var act: @MainActor (_ kind: UpdateScheduler.Notice.Kind, _ updateAll: Bool) -> Void = { _, _ in }

    nonisolated static let updateAllAction = "update-all", showAction = "show"
    /// Nil under tests, where nothing may be asked or posted.
    private let center: UNUserNotificationCenter? = isTesting ? nil : .current()

    /// Connects to macOS. Called as the app opens, so a click on a notification that opened the app arrives too.
    func connect() {
        guard let center else { return }
        center.delegate = self
        func button(_ id: String, _ title: String) -> UNNotificationAction { UNNotificationAction(identifier: id, title: title, options: .foreground) }
        center.setNotificationCategories([
            UNNotificationCategory(identifier: UpdateScheduler.Notice.Kind.updates.rawValue, actions: [button(Self.updateAllAction, "Update all"), button(Self.showAction, "Show")], intentIdentifiers: []),
            UNNotificationCategory(identifier: UpdateScheduler.Notice.Kind.selfUpdate.rawValue, actions: [button(Self.showAction, "See what's new")], intentIdentifiers: []),
        ])
        Task { await refresh() }
    }

    /// What macOS says right now (it can be changed in System Settings at any time).
    func refresh() async {
        guard let center else { return }
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: permission = .unknown
        case .denied: permission = .denied
        default: permission = .allowed
        }
    }

    @discardableResult
    func ask() async -> Bool {
        guard let center else { return false }
        let ok = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        await refresh()
        return ok
    }

    func post(_ notice: UpdateScheduler.Notice) async {
        guard let center, await ask() else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title; content.body = notice.body; content.categoryIdentifier = notice.kind.rawValue
        // the same identifier each time: a newer round replaces the older one in Notification Centre instead of piling up
        try? await center.add(UNNotificationRequest(identifier: notice.kind.rawValue, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier, let kind = UpdateScheduler.Notice.Kind(rawValue: response.notification.request.content.categoryIdentifier) else { return }
        let updateAll = response.actionIdentifier == Self.updateAllAction
        await MainActor.run { act(kind, updateAll) }
    }
}

/// The app is only the host of the unit tests: no window, no real library, no Keychain, no notifications.
let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
