import DesignSystem
import Foundation
import Kit
import SwiftProtobuf

/// TaskPresentation turns the spaces and the tasks of the store into what the components show.
enum TaskPresentation {
    /// stage is where a status stands on a board; a status of a later service reads as to do.
    static func stage(_ status: Hubloo_V1_TaskStatus) -> Stage {
        switch status {
        case .running: .running
        case .blocked: .blocked
        case .review: .review
        case .done: .done
        case .todo, .unspecified, .UNRECOGNIZED: .todo
        }
    }

    /// status is the status a card takes in the column of a stage.
    static func status(_ stage: Stage) -> Hubloo_V1_TaskStatus {
        switch stage {
        case .todo: .todo
        case .running: .running
        case .blocked: .blocked
        case .review: .review
        case .done: .done
        }
    }

    /// Count is how many of some things are done.
    struct Count: Equatable {
        var done: Int
        var total: Int
    }

    /// slide is the way to go from a task to another of tree, nil being the space that holds them: back to
    /// one above, on to any other.
    static func slide(from old: String?, to new: String?, in tree: TaskTree?) -> PageSlide {
        guard let new else { return .backward }
        guard let old, let tree else { return .forward }
        return tree.path(to: old).contains { $0.id == new } ? .backward : .forward
    }

    /// subtasks counts the tasks under a task, whatever their depth, nil for none.
    static func subtasks(of id: String, in tree: TaskTree) -> Count? {
        let under = tree.under(id)
        return under.isEmpty ? nil : Count(done: under.count { $0.status == .done }, total: under.count)
    }

    /// criteria counts the criteria of a task and of those under it, nil for none.
    static func criteria(of id: String, in tree: TaskTree) -> Count? {
        let criteria = ([tree.task(id)].compactMap { $0 } + tree.under(id)).flatMap(\.criteria)
        return criteria.isEmpty ? nil : Count(done: criteria.count(where: \.done), total: criteria.count)
    }

    /// folders names the folders a task touches, nil for none.
    static func folders(of id: String, in tree: TaskTree) -> String? {
        let names = tree.folders(of: id).map(\.name)
        return names.isEmpty ? nil : names.formatted(.list(type: .and, width: .narrow).locale(listLocale))
    }

    /// listLocale writes a list with commas alone, whatever the language: the names of folders.
    private static let listLocale = Locale(identifier: "en")

    /// lines are the grey lines of the card of a task on the board of its space.
    static func lines(of id: String, in tree: TaskTree) -> [MetaLine] {
        var lines: [MetaLine] = []
        if let folders = folders(of: id, in: tree) { lines.append(MetaLine(.folder, folders)) }
        if let count = subtasks(of: id, in: tree) {
            lines.append(
                MetaLine(.checklist, String(localized: "\(count.done) of \(count.total) sub-tasks", bundle: #bundle)))
        }
        if let count = criteria(of: id, in: tree) {
            lines.append(
                MetaLine(.criterion, String(localized: "\(count.done) of \(count.total) criteria", bundle: #bundle)))
        }
        return lines
    }

    /// summary is the block of a space in the sidebar at now: how many of its tasks are done. Where each
    /// stands shows on its board.
    static func summary(of space: Hubloo_V1_Space, now: Date) -> WorkSummary {
        guard space.taskCount > 0 else { return WorkSummary(id: space.id, name: space.name) }
        return WorkSummary(
            id: space.id, name: space.name, meta: [MetaLine(.checklist, "\(space.doneCount)/\(space.taskCount)")],
            age: Format.age(of: space.updateTime.date, now: now))
    }

    /// summary is the block of a task in the sidebar at now: its folder, or how many of the tasks
    /// under it are done.
    static func summary(of task: Hubloo_V1_Task, in tree: TaskTree, now: Date) -> WorkSummary {
        var meta: [MetaLine] = []
        if let count = subtasks(of: task.id, in: tree) {
            meta.append(MetaLine(.checklist, "\(count.done)/\(count.total)"))
        } else if let folders = folders(of: task.id, in: tree) {
            meta.append(MetaLine(.folder, folders))
        }
        return WorkSummary(
            id: task.id, name: task.title, meta: meta, age: Format.age(of: task.updateTime.date, now: now),
            stage: stage(task.status))
    }

    /// symbol is the symbol of an artefact.
    static func symbol(of kind: Hubloo_V1_ArtefactKind) -> Symbol {
        switch kind {
        case .image: .photo
        case .video: .deck
        case .link: .link
        case .file, .unspecified, .UNRECOGNIZED: .fileText
        }
    }
}
