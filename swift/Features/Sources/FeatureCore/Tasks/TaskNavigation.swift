import Foundation
import Kit
import Observation

/// TaskNavigation is what the window shows of the tasks: whether they take the place of the chats,
/// the space shown, and in it the board of the space, a task, its artefacts or its intention. The
/// sidebar follows the page: it lists the spaces, or the sub-tasks of one task.
@MainActor @Observable
public final class TaskNavigation {
    /// Place is what the centre shows of a space.
    public enum Place: Hashable, Sendable {
        /// The board of the space.
        case board
        /// The page of a task.
        case task(String)
        /// The artefacts a task sees, all of them.
        case artefacts(String)
        /// The document of the intention of a task.
        case intention(String)

        /// taskID is the task the place is about, nil for the board.
        public var taskID: String? {
            switch self {
            case .board: nil
            case .task(let id), .artefacts(let id), .intention(let id): id
            }
        }

        /// isIntention says the place is the document of an intention.
        public var isIntention: Bool {
            if case .intention = self { return true }
            return false
        }
    }

    /// isShown says the tasks show, rather than the chats.
    public var isShown: Bool {
        didSet {
            defaults?.set(isShown, forKey: Self.shownKey)
            if isShown {
                openedChatID = nil
                onShow?()
            }
        }
    }
    /// openedChatID is the session a card or a button of the tasks opened, until another place opens:
    /// Escape leaves its chat for the place the tasks showed.
    @ObservationIgnored var openedChatID: String?
    /// returning goes back there once no second press of Escape can come.
    @ObservationIgnored var returning: Task<Void, Never>?
    /// startIDs are the identifiers of the chats being started without a word of the user, by the id of
    /// their task, until the service answers for each (Navigation.startIntention).
    @ObservationIgnored var startIDs: [String: String] = [:]
    /// isChatShown says the small chat shows beside the page of a task: the user hides it, and shows
    /// it again, as the inspector of a session, of which it is a choice apart.
    public private(set) var isChatShown: Bool
    /// onShow runs as the tasks show, for the navigation to forget what the chats were about to do.
    @ObservationIgnored var onShow: (@MainActor () -> Void)?
    /// spaceID is the space shown, nil until one is.
    public private(set) var spaceID: String? {
        didSet { defaults?.set(spaceID, forKey: Self.spaceKey) }
    }
    /// place is what the centre shows of it.
    public private(set) var place = Place.board
    /// namedID is the space or the task just made, whose name its page opens for the user to type;
    /// nil once they did.
    public private(set) var namedID: String?
    /// failure is what the tasks say of the last command of the user that did not go through, nil once
    /// they read it.
    public var failure: String?
    /// commentTexts are what is written in the field of the comments of each task and not sent, by the
    /// id of the task, until the app quits: a page that leaves the screen finds it again.
    public var commentTexts: [String: String] = [:]
    /// draggedTaskID is the task whose card the last drag within the window carried (TaskDrag): the
    /// column it hovers reads it to say whether it takes it. Nothing draws from it.
    @ObservationIgnored public var draggedTaskID: String?
    /// history are the places a link or a card led away from, the last one last.
    @ObservationIgnored private var history: [Place] = []
    @ObservationIgnored private let defaults: UserDefaults?

    /// shownKey, spaceKey and chatShownKey are the keys of isShown, spaceID and isChatShown in the
    /// defaults.
    public static let shownKey = "hubloo.window.tasksShown"
    public static let spaceKey = "hubloo.window.taskSpace"
    public static let chatShownKey = "hubloo.window.taskChatShown"
    /// graphKey is the key of the choice between the board of the sub-tasks and their graph.
    public static let graphKey = "hubloo.tasks.showsGraph"

