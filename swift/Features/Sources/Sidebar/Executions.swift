import DesignSystem
import FeatureCore
import Foundation
import Kit
import Observation
import SwiftUI

/// ExecutionRow is what the row of an execution shows: the task whose sub-tasks agents do, as one row of the
/// lists that hold those agents.
public struct ExecutionRow: Identifiable, Equatable, Sendable {
    /// id is the id of the row in the lists, SidebarRowID.execution(taskID).
    public let id: String
    public let taskID: String
    public let spaceID: String
    /// summary is its block: how many sub-tasks are done, the name of the task, and what its agents have to
    /// say together.
    public var summary: SessionSummary
    /// agents are its sessions listed, the one that drives it first, then those of the sub-tasks in their
    /// order, then the reviewers.
    public var agents: [TableListItem<String>]

    /// sessionIDs are its sessions listed, in the same order.
    public var sessionIDs: [String] { agents.map(\.id) }

    /// The row of execution, whose agents are sessions, each with its row in rows.
    init?(
        _ execution: TaskLookup.Execution, agents sessions: [Hubloo_V1_Session], rows: [String: SessionRow], now: Date
    ) {
        // One chat that does the sub-tasks alone is a chat as any other.
        guard sessions.count > 1 || execution.task.execution.mode != .chat, let last = sessions.map(\.lastChange).max()
        else { return nil }
        taskID = execution.task.id
        spaceID = execution.task.spaceID
        id = SidebarRowID.execution(taskID)
        func rank(_ session: Hubloo_V1_Session) -> Int {
            switch session.taskRole {
            case .orchestrator: -1
            case .worker: execution.subtasks.firstIndex(of: session.taskID) ?? execution.subtasks.count
            default: execution.subtasks.count + 1
            }
        }
        let ordered = sessions.sorted { lhs, rhs in
            let (left, right) = (rank(lhs), rank(rhs))
            // The latest first among those of one place: an execution launched again has a driver more.
            return left != right ? left < right : (lhs.creation, lhs.id) > (rhs.creation, rhs.id)
        }
        agents = ordered.map { session in
            TableListItem(id: session.id, shape: rows[session.id]?.summary.unplaced.lineCount() ?? 0)
        }
        let statuses = sessions.compactMap { rows[$0.id]?.summary.status }
        summary = SessionSummary(
            id: id, task: "\(execution.done)/\(execution.subtasks.count)", title: execution.task.title,
            age: Format.age(of: last, now: now), status: SessionPresentation.leading(statuses))
    }
}

/// ExecutionRowBox holds the row of one execution, observed on its own.
@MainActor @Observable
public final class ExecutionRowBox {
    /// row is what the row shows.
    public internal(set) var row: ExecutionRow

    init(_ row: ExecutionRow) {
        self.row = row
    }
}

/// ExecutionRowView is the block of an execution in a list, which follows the row of its box, selected while
/// the chat of one of its agents is open: a click lists its agents and opens the chat of the one that drives
/// it, a right click goes to the task or archives them all.
struct ExecutionRowView: View {
    let box: ExecutionRowBox
    let mode: SidebarMode
    let archive: () -> Void
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let row = box.row
        SessionBlock(row.summary, isSelected: navigation.selectedSessionID.map(row.sessionIDs.contains) ?? false)
            .onTapGesture { open(row) }
            .contextMenu {
                Button {
                    navigation.openTask(row.taskID, in: row.spaceID)
                } label: {
                    Label(Self.openTask, systemImage: Symbol.checklist.rawValue)
                }
                Button(action: archive) {
                    Label(SessionAction.archive.title, systemImage: SessionAction.archive.symbol.rawValue)
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(row) }
            .accessibilityActions {
                Button(Self.openTask) { navigation.openTask(row.taskID, in: row.spaceID) }
                Button(SessionAction.archive.title, action: archive)
            }
    }

    private static let openTask = String(localized: "Open the Task", bundle: #bundle)

    private func open(_ row: ExecutionRow) {
        navigation.openExecutions[mode] = row.taskID
        if let driver = row.sessionIDs.first { navigation.open(driver) }
    }
}

/// ExecutionLevels shows a list of chats, or, once the row of an execution is clicked, its agents under a line
/// back to the list. Going in and back slides as the views of the sidebar do.
struct ExecutionLevels<List: View>: View {
    /// mode is the view of the sidebar the list is in, each keeping the execution opened in it.
    let mode: SidebarMode
    @ViewBuilder let list: List
    @Environment(SidebarModel.self) private var model
    @Environment(Navigation.self) private var navigation

    var body: some View {
        SlidingPages(model.openExecution(in: mode, navigation: navigation)) { _, taskID in
            taskID == nil ? .backward : .forward
        } content: { taskID in
            if let taskID, let box = model.executionRow(SidebarRowID.execution(taskID)) {
                VStack(spacing: Spacing.xxs) {
                    SidebarBackButton(box.row.summary.title) { navigation.openExecutions[mode] = nil }
                    SessionListView(items: box.row.agents, mode: mode, showsPlace: false)
                }
            } else {
                list
            }
        }
    }
}
