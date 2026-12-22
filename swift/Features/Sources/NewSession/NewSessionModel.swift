import DesignSystem
import FeatureCore
import Foundation
import Kit
import Observation

/// NewSessionModel holds what the user prepares in the empty session of ⌘N, and sends it. The
/// session appears in the store once the service announces it; until then the model keeps the sent
/// message, which the screen shows rising into place.
@MainActor @Observable
public final class NewSessionModel {
    /// Phase is where the new session stands.
    public enum Phase: Equatable, Sendable {
        /// The user writes the first message.
        case composing
        /// The message left; the service has not answered yet.
        case sending
        /// The service created the session of the given id; the store will show it.
        case created(String)
        /// The service refused; the message is back in the field.
        case failed
    }

    /// text is the first message.
    public var text = ""
    /// attachments are the images of the first message.
    public let attachments = ImageAttachments()
    /// machineID is the machine the session will run on.
    public var machineID: String?
    /// isMachineConnected says the app follows the machine of machineID live: a session starts only
    /// on such a machine.
    public var isMachineConnected = true
    /// isMachinePicked says the user, or the chat beside of ⌘D, chose the machine: until then the new
    /// session follows the connections, from a machine offline to one connected.
    public private(set) var isMachinePicked = false
    /// folder is the folder the session will work in.
    public var folder: String?
    /// task is the task the session will be a chat of, nil for an ordinary one.
    public var task: TaskChat?
    /// model, effort and permissionMode override the defaults of the settings for this session; nil
    /// keeps the default.
    public var model: String?
    public var effort: String?
    public var permissionMode: String?
    /// phase is where the session stands.
    public private(set) var phase = Phase.composing
    /// sentText is the message sent, shown while the session is being created.
    public private(set) var sentText: String?
    /// sentAt is when the message left, for the time of the activity line.
    public private(set) var sentAt: Date?
    /// failure is why the last message did not go through, nil while none failed.
    public private(set) var failure: SendFailure?
    /// worksites is where the agent may work in the folder chosen, as its machine told; nil while
    /// unknown, for a folder no provider of its machine serves, and once the machine or the folder
    /// changes, until the machine tells again.
    public var worksites: FolderWorksites? {
        guard let answered, answered.machineID == machineID, answered.folder == folder else { return nil }
        return answered
    }
    /// worksite is where the user chose for the agent to work among worksites: the provider of a
    /// worksite, empty for the folder; nil while worksites is.
    public var worksite: String? {
        get { worksites == nil ? nil : chosenWorksite }
        set { chosenWorksite = newValue }
    }
    /// answered is what a machine last told of the worksites of a folder, kept with the machine and
    /// the folder it is about, so that it never stands for another.
    private var answered: FolderWorksites?
    private var chosenWorksite: String?

    @ObservationIgnored private let now: @Sendable () -> Date
    /// timeout is how long a creation waits for the service; the tests shorten it for an attempt
    /// that must time out and lengthen it for one that must not.
    @ObservationIgnored var timeout: Duration
    @ObservationIgnored private let makeID: @Sendable () -> String
    /// unanswered is the attempt the service did not answer in time: it may have started the session,
    /// so sending the same message to the same place again reuses its identifier, and the service
    /// starts the session once.
    @ObservationIgnored private var unanswered: Attempt?

    private struct Attempt: Equatable {
        let machineID: String
        let folder: String
        let text: String
        let images: [UUID]
        let task: SessionTask?
        var clientMessageID = ""
    }

    /// NewSessionModel starts empty; now tells the time of the sending, and a service that has not
    /// answered after timeout counts as a refusal.
    public init(
        timeout: Duration = .seconds(30), now: @escaping @Sendable () -> Date = { .now },
        makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.timeout = timeout
        self.now = now
        self.makeID = makeID
    }

    /// appearanceTimeout is how long the window waits for a created session to appear in the store
    /// before it opens it anyway.
    public static let appearanceTimeout = Duration.seconds(5)

    /// isSent says the message left, so the welcome makes way for the conversation.
    public var isSent: Bool {
        switch phase {
        case .sending, .created: true
        case .composing, .failed: false
        }
    }

    /// createdSessionID is the session the service created, nil before.
    public var createdSessionID: String? {
        if case .created(let id) = phase { return id }
        return nil
    }

    /// canSend says there is a message, a text or images, a connected machine and a folder, and
    /// nothing is on its way.
    public var canSend: Bool {
        (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachments.holdsAny) && machineID != nil
            && isMachineConnected && folder != nil && !isSent
    }