    /// TaskNavigation starts where defaults kept it, on the chats without them, the small chat shown.
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        isShown = defaults?.bool(forKey: Self.shownKey) ?? false
        spaceID = defaults?.string(forKey: Self.spaceKey)
        isChatShown = defaults?.object(forKey: Self.chatShownKey) as? Bool ?? true
    }

    /// pageTaskID is the task whose page shows, which alone has a small chat beside it; nil on a board
    /// and on a page under a task.
    public var pageTaskID: String? {
        guard case .task(let id) = place else { return nil }
        return id
    }

    /// send runs a command of the user on the tasks, and says message when it does not go through.
    @discardableResult
    public func send(_ message: String, _ command: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        Task {
            do { try await command() } catch { failure = message }
        }
    }

    /// toggleChat hides the small chat beside the page of a task, or shows it again.
    func toggleChat() {
        isChatShown.toggle()
        defaults?.set(isChatShown, forKey: Self.chatShownKey)
    }

    /// openSpace shows the board of a space.
    public func openSpace(_ id: String) {
        spaceID = id
        place = .board
        history = []
    }

    /// open shows a task of the space shown. remembering keeps the place it leaves for back, as a
    /// link or a card does; the sidebar starts afresh.
    public func open(_ taskID: String, remembering: Bool = true) {
        go(to: .task(taskID), remembering: remembering)
    }

    /// openArtefacts shows all the artefacts a task sees.
    public func openArtefacts(of taskID: String) {
        go(to: .artefacts(taskID), remembering: true)
    }

    /// openIntention shows the document of the intention of a task.
    public func openIntention(of taskID: String) {
        go(to: .intention(taskID), remembering: true)
    }

    private func go(to next: Place, remembering: Bool) {
        if !remembering {
            history = []
        } else if next != place {
            history.append(place)
        }
        place = next
    }

    /// back goes to the place before, or, without one, to the place above in tree: the task of the
    /// artefacts or of the intention, the parent of a task, the board of the space. It says whether
    /// there was one.
    @discardableResult
    public func back(in tree: TaskTree) -> Bool {
        if let last = history.popLast() {
            place = last
            return true
        }
        switch place {
        case .board: return false
        case .artefacts(let id), .intention(let id): place = .task(id)
        case .task(let id): place = Self.above(id, in: tree)
        }
        return true
    }

    /// up shows the place above a task in tree, as the line back of the sidebar does.
    public func up(from taskID: String, in tree: TaskTree) {
        history = []
        place = Self.above(taskID, in: tree)
    }

    private static func above(_ taskID: String, in tree: TaskTree) -> Place {
        guard let parent = tree.task(taskID)?.parentID, !parent.isEmpty else { return .board }
        return .task(parent)
    }

    /// level is the task whose sub-tasks the sidebar lists, nil for the list of the spaces: the task
    /// shown when it holds some, else its parent, so a task without any leaves the sidebar as it is.
    public func level(in tree: TaskTree) -> String? {
        guard let id = place.taskID, let task = tree.task(id) else { return nil }
        if !tree.subtasks(of: id).isEmpty { return id }
        return task.parentID.isEmpty ? nil : task.parentID
    }

    /// leave moves off a task about to be deleted, and those under it, to the place above it.
    public func leave(_ taskID: String, in tree: TaskTree) {
        let gone = Set([taskID] + tree.under(taskID).map(\.id))
        history.removeAll { $0.taskID.map(gone.contains) ?? false }
        if let id = place.taskID, gone.contains(id) { place = Self.above(taskID, in: tree) }
    }

    /// settle moves off what is gone: a space spaces no longer names gives its place to the first of
    /// them, and a task tree no longer holds to the board of its space; a nil tree is not read yet.
    public func settle(spaces: [String], tree: TaskTree?) {
        guard let spaceID, spaces.contains(spaceID) else {
            self.spaceID = spaces.first
            (place, history) = (.board, [])
            return
        }
        guard let tree else { return }
        history.removeAll { $0.taskID.map { tree.task($0) == nil } ?? false }
        if isGone(from: tree) { (place, history) = (.board, []) }
    }

    /// isGone says tree no longer holds the task the centre shows; a nil tree is not read yet.
    public func isGone(from tree: TaskTree?) -> Bool {
        guard let tree, let id = place.taskID else { return false }
        return tree.task(id) == nil
    }

    /// startNaming opens the name of a space or a task just made, on its page.
    public func startNaming(_ id: String) {
        namedID = id
    }

    /// endNaming closes it.
    public func endNaming() {
        namedID = nil
    }
}
