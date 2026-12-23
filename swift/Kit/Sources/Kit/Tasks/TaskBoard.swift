import Foundation
import Observation

/// TaskPage is what the page of a task shows beside the task itself.
public struct TaskPage: Sendable, Equatable {
    /// artefacts are those of the task at the top, the latest changed first.
    public var artefacts: [Hubloo_V1_Artefact]
    /// comments are those of the task, the oldest first.
    public var comments: [Hubloo_V1_TaskComment]

    /// TaskPage holds artefacts and comments.
    public init(artefacts: [Hubloo_V1_Artefact] = [], comments: [Hubloo_V1_TaskComment] = []) {
        self.artefacts = artefacts
        self.comments = comments
    }
}

/// TaskBoard holds the spaces and the tasks of one machine as its service last told them, and sends
/// the commands on them. The service says what changed and never what it holds, so the board reads
/// again the space that changed, and the page shown; the changes that come during a read are read
/// together once it ends. A command that answers what it made shows it at once, and a read asked
/// before it never takes it back.
@MainActor @Observable
public final class TaskBoard {
    /// machineID is the machine whose tasks the board holds, nil until it follows one.
    public private(set) var machineID: String?
    /// spaces are the spaces in the order of the user, nil until the service told them.
    public private(set) var spaces: [Hubloo_V1_Space]?
    /// trees are the tasks of each space, by its id.
    public private(set) var trees: [String: TaskTree] = [:]
    /// pages are the pages read, by the id of their task.
    private var pages: [String: TaskPage] = [:]
    /// intentions are the documents of the intentions read, by the id of their task.
    private var intentions: [String: String] = [:]
    /// shownTaskID is the task whose page the window shows, which the board keeps up to date.
    @ObservationIgnored private var shownTaskID: String?
    /// showsIntention says the window shows the document of its intention, which the board reads with
    /// the page.
    @ObservationIgnored private var showsIntention = false
    @ObservationIgnored private var client: ServiceClient?
    /// The spaces that changed since the last read began, and whether all are to read.
    @ObservationIgnored private var changedSpaces: Set<String> = []
    @ObservationIgnored private var readsAll = false
    /// The spaces a command changed on the board since the last read began, which it may have read as
    /// they stood before.
    @ObservationIgnored private var commandedSpaces: Set<String> = []
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private let sleep: MachineConnection.Sleep
    @ObservationIgnored private let makeID: @Sendable () -> String

    init(sleep: @escaping MachineConnection.Sleep, makeID: @escaping @Sendable () -> String) {
        self.sleep = sleep
        self.makeID = makeID
    }

    /// tree is the tasks of a space, nil until they are read.
    public func tree(of spaceID: String) -> TaskTree? { trees[spaceID] }

    /// page is what the page of a task shows, nil until it is read.
    public func page(of taskID: String) -> TaskPage? { pages[taskID] }

    /// intention is the document of the intention of a task, in Markdown, nil until it is read.
    public func intention(of taskID: String) -> String? { intentions[taskID] }

    /// spaceID is the space that holds a task, nil when none read does.
    public func spaceID(of taskID: String) -> String? {
        trees.first { $0.value.task(taskID) != nil }?.key
    }

    /// follow holds the tasks of the machine machineID, reached through client, from now on.
    func follow(_ machineID: String, client: ServiceClient) {
        if self.machineID != machineID { unfollow() }
        self.machineID = machineID
        self.client = client
        reload()
    }

    /// unfollow forgets the machine followed and what it told.
    func unfollow() {
        reading?.cancel()
        reading = nil
        (machineID, client, spaces) = (nil, nil, nil)
        (trees, pages, intentions, changedSpaces, commandedSpaces, readsAll) = ([:], [:], [:], [], [], false)
    }

    /// reload reads everything again.
    func reload() {
        readsAll = true
        read()
    }

    /// changed reads a space again, which the service said changed.
    func changed(_ spaceID: String) {
        changedSpaces.insert(spaceID)
        read()
    }

    /// read starts a read of what changed, unless one is under way, which reads it as it ends.
    private func read() {
        guard reading == nil, let client else { return }
        reading = Task { [weak self] in
            while !Task.isCancelled, let self, self.readsAll || !self.changedSpaces.isEmpty {
                await self.readOnce(client)
            }
            if !Task.isCancelled { self?.reading = nil }
        }
    }

    /// readOnce reads the spaces, the tasks of those that changed and the page shown. What fails is
    /// left as it was: the stream of the machine says when it is back, and everything is read again.
    private func readOnce(_ client: ServiceClient) async {
        let (all, changed) = (readsAll, changedSpaces)
        (readsAll, changedSpaces, commandedSpaces) = (false, [], [])
        guard let listed = try? await client.spaces(), !Task.isCancelled else { return }
        let ids = listed.map(\.id)
        for id in ids where all || changed.contains(id) || trees[id] == nil {
            guard let tasks = try? await client.tasks(of: id), !Task.isCancelled else { continue }
            let tree = TaskTree(tasks)
            if trees[id] != tree, !commandedSpaces.contains(id) { trees[id] = tree }
        }
        if commandedSpaces.isEmpty {
            for id in trees.keys where !ids.contains(id) { trees[id] = nil }
            if spaces != listed { spaces = listed }
        }
        changedSpaces.formUnion(commandedSpaces)
        pages = pages.filter { $0.key == shownTaskID }
        intentions = intentions.filter { $0.key == shownTaskID }
        await readPage(client)
    }