    /// selection is what the model picker shows: the model and the effort the session will name,
    /// those chosen here, else those of the sessions settings; empty leaves them to the config of
    /// Claude Code on the machine, which defaults tells, among models.
    public func selection(
        over sessions: SessionDefaults, models: [ModelChoice], defaults: ModelDefaults?, defaultsAreCurrent: Bool
    ) -> ModelSelection {
        ModelSelection(
            setting: ModelSetting(
                model: model ?? sessions.model, effort: effort ?? sessions.effort?.rawValue ?? ""),
            models: models, defaults: defaults, defaultsAreCurrent: defaultsAreCurrent)
    }

    /// choose applies a choice of the model picker, which selection shows: the model and the effort
    /// it leaves override those of the settings for this session.
    public func choose(_ choice: ModelPickerChoice, in selection: ModelSelection) {
        let next = selection.applying(choice)
        model = next.model
        effort = next.effort
    }

    /// settings are the settings of the user with the choices of this session laid over them.
    public func settings(over base: AppSettings) -> AppSettings {
        var settings = base
        if let model { settings.sessions.model = model }
        if let effort { settings.sessions.effort = Kit.Effort(rawValue: effort) }
        if let permissionMode, let mode = Kit.PermissionMode(rawValue: permissionMode) {
            settings.sessions.permissionMode = mode
        }
        return settings
    }

    /// send creates the session on the chosen machine and folder with the first message and the
    /// snapshot of the settings, its secrets as the machine takes them (Store.prepare, for the key
    /// pins says the machine holds), and its images once those being prepared are ready, then hands
    /// onCreated the machine and the folder of the session created. A refusal puts the message back
    /// in the field, its images too; after a service that did not answer, sending the same message
    /// again carries the identifier of the first attempt. A machine whose keys fail their checks gets
    /// nothing. The small chat of a task works in its folder, never in a worksite.
    public func send(
        in store: Store, settings: AppSettings, builder: SessionSettingsBuilder, pins: any PinnedKeys,
        onCreated: (@MainActor (_ machineID: String, _ folder: String) async -> Void)? = nil
    ) async {
        guard canSend else { return }
        await attachments.prepared()
        guard let machineID, let folder, !isSent else { return }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = attachments.images
        guard !message.isEmpty || !attached.isEmpty else { return }
        sentText = message
        sentAt = now()
        text = ""
        attachments.remove(attached)
        failure = nil
        phase = .sending
        var sent = Attempt(
            machineID: machineID, folder: folder, text: message, images: attached.map(\.id), task: task?.task)
        sent.clientMessageID = Self.clientMessageID(of: sent, after: unanswered, makeID: makeID)
        unanswered = nil
        let worksite = task?.isSmall == true ? "" : worksite
        do {
            let built = try await builder.build(from: self.settings(over: settings)).choosing(worksite: worksite)
            let id = try await create(
                sent, images: attached.map(\.image), in: store, snapshot: built,
                pinnedKeyID: pins.pinnedKeyID(of: machineID))
            phase = .created(id)
            await onCreated?(machineID, folder)
        } catch {
            if error as? NewSessionError == .timedOut { unanswered = sent }
            text = message
            attachments.restore(attached)
            fail(error)
        }
    }

    /// start creates the session of chat, whose agent starts without a word of the user, at once: on its
    /// machine, in its folder and under its identifier, with the snapshot of the settings as send takes
    /// it. It counts as sent before start returns; the task returned throws what kept the session from
    /// starting. Nil for a chat the user writes in first, or once a session is on its way.
    public func start(
        _ chat: TaskChat, in store: Store, settings: AppSettings, builder: SessionSettingsBuilder,
        pins: any PinnedKeys
    ) -> Task<Void, any Error>? {
        guard let startID = chat.startID, !isSent else { return nil }
        sentAt = now()
        failure = nil
        phase = .sending
        let attempt = Attempt(
            machineID: chat.machineID, folder: chat.folder ?? "", text: "", images: [], task: chat.task,
            clientMessageID: startID)
        return Task {
            do {
                let id = try await create(
                    attempt, images: [], in: store, snapshot: builder.build(from: settings),
                    pinnedKeyID: pins.pinnedKeyID(of: chat.machineID))
                phase = .created(id)
            } catch {
                fail(error)
                throw error
            }
        }
    }

    /// fail tells that error kept the session from starting.
    private func fail(_ error: any Error) {
        sentText = nil
        sentAt = nil
        failure = SendFailure(error)
        phase = .failed
    }

