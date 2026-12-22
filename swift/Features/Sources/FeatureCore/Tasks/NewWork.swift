import Foundation
import Kit

/// NewWork makes the spaces and the tasks: each opens at once under a name to type over.
@MainActor
public enum NewWork {
    /// firstSpaceKey says, in the defaults, that this Mac made its first space.
    public static let firstSpaceKey = "hubloo.tasks.firstSpaceMade"

    /// space makes a space and shows it.
    public static func space(in board: TaskBoard, navigation: TaskNavigation) async {
        let name = String(localized: "New space", bundle: #bundle)
        guard let id = try? await board.createSpace(name: name) else { return }
        navigation.openSpace(id)
        navigation.startNaming(id)
    }

    /// task makes a task in the space shown and opens its page; without a space, it makes one.
    public static func task(in board: TaskBoard, navigation: TaskNavigation) async {
        guard let spaceID = navigation.spaceID, board.tree(of: spaceID) != nil else {
            if board.spaces?.isEmpty == true { await space(in: board, navigation: navigation) }
            return
        }
        let title = String(localized: "New task", bundle: #bundle)
        guard let id = try? await board.createTask(title: title, in: spaceID) else { return }
        navigation.open(id, remembering: false)
        navigation.startNaming(id)
    }

    /// firstSpace makes the first space of the user, once per Mac: the one they delete later stays
    /// deleted.
    public static func firstSpace(in board: TaskBoard, defaults: UserDefaults) async {
        guard let spaces = board.spaces, !defaults.bool(forKey: firstSpaceKey) else { return }
        guard spaces.isEmpty else { return defaults.set(true, forKey: firstSpaceKey) }
        let name = String(localized: "Personal", bundle: #bundle)
        if (try? await board.createSpace(name: name)) != nil { defaults.set(true, forKey: firstSpaceKey) }
    }
}