    /// readPage reads the page shown, the document of its intention with it while the window shows it.
    private func readPage(_ client: ServiceClient) async {
        guard let taskID = shownTaskID else { return }
        if showsIntention, let document = try? await client.intention(of: taskID), !Task.isCancelled,
            intentions[taskID] != document
        {
            intentions[taskID] = document
        }
        let answer = try? await client.task(taskID)
        guard !Task.isCancelled, let answer else { return }
        let page = TaskPage(artefacts: answer.artefacts, comments: answer.comments)
        if pages[taskID] != page { pages[taskID] = page }
    }

    /// show reads the page of a task, and the document of its intention when the window shows it, and
    /// keeps them up to date until another is shown, or none.
    public func show(_ taskID: String?, intention: Bool = false) async {
        (shownTaskID, showsIntention) = (taskID, intention)
        if let client { await readPage(client) }
    }

    /// hold shows a task as the service answered it, before its change is read.
    func hold(_ task: Hubloo_V1_Task) {
        guard let tree = trees[task.spaceID] else { return }
        show(tree.task(task.id) == nil ? TaskTree(tree.tasks + [task]) : tree.replacing(task), in: task.spaceID)
    }

    /// show puts tree in place of the tasks of a space, as a command changed them.
    private func show(_ tree: TaskTree, in spaceID: String) {
        commandedSpaces.insert(spaceID)
        trees[spaceID] = tree
    }

    /// command sends a command under an identifier of its own, again when its answer is lost.
    func command<Answer>(
        _ send: (ServiceClient, String) async throws -> Answer
    ) async throws -> Answer {
        guard let client else { throw StoreError.unknownMachine(machineID ?? "") }
        return try await retrying(makeID(), sleep: sleep) { try await send(client, $0) }
    }
}

/// The commands on the spaces.
extension TaskBoard {
    /// createSpace creates a space, the last of the user, and returns its id once the board holds it.
    public func createSpace(name: String) async throws -> String {
        let space = try await command { try await $0.createSpace(name: name, commandID: $1) }
        commandedSpaces.insert(space.id)
        if spaces?.contains(where: { $0.id == space.id }) == false {
            spaces?.append(space)
            trees[space.id] = trees[space.id] ?? TaskTree()
        }
        return space.id
    }

    /// renameSpace renames a space.
    public func renameSpace(_ spaceID: String, name: String) async throws {
        let space = try await command { client, _ in try await client.renameSpace(spaceID, name: name) }
        commandedSpaces.insert(spaceID)
        if let index = spaces?.firstIndex(where: { $0.id == spaceID }) { spaces?[index] = space }
    }

    /// placeSpace moves a space right before another, or last; the spaces take their order back when the
    /// service does not write it.
    public func placeSpace(_ spaceID: String, before otherID: String?) async throws {
        commandedSpaces.insert(spaceID)
        let former = spaces
        let placed = former.map { Self.placing($0, spaceID, before: otherID) { $0.id } }
        spaces = placed
        do {
            try await command { client, _ in try await client.placeSpace(spaceID, before: otherID) }
        } catch {
            if spaces == placed { spaces = former }
            throw error
        }
    }

    /// deleteSpace deletes a space with its tasks.
    public func deleteSpace(_ spaceID: String) async throws {
        try await command { client, _ in try await client.deleteSpace(spaceID) }
        commandedSpaces.insert(spaceID)
        spaces?.removeAll { $0.id == spaceID }
        trees[spaceID] = nil
    }

    /// placing is rows with the one of an id right before another, or last: what the user dropped
    /// shows where they dropped it while the service writes it.
    static func placing<Row>(_ rows: [Row], _ id: String, before otherID: String?, by rowID: (Row) -> String) -> [Row] {
        guard let from = rows.firstIndex(where: { rowID($0) == id }), id != otherID else { return rows }
        var rows = rows
        let moved = rows.remove(at: from)
        rows.insert(moved, at: rows.firstIndex { rowID($0) == otherID } ?? rows.endIndex)
        return rows
    }
}

/// The commands on the tasks.
extension TaskBoard {
    /// createTask creates a task at the top of a space, or a sub-task of parentID, and returns its id
    /// once the board holds it.
    public func createTask(title: String, in spaceID: String, parentID: String? = nil) async throws -> String {
        let task = try await command { client, id in
            try await client.createTask(
                .with {
                    $0.spaceID = spaceID
                    $0.parentID = parentID ?? ""
                    $0.title = title
                    $0.commandID = id
                })
        }
        if trees[task.spaceID]?.task(task.id) == nil { hold(task) }
        return task.id
    }

