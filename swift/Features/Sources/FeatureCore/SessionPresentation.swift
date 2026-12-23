import DesignSystem
import Foundation
import Kit
import SwiftProtobuf

/// SessionPresentation turns the sessions of the store into what the components show.
public enum SessionPresentation {
    /// untitled is the title of a session the agent has not named yet.
    public static let untitled = String(localized: "New session", bundle: #bundle)

    /// status is the icon of a session: the spinner while the agent works, the orange dot while
    /// something waits to be read or answered, the check once done, the cross on a failure, and
    /// nothing otherwise. What an agent of a task says to the others, as tasks knows, waits for nobody.
    public static func status(of session: Hubloo_V1_Session, tasks: TaskLookup = TaskLookup()) -> ActivityStatus? {
        switch session.state {
        case .starting, .working:
            return .working
        default:
            break
        }
        if session.unread && tasks.call(session) || !session.pendingPermissions.isEmpty { return .unread }
        switch session.state {
        case .done: return .done
        case .failed: return .failed
        default: return nil
        }
    }

    /// leading is the one status of a row that stands for several sessions, of which statuses are those: what
    /// waits for the user first, then what failed, what runs and what is done.
    public static func leading(_ statuses: some Collection<ActivityStatus>) -> ActivityStatus? {
        [ActivityStatus.unread, .failed, .working, .done].first(where: statuses.contains)
    }

    /// isReadOnly tells whether the app cannot write to the session sessionID: another process,
    /// such as the agent in a terminal, still writes its conversation. The chat shows the read-only
    /// mark in place of the composer meanwhile.
    @MainActor
    public static func isReadOnly(_ sessionID: String, in store: Store) -> Bool {
        store.isLive(sessionID)
    }

    /// readOnlyHelp is what the read-only mark says on hover.
    public static let readOnlyHelp = String(
        localized: "Read only: the conversation continues in the terminal", bundle: #bundle)

    /// needsRelaunchSettings tells whether a message to session relaunches it with the settings of
    /// the app: a session imported from the history has none of its own.
    public static func needsRelaunchSettings(_ session: Hubloo_V1_Session) -> Bool {
        session.imported && session.settings == Hubloo_V1_SessionSettings()
    }

    /// title is the title of a session, or untitled while the agent has not named it.
    public static func title(of session: Hubloo_V1_Session) -> String {
        let title = session.shownTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? untitled : title
    }

    /// summary is the block of a session in the sidebar at now: its folder and its git state as
    /// lookup knows them, and its task as tasks do. The branch shows once git names one, the pull
    /// request once its branch has one, and the lines not committed once there are some.
    public static func summary(
        of session: Hubloo_V1_Session, now: Date, lookup: FolderLookup = FolderLookup(),
        tasks: TaskLookup = TaskLookup()
    ) -> SessionSummary {
        let git = lookup.git(of: session).flatMap { $0.isRepo ? $0 : nil }
        return SessionSummary(
            id: session.id, folder: lookup.folderName(of: session), task: tasks.place(of: session),
            title: title(of: session),
            branch: git.flatMap { $0.branch.isEmpty ? nil : $0.branch },
            age: Format.age(of: session.updateTime.date, now: now), status: status(of: session, tasks: tasks),
            pullRequest: git.flatMap(pullRequest(of:)), added: Int(git?.added ?? 0), removed: Int(git?.removed ?? 0))
    }

    /// place is where session works, as a line of the sidebar says it: its task, else the name of its
    /// folder.
    public static func place(
        of session: Hubloo_V1_Session, lookup: FolderLookup, tasks: TaskLookup = TaskLookup()
    ) -> String? {
        tasks.place(of: session) ?? lookup.folderName(of: session)
    }

    /// pullRequest is the state of the pull request of the branch of git, nil without one or in a
    /// state the app does not know.
    public static func pullRequest(of git: Hubloo_V1_GitState) -> PullRequestState? {
        guard git.hasPullRequest else { return nil }
        switch git.pullRequest.state {
        case .open: return .open
        case .draft: return .draft
        case .merged: return .merged
        case .closed: return .closed
        case .unspecified, .UNRECOGNIZED: return nil
        }
    }
}

extension Hubloo_V1_Session {
    /// lastChange is when the session last changed.
    public var lastChange: Date { updateTime.date }

    /// creation is when the session was created.
    public var creation: Date { createTime.date }

}
