import Foundation
import UserNotifications

/// NotificationCenterClient is the part of UNUserNotificationCenter the notifier uses, so that the
/// tests replace it: the real center needs a signed app bundle. The notifier calls it from the main
/// actor.
@MainActor
public protocol NotificationCenterClient: AnyObject {
    /// Whether the user allowed the notifications of the app.
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
    func removeDeliveredNotifications(withIdentifiers identifiers: [String])
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
}

extension UNUserNotificationCenter: NotificationCenterClient {
    public func authorizationStatus() async -> UNAuthorizationStatus {
        await notificationSettings().authorizationStatus
    }
}

/// UserNotificationNotifier shows the notifications through the notification center of macOS. It
/// asks the user for the authorization the first time it has something to show, rather than at
/// launch, so the request comes with a reason. A click on a notification, or on its Ouvrir action,
/// opens the app on the session it tells.
///
/// The notifications go out one at a time, in the order posted: those posted while the user answers
/// the authorization wait for the answer. A notification whose sessions were withdrawn after it was
/// posted never shows.
@MainActor
public final class UserNotificationNotifier: NSObject, Notifier {
    /// The identifier of the action that opens the session.
    nonisolated static let openAction = "open"
    /// The key of the session in the user info of a notification.
    nonisolated static let sessionKey = "sessionID"

    private struct Queued {
        let notification: UserNotification
        /// The clock when it was posted.
        let postedAt: Int
    }

    private let center: any NotificationCenterClient
    private let open: @MainActor (String?) -> Void
    /// Whether the authorization was asked during this run: the user answers it once.
    private var askedAuthorization = false
    private var queue: [Queued] = []
    private var sending: Task<Void, Never>?
    /// Counts the posts and withdrawals, to tell which came first.
    private var clock = 0
    /// The clock of the last withdrawal of each session.
    private var withdrawnAt: [String: Int] = [:]
    /// The sessions each notification added tells, by identifier.
    private var shown: [String: Set<String>] = [:]

    /// Creates a notifier showing through center; open receives the session a click opens, nil to
    /// open the app.
    public init(center: any NotificationCenterClient, open: @escaping @MainActor (String?) -> Void) {
        self.center = center
        self.open = open
        super.init()
        center.setNotificationCategories(Self.categories)
    }

    /// The categories of the notifications, each with the action that opens the session.
    static var categories: Set<UNNotificationCategory> {
        Set(
            UserNotification.Category.allCases.map { category in
                UNNotificationCategory(
                    identifier: category.rawValue,
                    actions: [
                        UNNotificationAction(
                            identifier: openAction, title: String(localized: "Open", bundle: #bundle),
                            options: [.foreground])
                    ],
                    intentIdentifiers: [])
            })
    }

    public func post(_ notification: UserNotification) {
        clock += 1
        queue.append(Queued(notification: notification, postedAt: clock))
        guard sending == nil else { return }
        sending = Task { await self.send() }
    }

    public func withdraw(sessions sessionIDs: Set<String>) {
        guard !sessionIDs.isEmpty else { return }
        clock += 1
        for sessionID in sessionIDs { withdrawnAt[sessionID] = clock }
        // A notification of one session goes by its id, maybe from an earlier run; a summary goes
        // with any session it tells.
        let covering = shown.filter { !$0.value.isDisjoint(with: sessionIDs) }.map(\.key)
        for identifier in covering { shown[identifier] = nil }
        let identifiers = sessionIDs.union(covering).sorted()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    /// Returns once every notification posted so far went out or was dropped.
    func idle() async {
        while let sending { await sending.value }
    }

    /// Opens what a notification answered with action tells, unless the user dismissed it.
    func handle(action: String, sessionID: String?) {
        guard action == Self.openAction || action == UNNotificationDefaultActionIdentifier else { return }
        open(sessionID)
    }

    private func send() async {
        while !queue.isEmpty {
            let next = queue.removeFirst()
            guard await isAuthorized(), isCurrent(next) else { continue }
            let notification = next.notification
            try? await center.add(request(for: notification))
            if isCurrent(next) {
                shown[notification.identifier] = notification.sessionIDs
            } else {
                // Withdrawn while it was being added: the withdrawal could not see it yet.
                center.removeDeliveredNotifications(withIdentifiers: [notification.identifier])
            }
        }
        sending = nil
    }

    /// Whether none of the sessions of queued was withdrawn since it was posted.
    private func isCurrent(_ queued: Queued) -> Bool {
        queued.notification.sessionIDs.allSatisfy { (withdrawnAt[$0] ?? 0) < queued.postedAt }
    }

    private func request(for notification: UserNotification) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.categoryIdentifier = notification.category.rawValue
        if let sessionID = notification.sessionID {
            content.userInfo = [Self.sessionKey: sessionID]
            content.threadIdentifier = sessionID
        }
        content.sound = notification.sound ? .default : nil
        return UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)
    }

    private func isAuthorized() async -> Bool {
        switch await center.authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined where !askedAuthorization:
            askedAuthorization = true
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default:
            return false
        }
    }
}

extension UserNotificationNotifier: UNUserNotificationCenterDelegate {
    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let sessionID = response.notification.request.content.userInfo[Self.sessionKey] as? String
        await handle(action: action, sessionID: sessionID)
    }

    /// Shows the notifications while the app is in front too: the planner already left out the
    /// session the user sees.
    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
