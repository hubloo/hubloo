import AppKit
import FeatureCore
import Kit
import Notifications
import Observation
import UserNotifications

/// Sends the notifications of the sessions of the store of the app: the dispatcher decides from the
/// changes, the settings and the session the user sees, and the notifier shows. A click opens the
/// link of its session in this app, which brings the window to the front on it.
@MainActor
final class NotificationController {
    private let notifier: UserNotificationNotifier
    private let dispatcher: NotificationDispatcher
    private let store: Store
    private let navigation: Navigation

    init(services: AppServices) {
        store = services.store
        navigation = services.navigation
        let notifier = UserNotificationNotifier(center: UNUserNotificationCenter.current()) { sessionID in
            // This app, never another that would claim the scheme.
            NSWorkspace.shared.open(
                [SessionLink.url(for: sessionID)], withApplicationAt: Bundle.main.bundleURL,
                configuration: NSWorkspace.OpenConfiguration())
        }
        self.notifier = notifier
        let navigation = navigation
        let settings = services.settings
        dispatcher = NotificationDispatcher(
            context: {
                NotificationContext(visibleSessionID: navigation.visibleSessionID, settings: settings.settings.sessions)
            },
            output: { output in
                switch output {
                case .post(let notification):
                    notifier.post(UserNotification(notification))
                case .withdraw(let sessionIDs):
                    notifier.withdraw(sessions: sessionIDs)
                }
            })
    }

    /// Becomes the delegate of the notification center.
    func install() {
        UNUserNotificationCenter.current().delegate = notifier
    }

    /// Follows the changes of the sessions, and withdraws the notifications of each session the user
    /// comes to see, until the task running it is cancelled.
    func run() async {
        let changes = store.sessionChanges()
        let navigation = navigation
        let notifier = notifier
        async let notifying: Void = dispatcher.run(changes)
        for await sessionID in Observations({ navigation.visibleSessionID }) {
            if let sessionID { notifier.withdraw(sessions: [sessionID]) }
        }
        await notifying
    }
}

extension SessionFocus {
    /// The session the user sees: the one open in the window, while the window is in front.
    var visibleSessionID: String? {
        isWindowActive ? selectedSessionID : nil
    }
}

extension AppServices {
    /// Opens the session a hubloo:// link names, when the store holds it; any other link only
    /// brings the window to the front.
    func open(_ url: URL) {
        guard let sessionID = SessionLink.sessionID(from: url, isKnown: { store.session($0) != nil }) else { return }
        navigation.open(sessionID)
    }
}

extension UserNotification {
    /// The notification that shows planned.
    init(_ planned: PlannedNotification) {
        let sessionIDs: Set<String> =
            switch planned {
            case .session(let alert, _): [alert.sessionID]
            case .summary(let alerts, _): Set(alerts.map(\.sessionID))
            }
        self.init(
            identifier: planned.sessionID ?? "summary", title: planned.title, body: planned.body,
            category: planned.isWaiting ? .waiting : .ended, sessionID: planned.sessionID, sessionIDs: sessionIDs,
            sound: planned.sound)
    }
}
