import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// The first message of a new session, from the press that sends it to the session it opens.
extension NewSessionView {
    /// send takes the first stage of the movement in the same update as the press, then sends. Images
    /// still being prepared are waited for first: the movement starts only for a message that leaves.
    func send() {
        guard model.canSend, stage.showsWelcome else { return }
        if model.attachments.preparing > 0 {
            Task {
                await model.attachments.prepared()
                send()
            }
            return
        }
        let text = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A message of images alone has no text to carry: the chat shows its images once it opens.
        shownMessage = text.isEmpty ? nil : text
        sentOpening = opening
        start = .sending
        if smallChat == nil, draft == nil { navigation.newSessionHandsOver = true }
        if let first = SendChoreography.steps(isSent: true, animated: animated).first {
            withAnimation(SendChoreography.animation(into: first.stage, animated: animated)) {
                stage = first.stage
            }
        }
        let pins = pinnedKeys
        // A new chat brings its folder into the list of the user, the small chat of a task none.
        let keepsFolder = smallChat == nil
        let keepFolder: @MainActor (String, String) async -> Void = { machineID, folder in
            guard keepsFolder else { return }
            await FolderKeeper.add(folder, on: machineID, store: store, settings: settings)
        }
        Task {
            await model.send(
                in: store, settings: settings.settings, builder: builder, pins: pins, onCreated: keepFolder)
            if model.phase == .failed {
                start = .waiting
                sentOpening = nil
                navigation.newSessionHandsOver = false
            } else if let smallChat {
                navigation.draftTexts[smallChat.task.id] = nil
            }
        }
    }

    /// play walks the stages of the movement, each in its own animation; a new sending or a refusal
    /// cancels the walk where it stands. send already took the first stage, which play finds
    /// reached, and begin the last one.
    func play(isSent: Bool) async {
        if isSent, startsAlone { return }
        for step in SendChoreography.steps(isSent: isSent, animated: animated) {
            if step.delay > .zero {
                try? await Task.sleep(for: step.delay)
                if Task.isCancelled { return }
            }
            withAnimation(SendChoreography.animation(into: step.stage, animated: animated)) {
                stage = step.stage
            }
        }
    }

    /// startsAlone says the session is a chat of a task whose agent starts without a word of the user.
    var startsAlone: Bool { model.task?.startID != nil }

    /// begin sends chat as it shows when its agent starts without a word of the user, straight to the
    /// last stage of the movement, in the update that shows it. A refusal is told on the page of the task,
    /// where the user is back. It goes on should the user leave the chat meanwhile.
    func begin(_ chat: TaskChat) {
        let starting = model.start(
            chat, in: store, settings: settings.settings, builder: builder, pins: pinnedKeys)
        guard let starting else { return }
        sentOpening = opening
        stage = .settled
        navigation.newSessionHandsOver = true
        let (model, navigation) = (model, navigation)
        Task {
            do {
                try await starting.value
                navigation.endStart(of: chat)
            } catch {
                // Without an answer, the service may have made the session: the next press asks for the same.
                if error is APIError { navigation.endStart(of: chat) }
                sentOpening = nil
                navigation.refuseStart(of: chat, saying: model.failureText)
            }
        }
    }

    /// draftKey names what is written here among the texts the navigation keeps (draftTexts): the
    /// session a chat beside was opened from, or the task of the small chat; nil for the new session of
    /// ⌘N.
    var draftKey: String? { draft?.anchorSessionID ?? smallChat?.task.id }

    /// appearedSessionID is the created session once the store holds it.
    var appearedSessionID: String? {
        model.createdSessionID.flatMap { store.session($0)?.id }
    }

    /// open shows the session the first message created: in place of the new session, or, for the
    /// chat beside, in the group of the chat it was opened beside, or, for the small chat of a task,
    /// in the column beside its page.
    func open(_ sessionID: String) {
        if smallChat != nil {
            start = .started(sessionID)
        } else if let draft {
            navigation.fillDraft(draft, with: sessionID)
        } else if navigation.selection == .newSession {
            navigation.open(sessionID)
        }
    }

    /// chosenFolder is the folder a new session on machineID starts in because of what it is opened
    /// from: the chat beside, or its task; nil without one.
    func chosenFolder(on machineID: String?) -> String? {
        if let draft { return draft.machineID == machineID ? draft.folder : nil }
        return task?.machineID == machineID ? task?.folder : nil
    }

    /// task is the task the session will be a chat of: the one of the small chat, or the one the new
    /// session of ⌘N was asked for.
    var task: TaskChat? {
        smallChat ?? (draft == nil ? navigation.newSessionTask : nil)
    }

    /// opening is what the app says at the top of a new chat of a task, nil for any other new session,
    /// which shows its welcome.
    var opening: TaskOpening? {
        if let sentOpening { return sentOpening }
        guard smallChat == nil, let task else { return nil }
        return TaskOpening(of: task.task.id, in: store.tasks, asks: task.startID == nil)
    }

    /// machines are the machines the session may run on: a chat of a task runs on the one that holds
    /// the task alone.
    var machines: [MachineChoice] {
        let all = NewSessionChoices.machines(
            in: store, entries: settings.settings.machines, localMachineID: connections?.knownLocalMachineID)
        guard let task else { return all }
        return all.filter { $0.id == task.machineID }
    }
}
