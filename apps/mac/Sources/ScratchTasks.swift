import AppKit
import FeatureCore
import Kit

/// ScratchTasks shows the tasks of a scratch instance through the navigation of its window, as the
/// switch of the sidebar, a card and the "+" do: the harness reaches their screens without the
/// permission the views of SwiftUI need.
@MainActor
enum ScratchTasks {
    /// Runs a command on the tasks or the look of the app, in the window it acts on; tells whether
    /// there is one of that name.
    static func run(
        _ command: String, _ arguments: [String], of services: AppServices, in window: () throws -> NSWindow
    ) async throws -> Bool {
        guard let run = commands[command] else { return false }
        try await run(services, arguments, window)
        return true
    }

    private static let commands:
        [String: @MainActor (AppServices, [String], () throws -> NSWindow) async throws -> Void] = [
            "open-tasks": { services, arguments, _ in try await open(arguments, of: services) },
            "drag-task": { services, arguments, window in try drag(arguments, of: services, in: window(), drop: false)
            },
            "drop-task": { services, arguments, window in try drag(arguments, of: services, in: window(), drop: true) },
            "theme": { services, arguments, _ in
                guard let theme = arguments.first.flatMap({ Appearance.Theme(rawValue: $0) }) else {
                    throw ScratchError("the theme is light, dark or auto")
                }
                try services.settings.update { $0.appearance.theme = theme }
            },
            "type": { _, arguments, window in try type(arguments.first ?? "", in: window()) },
        ]

    /// Shows the tasks where they were left; the board of a space or the page of a task, by its id,
    /// then all the artefacts the task sees, the document of its intention, a new chat for it, what its
    /// card on the page of its parent opens, or its sub-tasks as a board or a graph; or, for `new` and `new-space`, a task or a space just made, its
    /// name open.
    private static func open(_ arguments: [String], of services: AppServices) async throws {
        let (board, place) = (services.store.tasks, services.navigation.tasks)
        place.isShown = true
        for _ in 0..<100 where board.spaces == nil { try await Task.sleep(for: .milliseconds(100)) }
        guard let target = arguments.first else { return }
        switch target {
        case "new": await NewWork.task(in: board, navigation: place)
        case "new-space": await NewWork.space(in: board, navigation: place)
        default:
            if board.spaces?.contains(where: { $0.id == target }) == true { return place.openSpace(target) }
            for _ in 0..<50 where board.spaceID(of: target) == nil { try await Task.sleep(for: .milliseconds(100)) }
            guard let spaceID = board.spaceID(of: target) else { throw ScratchError("no space nor task \(target)") }
            if place.spaceID != spaceID { place.openSpace(spaceID) }
            place.open(target)
            show(arguments.dropFirst().first, of: target, in: services)
        }
    }

    /// Shows what the page of a task leads to: all its artefacts, the document of its intention, a new
    /// chat for it, what its card opens from the page of its parent, or its sub-tasks as a board or a
    /// graph.
    private static func show(_ part: String?, of taskID: String, in services: AppServices) {
        let (board, navigation) = (services.store.tasks, services.navigation)
        let place = navigation.tasks
        switch part {
        case "chat": navigation.startNewSession(for: TaskChat.new(of: taskID, in: board))
        case "card":
            guard let task = board.spaceID(of: taskID).flatMap(board.tree)?.task(taskID) else { return }
            place.open(task.parentID)
            navigation.openWork(on: task)
        case "artefacts": place.openArtefacts(of: taskID)
        case "intention": place.openIntention(of: taskID)
        case "graph", "board": UserDefaults.standard.set(part == "graph", forKey: TaskNavigation.graphKey)
        default: break
        }
    }

    /// Drags the card of a task over a point of window, from its top left corner, and drops it there
    /// when drop says so.
    private static func drag(
        _ arguments: [String], of services: AppServices, in window: NSWindow, drop: Bool
    ) throws {
        guard arguments.count == 3, let left = Double(arguments[1]), let top = Double(arguments[2]) else {
            throw ScratchError("a task, then a point of the window, in points from its top left corner")
        }
        services.navigation.tasks.draggedTaskID = arguments[0]
        let type = NSPasteboard.PasteboardType(TaskDrag.typeIdentifier)
        let item = NSPasteboardItem()
        item.setString(arguments[0], forType: type)
        _ = try ScratchDrag.drag([item], of: type, at: CGPoint(x: left, y: top), in: window, drop: drop)
    }

    /// Types text over the selection of the field with the focus, as the keyboard does.
    private static func type(_ text: String, in window: NSWindow) throws {
        guard let field = window.firstResponder as? NSTextView, field.isEditable else {
            throw ScratchError("no text of the window has the focus")
        }
        field.insertText(text, replacementRange: field.selectedRange())
    }
}
