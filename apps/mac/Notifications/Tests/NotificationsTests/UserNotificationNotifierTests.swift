import Foundation
import Testing
import UserNotifications

@testable import Notifications

/// A notification center that records what the notifier asks of it. Its authorization prompt
/// stays open until answer(_:) when holdsPrompt is set.
@MainActor final class FakeCenter: NotificationCenterClient {
    var status: UNAuthorizationStatus
    var grants: Bool
    var holdsPrompt = false
    var authorizationRequests = 0
    var requests: [UNNotificationRequest] = []
    var categories: Set<UNNotificationCategory> = []
    var removed: [[String]] = []
    /// Runs while a request is being added, before it is.
    var whileAdding: (@MainActor () -> Void)?
    private var prompt: CheckedContinuation<Bool, Never>?

    init(status: UNAuthorizationStatus = .notDetermined, grants: Bool = true) {
        self.status = status
        self.grants = grants
    }

    var identifiers: [String] { requests.map(\.identifier) }
    var promptIsOpen: Bool { prompt != nil }

    func authorizationStatus() async -> UNAuthorizationStatus {
        status
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        authorizationRequests += 1
        let granted = holdsPrompt ? await withCheckedContinuation { prompt = $0 } : grants
        status = granted ? .authorized : .denied
        return granted
    }

    /// Answers the open prompt.
    func answer(_ granted: Bool) {
        prompt?.resume(returning: granted)
        prompt = nil
    }

    func add(_ request: UNNotificationRequest) async throws {
        whileAdding?()
        requests.append(request)
    }

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        self.categories = categories
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        removed.append(identifiers)
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        removed.append(identifiers)
    }
}

func notification(
    _ identifier: String, sessions: Set<String>? = nil, category: UserNotification.Category = .waiting,
    sound: Bool = true
) -> UserNotification {
    let sessionIDs = sessions ?? [identifier]
    return UserNotification(
        identifier: identifier, title: "Claude attend ta réponse", body: "Fix the login", category: category,
        sessionID: sessionIDs.count == 1 ? sessionIDs.first : nil, sessionIDs: sessionIDs, sound: sound)
}

@MainActor @Suite struct UserNotificationNotifierTests {
    @Test func asksTheAuthorizationTheFirstTimeItShowsSomething() async {
        let center = FakeCenter()
        let notifier = UserNotificationNotifier(center: center) { _ in }
        #expect(center.authorizationRequests == 0)

        notifier.post(notification("ses_1"))
        notifier.post(notification("ses_2"))
        await notifier.idle()

        #expect(center.authorizationRequests == 1)
        #expect(center.identifiers == ["ses_1", "ses_2"])
    }

    @Test func holdsWhatIsPostedWhileThePromptIsOpen() async {
        let center = FakeCenter()
        center.holdsPrompt = true
        let notifier = UserNotificationNotifier(center: center) { _ in }

        notifier.post(notification("ses_1"))
        await eventually("the prompt") { center.promptIsOpen }
        notifier.post(notification("ses_2"))
        notifier.post(notification("ses_3"))
        notifier.withdraw(sessions: ["ses_3"])
        center.answer(true)
        await notifier.idle()

        #expect(center.authorizationRequests == 1)
        #expect(center.identifiers == ["ses_1", "ses_2"])
    }

    @Test func showsNothingTheUserRefused() async {
        let center = FakeCenter(grants: false)
        let notifier = UserNotificationNotifier(center: center) { _ in }

        notifier.post(notification("ses_1"))
        notifier.post(notification("ses_1"))
        await notifier.idle()

        #expect(center.authorizationRequests == 1)
        #expect(center.requests.isEmpty)
    }

    @Test func showsAgainASessionPostedAfterItsWithdrawal() async {
        let center = FakeCenter(status: .authorized)
        let notifier = UserNotificationNotifier(center: center) { _ in }

        notifier.post(notification("ses_1"))
        notifier.withdraw(sessions: ["ses_1"])
        notifier.post(notification("ses_1", category: .ended))
        await notifier.idle()

        #expect(center.requests.map(\.content.categoryIdentifier) == ["session.ended"])
    }

    @Test func removesANotificationWithdrawnWhileItWasAdded() async {
        let center = FakeCenter(status: .authorized)
        let notifier = UserNotificationNotifier(center: center) { _ in }
        center.whileAdding = { notifier.withdraw(sessions: ["ses_1"]) }

        notifier.post(notification("ses_1"))
        await notifier.idle()

        #expect(center.removed.last == ["ses_1"])
    }

    @Test func writesTheContentOfTheNotification() async throws {
        let center = FakeCenter(status: .authorized)
        let notifier = UserNotificationNotifier(center: center) { _ in }

        notifier.post(notification("ses_1"))
        notifier.post(notification("summary", sessions: ["ses_2", "ses_3"], category: .ended, sound: false))
        await notifier.idle()

        let first = try #require(center.requests.first?.content)
        #expect(first.title == "Claude attend ta réponse")
        #expect(first.body == "Fix the login")
        #expect(first.categoryIdentifier == "session.waiting")
        #expect(first.userInfo["sessionID"] as? String == "ses_1")
        #expect(first.sound != nil)
        #expect(center.requests.first?.trigger == nil)
        let second = try #require(center.requests.last?.content)
        #expect(second.categoryIdentifier == "session.ended")
        #expect(second.userInfo.isEmpty)
        #expect(second.sound == nil)
    }

    @Test func withdrawsTheSummaryOfASessionWithdrawn() async {
        let center = FakeCenter(status: .authorized)
        let notifier = UserNotificationNotifier(center: center) { _ in }
        notifier.post(notification("summary", sessions: ["ses_1", "ses_2", "ses_3", "ses_4"]))
        await notifier.idle()

        notifier.withdraw(sessions: ["ses_5"])
        notifier.withdraw(sessions: ["ses_2"])
        notifier.withdraw(sessions: ["ses_3"])

        #expect(
            center.removed == [
                ["ses_5"], ["ses_5"], ["ses_2", "summary"], ["ses_2", "summary"], ["ses_3"], ["ses_3"],
            ])
    }

    @Test func registersAnOpenActionForEachCategory() {
        let center = FakeCenter()
        _ = UserNotificationNotifier(center: center) { _ in }

        #expect(Set(center.categories.map(\.identifier)) == ["session.waiting", "session.ended"])
        for category in center.categories {
            #expect(category.actions.map(\.title) == ["Ouvrir"])
            #expect(category.actions.first?.options.contains(.foreground) == true)
        }
    }

    @Test func opensTheSessionOfAClick() {
        var opened: [String?] = []
        let notifier = UserNotificationNotifier(center: FakeCenter()) { opened.append($0) }

        notifier.handle(action: UNNotificationDefaultActionIdentifier, sessionID: "ses_1")
        notifier.handle(action: "open", sessionID: nil)
        notifier.handle(action: UNNotificationDismissActionIdentifier, sessionID: "ses_2")

        #expect(opened == ["ses_1", nil])
    }

    @Test func withdrawsNothingForNoSession() {
        let center = FakeCenter()
        let notifier = UserNotificationNotifier(center: center) { _ in }

        notifier.withdraw(sessions: [])

        #expect(center.removed.isEmpty)
    }
}
