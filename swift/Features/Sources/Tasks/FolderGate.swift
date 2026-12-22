import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// FolderQuestion is what a task that touches no folder is asked before anything works on it: the
/// folders to choose among, and those ticked, in the order they were: the first is where its chat
/// starts.
struct FolderQuestion: Identifiable, Equatable {
    /// id is the id of the task.
    let id: String
    /// isSingle says the task takes one folder: another one ticked takes its place.
    let isSingle: Bool
    private(set) var folders: [Hubloo_V1_TaskFolder]
    private(set) var chosen: [Hubloo_V1_TaskFolder] = []
    /// picked are the paths the user picked on the disk, out of their folders.
    private(set) var picked: Set<String> = []

    init(taskID: String, isSingle: Bool, folders: [Hubloo_V1_TaskFolder]) {
        id = taskID
        self.isSingle = isSingle
        self.folders = folders
    }

    /// toggle ticks the folder at path, or no longer.
    mutating func toggle(_ path: String) {
        guard let folder = folders.first(where: { $0.path == path }) else { return }
        if chosen.contains(folder) {
            chosen.removeAll { $0 == folder }
        } else {
            chosen = isSingle ? [folder] : chosen + [folder]
        }
    }

    /// pick ticks the folder the user picked on the disk at path, the last of the list when it is not
    /// there yet.
    mutating func pick(_ path: String) {
        let key = FolderPath.key(path)
        if !folders.contains(where: { $0.path == key }) {
            picked.insert(key)
            folders.append(
                .with {
                    $0.name = FolderPath.name(of: key) ?? key
                    $0.path = key
                })
        }
        if !chosen.contains(where: { $0.path == key }) { toggle(key) }
    }
}

/// FolderStep is what comes before anything works on a task, a chat or an execution: it needs a folder
/// to work in.
enum FolderStep: Equatable {
    /// The task touches folders already, itself or by the tasks under it.
    case ready
    /// The sub-task takes the only folder of the task above it.
    case take(Hubloo_V1_TaskFolder)
    /// The user chooses.
    case ask(FolderQuestion)

    /// FolderStep is what comes first for task of tree, folders being those of the user.
    init(for task: Hubloo_V1_Task, in tree: TaskTree, folders: [Hubloo_V1_TaskFolder]) {
        guard tree.folders(of: task.id).isEmpty else {
            self = .ready
            return
        }
        let isSingle = tree.takesOneFolder(task)
        let above = tree.folders(of: task.parentID)
        if isSingle, above.count == 1 {
            self = .take(above[0])
        } else {
            self = .ask(FolderQuestion(taskID: task.id, isSingle: isSingle, folders: folders))
        }
    }
}

extension TaskTree {
    /// takesOneFolder says task has one folder at most: a sub-task that holds none.
    func takesOneFolder(_ task: Hubloo_V1_Task) -> Bool {
        !task.parentID.isEmpty && subtasks(of: task.id).isEmpty
    }
}

/// FolderGate stands before what works on a task: it opens once the task has its folders, which a
/// sheet asks for. What was asked runs once they are written, and never when they are not.
@MainActor @Observable
final class FolderGate {
    /// question is what the sheet asks, nil while it is closed.
    var question: FolderQuestion?
    @ObservationIgnored private var next: (@MainActor () -> Void)?
    @ObservationIgnored private var answer: FolderQuestion?
    /// isWriting says the folder of the task above is being written on the task.
    @ObservationIgnored private var isWriting = false

    /// pass runs next in the folders of task: at once when it has some, else once they are written. A
    /// second press meanwhile asks for the same, and runs nothing more.
    func pass(
        _ task: Hubloo_V1_Task, in tree: TaskTree, desk: FolderDesk, then next: @escaping @MainActor () -> Void
    ) {
        guard !isWriting else { return }
        switch FolderStep(for: task, in: tree, folders: desk.listed) {
        case .ready: next()
        case .take(let folder):
            isWriting = true
            let writing = desk.write([folder], on: task.id, then: next)
            Task {
                await writing.value
                isWriting = false
            }
        case .ask(let question): (self.next, self.question) = (next, question)
        }
    }

    /// accept closes the sheet on the folders ticked.
    func accept() {
        answer = question
        question = nil
    }

    /// closed goes on with the answer once the sheet is closed, and does nothing after a Cancel.
    @discardableResult
    func closed(desk: FolderDesk) -> Task<Void, Never>? {
        defer { (answer, next) = (nil, nil) }
        guard let answer, let next, !answer.chosen.isEmpty else { return nil }
        return desk.write(answer.chosen, picked: answer.picked, on: answer.id, then: next)
    }
}

/// FolderDesk reads the folders of the user on the machine of the tasks, and writes those of a task.
@MainActor
struct FolderDesk {
    let store: Store
    let settings: SettingsModel
    let place: TaskNavigation

    /// listed are the folders of the user on the machine of the tasks.
    var listed: [Hubloo_V1_TaskFolder] {
        guard let machineID = store.tasks.machineID else { return [] }
        return settings.settings.folders.taskFolders(on: machineID)
    }

    /// write gives the task taskID folders, then runs next; a refusal is told, and next never runs.
    /// Those of picked, which the user picked on the disk, join their list first, as the folder of a
    /// new chat does: the machine then tells the repository each lies in.
    @discardableResult
    func write(
        _ folders: [Hubloo_V1_TaskFolder], picked: Set<String> = [], on taskID: String,
        then next: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        place.send(String(localized: "The folders could not be changed", bundle: #bundle)) {
            if let machineID = store.tasks.machineID {
                for folder in folders where picked.contains(folder.path) {
                    await FolderKeeper.add(
                        folder.path, on: machineID, store: store, settings: settings, retryDelays: [])
                }
            }
            let known = listed
            try await store.tasks.updateTask(taskID) {
                $0.folders.folders = folders.map { folder in known.first { $0.path == folder.path } ?? folder }
            }
            next()
        }
    }
}

/// FolderSheet asks which folders a task is worked on in.
struct FolderSheet: View {
    let question: FolderQuestion
    let gate: FolderGate

    var body: some View {
        CheckSheet(
            question.isSingle
                ? String(localized: "Which folder do we work in?", bundle: #bundle)
                : String(localized: "Which folders do we work in?", bundle: #bundle),
            options: question.folders.map { CheckOption(id: $0.path, title: $0.name, help: $0.path) },
            checked: Set(question.chosen.map(\.path)),
            addition: String(localized: "Another folder…", bundle: #bundle),
            action: String(localized: "Continue", bundle: #bundle),
            onToggle: { gate.question?.toggle($0) },
            onAdd: { if let path = FolderPanel.choose() { gate.question?.pick(path) } },
            onSubmit: { gate.accept() })
    }
}
