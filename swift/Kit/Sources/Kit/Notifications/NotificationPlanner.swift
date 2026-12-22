import Foundation

/// NotificationReason is why a session calls for the user.
public enum NotificationReason: Sendable, Equatable, Hashable {
    /// The agent asks to run a tool.
    case permission
    /// The agent asks a question.
    case question
    /// The agent proposes a plan to approve.
    case plan
    /// The agent ended its turn and waits for the answer of the user.
    case reply
    /// The execution of a task ended, and its work waits for the user to look at it.
    case review
    /// The agent declared the work done.
    case completed
    /// The agent failed and cannot go on.
    case failed

    /// Whether the agent waits for the user, as opposed to having ended.
    public var isWaiting: Bool {
        switch self {
        case .permission, .question, .plan, .reply, .review: true
        case .completed, .failed: false
        }
    }
}

/// SessionAlert is a session to tell the user about, and why.
public struct SessionAlert: Sendable, Equatable {
    public let sessionID: String
    public let machineID: String
    /// The title of the session; empty until the agent names it.
    public let title: String
    /// The name of the folder the session works in, shown while it has no title.
    public let folder: String
    public let reason: NotificationReason

    public init(sessionID: String, machineID: String, title: String, folder: String, reason: NotificationReason) {
        self.sessionID = sessionID
        self.machineID = machineID
        self.title = title
        self.folder = folder
        self.reason = reason
    }
}

/// PlannedNotification is a notification to send.
public enum PlannedNotification: Sendable, Equatable {
    /// One session calls for the user.
    case session(SessionAlert, sound: Bool)
    /// Several sessions called for the user at once: one notification tells them all.
    case summary([SessionAlert], sound: Bool)

    /// The session the notification opens; nil for a summary, which opens the app.
    public var sessionID: String? {
        guard case .session(let alert, _) = self else { return nil }
        return alert.sessionID
    }

    /// Whether the notification plays a sound.
    public var sound: Bool {
        switch self {
        case .session(_, let sound), .summary(_, let sound): sound
        }
    }

    /// Whether every session told waits for the user.
    public var isWaiting: Bool {
        switch self {
        case .session(let alert, _): alert.reason.isWaiting
        case .summary(let alerts, _): alerts.allSatisfy(\.reason.isWaiting)
        }
    }
}

/// NotificationContext is what the planner needs to know of the app when it decides.
public struct NotificationContext: Sendable, Equatable {
    /// The sessions the focused window shows, side by side or alone, which the user sees already.
    public var visibleSessionIDs: Set<String>
    /// Whether to notify when the agent waits for the user.
    public var notifyWhenWaiting: Bool
    /// Whether the end of a session plays a sound.
    public var soundAtEnd: Bool
    /// The tasks that wait for the user.
    public var tasks: WaitingTasks

    public init(
        visibleSessionIDs: Set<String> = [], notifyWhenWaiting: Bool = true, soundAtEnd: Bool = false,
        tasks: WaitingTasks = WaitingTasks()
    ) {
        self.visibleSessionIDs = visibleSessionIDs
        self.notifyWhenWaiting = notifyWhenWaiting
        self.soundAtEnd = soundAtEnd
        self.tasks = tasks
    }

    /// The context of the settings of the user, with the sessions visible and the tasks that wait.
    public init(visibleSessionIDs: Set<String>, settings: SessionDefaults, tasks: WaitingTasks = WaitingTasks()) {
        self.init(
            visibleSessionIDs: visibleSessionIDs, notifyWhenWaiting: settings.notifyWhenWaiting,
            soundAtEnd: settings.soundAtEnd, tasks: tasks)
    }
}

/// NotificationPlanner decides which changes of the sessions deserve a notification. It notifies a
/// session when it starts calling for the user, live only: a reload or a replay catches up on what
/// happened while the app was away, and notifies nothing. Changes are held until flush(_:) so that
/// a burst ends up as one notification per session, or one for all, and a call answered in the
/// meantime as none. Each call is notified once until the agent works again: a session the service
/// restarts goes through interrupted and starting, and calls for the same answer again, and the
/// questions of parallel tool calls may be answered in any order. An agent of the execution of a task
/// ends its turn each time it leaves the hand to another: that end is held until its task waits for
/// the user, and notifies nothing while it does not.
public struct NotificationPlanner: Sendable {
    /// Why a session calls for the user; the request tells two permissions in a row apart.
    struct Call: Hashable, Sendable {
        let reason: NotificationReason
        let requestID: String
    }

    private struct Held: Sendable {
        var alert: SessionAlert
        let call: Call
        /// The session, when the end of its turn calls for the user through its task alone.
        let ofExecution: Hubloo_V1_Session?
    }

