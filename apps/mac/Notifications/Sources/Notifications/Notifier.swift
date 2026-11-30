import Foundation

/// UserNotification is a notification the app sends.
public struct UserNotification: Sendable, Equatable {
    /// Category is what the notification tells, which decides its actions.
    public enum Category: String, Sendable, CaseIterable {
        /// A session waits for the user.
        case waiting = "session.waiting"
        /// A session completed or failed.
        case ended = "session.ended"
    }

    /// The identifier: a new notification replaces the one of the same identifier.
    public let identifier: String
    public let title: String
    public let body: String
    public let category: Category
    /// The session a click opens; nil opens the app.
    public let sessionID: String?
    /// The sessions the notification tells: withdrawing any of them withdraws it.
    public let sessionIDs: Set<String>
    public let sound: Bool

    public init(
        identifier: String, title: String, body: String, category: Category, sessionID: String?,
        sessionIDs: Set<String>, sound: Bool
    ) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.category = category
        self.sessionID = sessionID
        self.sessionIDs = sessionIDs
        self.sound = sound
    }
}

/// A Notifier shows the notifications of the app to the user.
@MainActor
public protocol Notifier: AnyObject {
    /// Shows notification, once the user allowed the app to, unless its sessions are withdrawn
    /// first.
    func post(_ notification: UserNotification)
    /// Removes the notifications that tell any of these sessions, shown or about to be.
    func withdraw(sessions sessionIDs: Set<String>)
}
