import AppKit
import FeatureCore
import Kit
import Notifications
import Observation
import UserNotifications

/// Sends the notifications of the sessions of the store of the app: the dispatcher decides from the
/// changes, the settings and the session the user sees, and the notifier shows. A click opens the
/// link of its session in this app, which brings the window to the front on it. AppServices owns
/// the one of the app.
@MainActor
final class NotificationController {
    private let center: UNUserNotificationCenter
    private let notifier: UserNotificationNotifier
    private let dispatcher: NotificationDispatcher
    private let store: Store
    private let navigation: Navigation

    init(store: Store, navigation: Navigation, settings: SettingsModel) {
        self.store = store
        self.navigation = navigation
        let center = UNUserNotificationCenter.current()
        self.center = center
        let notifier = UserNotificationNotifier(center: center) { sessionID in
            guard let link = SessionLink.url(for: sessionID) else { return }
            // This app, never another that would claim the scheme.
            NSWorkspace.shared.open(
                [link], withApplicationAt: Bundle.main.bundleURL,
                configuration: NSWorkspace.OpenConfiguration())
        }
        self.notifier = notifier
        dispatcher = NotificationDispatcher(
            context: {
                NotificationContext(
                    visibleSessionIDs: navigation.seenSessionIDs, settings: settings.settings.sessions,
                    tasks: store.tasks.waiting)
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
        center.delegate = notifier
    }

    /// Follows the changes of the sessions, and withdraws the notifications of each session the user
    /// comes to see, until the task running it is cancelled.
    func run() async {
        let changes = store.sessionChanges()
        let navigation = navigation
        let notifier = notifier
        async let notifying: Void = dispatcher.run(changes)
        async let following: Void = followTasks()
        for await sessionIDs in Observations({ navigation.seenSessionIDs }) {
            notifier.withdraw(sessions: sessionIDs)
        }
        await notifying
        await following
    }

    /// Has the ends of turns held for a task looked at again as the tasks that wait change.
    private func followTasks() async {
        let tasks = store.tasks
        for await _ in Observations({ tasks.waiting }) { dispatcher.tasksChanged() }
    }
}

extension SessionFocus {
    /// The sessions the user sees: those the window shows, while the window is in front.
    var seenSessionIDs: Set<String> {
        isWindowActive ? Set(shownSessionIDs) : []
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