    /// Above this many sessions at once, one notification tells them all.
    public let summaryThreshold: Int
    private var held: [Held] = []
    /// The calls notified per session, until the agent works again.
    private var notified: [String: Set<Call>] = [:]

    /// Creates a planner that sends one notification for more than summaryThreshold sessions.
    public init(summaryThreshold: Int = 3) {
        self.summaryThreshold = summaryThreshold
    }

    /// Whether notifications wait for flush(_:).
    public var hasHeld: Bool { !held.isEmpty }

    /// Takes a change of a session in. It returns the sessions whose notifications are out of date
    /// now that they no longer call for the user as they did, to withdraw.
    public mutating func receive(_ change: SessionChange, context: NotificationContext) -> Set<String> {
        let before = Self.call(of: change.previous)
        let after = Self.call(of: change.current)
        let sessionID = change.sessionID
        guard let session = change.current else {
            held.removeAll { $0.alert.sessionID == sessionID }
            notified[sessionID] = nil
            return before == nil ? [] : [sessionID]
        }
        var stale: Set<String> = []
        if session.state == .working, notified.removeValue(forKey: sessionID) != nil { stale.insert(sessionID) }
        guard before != after, !Self.isTransient(session.state) else { return stale }
        held.removeAll { $0.alert.sessionID == sessionID }
        let known = after.map { notified[sessionID]?.contains($0) == true } ?? false
        if let after, change.live, !known, Self.allows(after.reason, sessionID, context) {
            let alert = SessionAlert(
                sessionID: sessionID, machineID: change.machineID, title: session.shownTitle,
                folder: URL(fileURLWithPath: session.cwd).lastPathComponent, reason: after.reason)
            let ofExecution = after.reason == .reply && session.isOfExecution ? session : nil
            held.append(Held(alert: alert, call: after, ofExecution: ofExecution))
        }
        // A call notified already keeps its notification: the session still waits for that answer.
        if before != nil, !known { stale.insert(sessionID) }
        return stale
    }

    /// Hands the notifications held over, those the context still allows, and forgets them. The end
    /// of a turn whose task does not wait for the user stays held.
    public mutating func flush(_ context: NotificationContext) -> [PlannedNotification] {
        var (kept, left): ([Held], [Held]) = ([], [])
        for var item in held where Self.allows(item.alert.reason, item.alert.sessionID, context) {
            guard let session = item.ofExecution else {
                kept.append(item)
                continue
            }
            guard let alert = context.tasks.alert(item.alert, of: session) else {
                left.append(item)
                continue
            }
            item.alert = alert
            kept.append(item)
        }
        held = left
        for item in kept { notified[item.alert.sessionID, default: []].insert(item.call) }
        let alerts = kept.map(\.alert)
        guard !alerts.isEmpty else { return [] }
        let sound = alerts.contains { $0.reason.isWaiting || context.soundAtEnd }
        if alerts.count > summaryThreshold { return [.summary(alerts, sound: sound)] }
        return alerts.map { .session($0, sound: $0.reason.isWaiting || context.soundAtEnd) }
    }

    /// Whether the agent passes through state on its way back to what it did: the service restarts
    /// it.
    private static func isTransient(_ state: Hubloo_V1_SessionState) -> Bool {
        state == .interrupted || state == .starting
    }

    private static func allows(_ reason: NotificationReason, _ sessionID: String, _ context: NotificationContext)
        -> Bool
    {
        !context.visibleSessionIDs.contains(sessionID) && (!reason.isWaiting || context.notifyWhenWaiting)
    }

    /// Why session calls for the user, if it does. A sub-agent never does: its session does for it.
    /// Nor does the small chat of a task, which no list shows. Among the questions of parallel tool
    /// calls, the newest one decides: a question asked notifies, a question answered while others
    /// remain does not.
    static func call(of session: Hubloo_V1_Session?) -> Call? {
        guard let session, session.isListed, session.parentSessionID.isEmpty else { return nil }
        switch session.state {
        case .waiting where !session.pendingPermissions.isEmpty:
            let request = session.pendingPermissions[session.pendingPermissions.count - 1]
            let reason: NotificationReason =
                switch request.toolName {
                case "ExitPlanMode": .plan
                case "AskUserQuestion": .question
                default: .permission
                }
            return Call(reason: reason, requestID: request.requestID)
        case .waiting:
            return Call(reason: .reply, requestID: "")
        case .done:
            return Call(reason: .completed, requestID: "")
        case .failed:
            return Call(reason: .failed, requestID: "")
        default:
            return nil
        }
    }
}