    /// create prepares snapshot for the machine of attempt, whose signing key must have the key id
    /// pinnedKeyID, then creates the session of attempt there with images, within timeout; it returns
    /// the id of the session.
    private func create(
        _ attempt: Attempt, images: [MessageImage], in store: Store, snapshot: SessionSnapshot,
        pinnedKeyID: String?
    ) async throws -> String {
        let timeout = timeout
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                let prepared = try await store.prepare(snapshot, for: attempt.machineID, pinnedKeyID: pinnedKeyID)
                return try await store.createSession(
                    on: attempt.machineID, cwd: attempt.folder, snapshot: prepared, text: attempt.text,
                    images: images, clientMessageID: attempt.clientMessageID, task: attempt.task)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw NewSessionError.timedOut
            }
            defer { group.cancelAll() }
            guard let id = try await group.next() else { throw NewSessionError.timedOut }
            return id
        }
    }

    /// failureText says why the session did not start: an image the service refused, keys of the
    /// machine that failed their checks, or anything else.
    public var failureText: String {
        switch failure {
        case .imageRefused, .keysUnproven: failure?.text ?? ""
        case .notSent, nil: String(localized: "The session could not start", bundle: #bundle)
        }
    }

    /// clientMessageID is the identifier of an attempt: the one of the unanswered attempt of the
    /// same message, its text and its images, to the same place and for the same task, else a new one.
    private static func clientMessageID(of attempt: Attempt, after unanswered: Attempt?, makeID: () -> String)
        -> String
    {
        guard let unanswered else { return makeID() }
        var same = attempt
        same.clientMessageID = unanswered.clientMessageID
        return same == unanswered ? unanswered.clientMessageID : makeID()
    }

    /// follow keeps the machine of the session as machines change: the machine beside, of the chat the
    /// session opens beside, picked as it opens; else the one NewSessionChoices.machine gives, which
    /// moves a session not picked from a machine offline to one connected; and whether it is
    /// connected.
    public func follow(_ machines: [MachineChoice], sessions: [Hubloo_V1_Session], beside: String?) {
        if machineID == nil, let beside, machines.contains(where: { $0.id == beside }) {
            pick(machine: beside)
        } else {
            let next = NewSessionChoices.machine(
                current: machineID, picked: isMachinePicked, machines: machines, sessions: sessions)
            if next != machineID { machineID = next }
        }
        isMachineConnected = machines.first { $0.id == machineID }?.isConnected ?? false
    }

    /// pick stands the session on the machine machineID, which the user or the chat beside chose: it
    /// stays there whatever its connection.
    public func pick(machine machineID: String) {
        isMachinePicked = true
        if self.machineID != machineID { self.machineID = machineID }
    }

    /// take attaches the images a drop or the paperclip brings to the first message, and mentions
    /// the other files in its text; a message on its way takes none.
    public func take(_ files: DroppedFiles) {
        guard !isSent else { return }
        attachments.attach(files.images)
        text = Attachments.appending(files.others.map(\.path), to: text)
    }

    /// take keeps what the machine machineID answered of the worksites of folder, unless the session
    /// moved to another machine or folder meanwhile. A new answer chooses its first worksite; the
    /// same answer again keeps the choice of the user.
    public func take(_ answer: Hubloo_V1_InspectFolderResponse, machineID: String, folder: String) {
        guard machineID == self.machineID, folder == self.folder else { return }
        guard !answer.worksites.isEmpty else {
            answered = nil
            return
        }
        let next = FolderWorksites(
            machineID: machineID, folder: folder, branch: answer.branch, offers: answer.worksites)
        guard next != answered else { return }
        answered = next
        chosenWorksite = next.defaultChoice
    }

    /// worksitesKey is what the worksites depend on, for the screen to ask them again as it changes.
    var worksitesKey: WorksitesKey {
        WorksitesKey(machineID: machineID, folder: folder, isConnected: isMachineConnected)
    }

    /// askWorksites asks the machine of the session, while it is connected, which worksites its
    /// providers would prepare for the folder chosen, which may take it seconds: the line shows them
    /// once it told. A machine that cannot tell, or a service older than the worksites, leaves none:
    /// the session works where the machine decides.
    public func askWorksites(in store: Store) async {
        guard let machineID, let folder, isMachineConnected else { return }
        guard let answer = try? await store.inspectFolder(folder, on: machineID, worksites: true) else { return }
        take(answer, machineID: machineID, folder: folder)
    }

    /// reset empties the model for the next new session, keeping the machine and the folder, and
    /// what its machine told of the worksites of the folder.
    public func reset() {
        text = ""
        model = nil
        effort = nil
        permissionMode = nil
        sentText = nil
        sentAt = nil
        failure = nil
        attachments.remove(attachments.images)
        phase = .composing
        chosenWorksite = answered?.defaultChoice
    }
}

/// NewSessionError is why a new session did not start.
public enum NewSessionError: Error, Equatable {
    /// timedOut says the service did not answer in time.
    case timedOut
}
