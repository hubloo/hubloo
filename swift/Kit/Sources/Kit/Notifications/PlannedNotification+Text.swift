import Foundation

/// The text of the notifications. It names the session and why it calls for the user, and nothing
/// of the conversation: a notification shows on a locked screen, and a prompt, an answer or a
/// command may hold a secret.
extension PlannedNotification {
    /// The title of the notification.
    public var title: String {
        switch self {
        case .session(let alert, _):
            alert.reason.title
        case .summary(let alerts, _):
            if alerts.allSatisfy(\.reason.isWaiting) {
                String(localized: "\(alerts.count) sessions are waiting for you", bundle: #bundle)
            } else {
                String(localized: "\(alerts.count) sessions changed", bundle: #bundle)
            }
        }
    }

    /// The body of the notification: the session, or the sessions, it tells.
    public var body: String {
        switch self {
        case .session(let alert, _):
            alert.name
        case .summary(let alerts, _):
            alerts.map(\.name).filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
}

extension SessionAlert {
    /// The name of the session: its title, or its folder until the agent names it.
    var name: String {
        title.isEmpty ? folder : title
    }
}

extension NotificationReason {
    var title: String {
        switch self {
        case .permission: String(localized: "Claude is asking for permission", bundle: #bundle)
        case .question: String(localized: "Claude has a question for you", bundle: #bundle)
        case .plan: String(localized: "Claude is proposing a plan", bundle: #bundle)
        case .reply: String(localized: "Claude is waiting for your reply", bundle: #bundle)
        case .review: String(localized: "A task is ready for you to review", bundle: #bundle)
        case .completed: String(localized: "Session finished", bundle: #bundle)
        case .failed: String(localized: "Session failed", bundle: #bundle)
        }
    }
}