    /// updateTask changes the fields change sets of a task.
    public func updateTask(_ taskID: String, _ change: (inout Hubloo_V1_UpdateTaskRequest) -> Void) async throws {
        var request = Hubloo_V1_UpdateTaskRequest()
        request.taskID = taskID
        change(&request)
        let sent = request
        hold(try await command { client, _ in try await client.updateTask(sent) })
    }

    /// moveTask gives a task the status of the column the user dropped its card on, shown at once; the
    /// task takes its status back when the service does not write it.
    public func moveTask(_ taskID: String, to status: Hubloo_V1_TaskStatus) async throws {
        let former = show(status, of: taskID)
        do {
            try await updateTask(taskID) { $0.status = status }
        } catch {
            if let former, let spaceID = spaceID(of: taskID), trees[spaceID]?.task(taskID)?.status == status {
                show(former, of: taskID)
                // The service may have written it all the same, its answer lost.
                changed(spaceID)
            }
            throw error
        }
    }

    /// show shows a task under status, and returns the one it had, nil when the board holds no such task.
    @discardableResult
    private func show(_ status: Hubloo_V1_TaskStatus, of taskID: String) -> Hubloo_V1_TaskStatus? {
        guard let spaceID = spaceID(of: taskID), let tree = trees[spaceID], var task = tree.task(taskID) else {
            return nil
        }
        let former = task.status
        task.status = status
        show(tree.replacing(task), in: spaceID)
        return former
    }

    /// placeTask moves a task right before another of its parent, or last; the tasks take their order
    /// back when the service does not write it.
    public func placeTask(_ taskID: String, before otherID: String?) async throws {
        let spaceID = spaceID(of: taskID) ?? ""
        let former = trees[spaceID]
        let placed = former.map { Self.placing(taskID, before: otherID, in: $0) }
        if let placed { show(placed, in: spaceID) }
        do {
            try await command { client, _ in try await client.placeTask(taskID, before: otherID) }
        } catch {
            if let former, trees[spaceID] == placed { show(former, in: spaceID) }
            throw error
        }
    }

    private static func placing(_ taskID: String, before otherID: String?, in tree: TaskTree) -> TaskTree {
        let parentID = tree.task(taskID)?.parentID
        var siblings = placing(tree.tasks.filter { $0.parentID == parentID }, taskID, before: otherID) { $0.id }
        return TaskTree(tree.tasks.map { $0.parentID == parentID ? siblings.removeFirst() : $0 })
    }

    /// deleteTask deletes a task with its sub-tasks.
    public func deleteTask(_ taskID: String) async throws {
        try await command { client, _ in try await client.deleteTask(taskID) }
        guard let spaceID = spaceID(of: taskID), let tree = trees[spaceID] else { return }
        let gone = Set([taskID] + tree.under(taskID).map(\.id))
        show(TaskTree(tree.tasks.filter { !gone.contains($0.id) }), in: spaceID)
    }

    /// addCriterion adds a criterion, the last of a task.
    public func addCriterion(_ text: String, to taskID: String) async throws {
        try await command { try await $0.addCriterion(text, to: taskID, commandID: $1) }
    }

    /// updateCriterion rewrites a criterion of a task, or says whether it is met.
    public func updateCriterion(
        _ criterionID: String, of taskID: String, text: String? = nil, done: Bool? = nil
    ) async throws {
        var request = Hubloo_V1_UpdateCriterionRequest()
        request.taskID = taskID
        request.criterionID = criterionID
        if let text { request.text = text }
        if let done { request.done = done }
        let sent = request
        try await command { client, _ in try await client.updateCriterion(sent) }
    }

    /// deleteCriterion removes a criterion of a task.
    public func deleteCriterion(_ criterionID: String, of taskID: String) async throws {
        try await command { client, _ in try await client.deleteCriterion(criterionID, of: taskID) }
    }

    /// addComment adds a comment to a task.
    public func addComment(_ text: String, to taskID: String) async throws {
        try await command { try await $0.addComment(text, to: taskID, commandID: $1) }
    }

    /// addLink adds a link to the artefacts a task sees.
    public func addLink(_ url: String, to taskID: String) async throws {
        try await command { try await $0.addLink(url, to: taskID, commandID: $1) }
    }

    /// addFile adds the file at url to the artefacts a task sees, under its name: one of that name
    /// becomes its next version.
    public func addFile(at url: URL, to taskID: String) async throws {
        // Mapped rather than read: a video goes to the service without being held whole.
        let content = try await Task.detached { try Data(contentsOf: url, options: .alwaysMapped) }.value
        try await command {
            try await $0.addFile(content, named: url.lastPathComponent, to: taskID, commandID: $1)
        }
    }
}

extension Store {
    /// followTasks makes the machine machineID the one whose spaces and tasks the store holds: this
    /// Mac.
    public func followTasks(of machineID: String) {
        guard let machine = machines[machineID] else { return }
        tasks.follow(machineID, client: machine.client)
    }
}
