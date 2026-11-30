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
            alerts.allSatisfy(\.reason.isWaiting)
                ? "\(alerts.count) sessions attendent ta réponse" : "\(alerts.count) sessions ont changé"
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
        case .permission: "Claude demande une autorisation"
        case .question: "Claude te pose une question"
        case .plan: "Claude propose un plan"
        case .reply: "Claude attend ta réponse"
        case .completed: "Session terminée"
        case .failed: "Session en échec"
        }
    }
}
