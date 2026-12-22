import AppKit
import DesignSystem
import FeatureCore
import Kit
import Testing

@testable import Shell

private func session(_ id: String, _ role: Hubloo_V1_TaskRole = .unspecified, of taskID: String = "")
    -> Hubloo_V1_Session
{
    var session = PreviewFixtures.session(id, "Title \(id)", cwd: "/dev/api", state: .done)
    session.taskID = taskID
    session.taskRole = role
    return session
}

/// The small chat beside the page of a task and the new chat of a task, in the main window. SwiftUI
/// edits the fields of all its windows with one field editor: these tests run one at a time.
@MainActor @Suite(.serialized) struct TaskChatWindowTests {
    @Test func thePageKeepsTheKeysUntilTheUserWritesInTheSmallChat() async throws {
        let app = await TaskWindow()
        app.navigation.tasks.open("dev")
        try await app.settle { $0.fields.count == 1 }
        try await app.holds { $0.window.firstResponder as? InputTextView == nil }
        #expect(app.navigation.tasks.place == .task("dev"))
    }

    @Test func theFirstMessageMakesTheSmallChatOfTheTask() async throws {
        let app = await TaskWindow()
        app.transport.on(
            "POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "small" })
        app.navigation.tasks.open("dev")
        try await app.settle { $0.fields.count == 1 }

        try app.send("Shorten the description")

        try await app.settle { $0.created.count == 1 }
        let request = try #require(app.created.first)
        #expect(request.taskID == "dev")
        #expect(request.taskRole == .panel)
        #expect(request.cwd == "/dev/app", "the first folder of the task")
        #expect(request.settings.hasWorksite)
        #expect(request.settings.worksite.isEmpty)
        #expect(app.navigation.tasks.place == .task("dev"), "the page stays")
        #expect(app.navigation.tasks.isShown)
        app.stream.connection.pushSession(session("small", .panel, of: "dev"), seq: 1)
        try await app.settle { $0.conversations == 1 }
        #expect(app.settings.settings.folders.folders.isEmpty, "it brings no folder into the list of the user")
        #expect(app.store.sessions().isEmpty, "no list shows it")
    }

    @Test func theSmallChatSaysWhatItIsForBeforeItsFirstMessageAndAfter() async throws {
        let app = await TaskWindow()
        app.transport.on(
            "POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "small" })
        app.navigation.tasks.open("dev")
        // Over the start of the conversation, once the column slid in.
        let start = app.window.frame.width - ColumnLayout.taskChatDefault + Spacing.chatSide
        try await app.settle { $0.marks[.taskChatTitle]?.minX == start }
        let title = try #require(app.marks[.taskChatTitle])
        let toggle = try #require(app.marks[.inspectorToggle])
        #expect(abs(title.midY - toggle.midY) <= 0.5, "on the line of its button: \(title), \(toggle)")
        #expect(title.maxX <= toggle.minX - Spacing.s)

        try app.send("Shorten the description")
        try await app.settle { $0.created.count == 1 }
        app.stream.connection.pushSession(session("small", .panel, of: "dev"), seq: 1)
        try await app.settle { $0.conversations == 1 && $0.marks[.conversation] != nil }

        #expect(app.marks[.taskChatTitle] == title, "it stays still as the chat takes over")
        #expect(app.marks[.inspectorToggle] == toggle)
        #expect(try #require(app.marks[.conversation]).minY >= title.maxY)
        app.navigation.open("small")
        try await app.settle { $0.marks[.chatTitle] != nil && $0.marks[.taskChatTitle] == nil }
    }

    @Test func whatIsWrittenInTheSmallChatWaitsForItsPage() async throws {
        let app = await TaskWindow()
        app.navigation.tasks.open("dev")
        try await app.settle { $0.fields.count == 1 }
        try app.write("Half a thought")
        try await app.settle { $0.fields.first?.string == "Half a thought" }

        app.navigation.tasks.openIntention(of: "dev")
        try await app.settle { $0.fields.isEmpty }
        app.navigation.tasks.open("share")
        try await app.settle { $0.fields.first?.string == "" }
        app.navigation.tasks.open("dev")

        try await app.settle { $0.fields.first?.string == "Half a thought" }
    }

    @Test func theSmallChatOfAnotherTaskNeverShows() async throws {
        let app = await TaskWindow(sessions: [session("small", .panel, of: "dev"), session("s1")])
        app.navigation.tasks.open("dev")
        try await app.settle { $0.conversations == 1 }
        app.navigation.tasks.open("share")
        try await app.settle { $0.conversations == 0 && $0.fields.count == 1 }
        app.navigation.toggleInspector()
        try await app.settle { $0.fields.isEmpty }
        app.navigation.open("s1")
        try await app.settle { $0.conversations == 1 }
        #expect(app.navigation.isInspectorShown, "the inspector of the chats is another choice")
    }

    @Test func aNewChatOfATaskCreatesItsSession() async throws {
        let app = await TaskWindow()
        app.transport.on(
            "POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "chat" })
        app.navigation.tasks.open("dev")
        app.navigation.startNewSession(for: TaskChat.new(of: "dev", in: app.store.tasks))
        try await app.settle { $0.window.firstResponder is InputTextView }

        try app.send("Cut it in two")

        try await app.settle { $0.created.count == 1 }
        let request = try #require(app.created.first)
        #expect(request.taskID == "dev")
        #expect(request.taskRole == .chat)
        #expect(request.cwd == "/dev/app")
        #expect(!request.settings.hasWorksite, "where any session of the folder would work")
        app.stream.connection.pushSession(session("chat", .chat, of: "dev"), seq: 1)
        try await app.settle { $0.navigation.selectedSessionID == "chat" && $0.conversations == 1 }
        #expect(app.navigation.newSessionTask == nil)
    }

    @Test func theFirstMessageOfAChatOfATaskMovesNothingElse() async throws {
        let app = await TaskWindow()
        app.transport.on(
            "POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "chat" })
        app.transport.on(
            "GET", "/v1/sessions/chat/items",
            answer: Hubloo_V1_ListItemsResponse.with {
                $0.items = [
                    .with {
                        $0.id = "itm_1"
                        $0.sessionID = "chat"
                        $0.position = 1
                        $0.userMessage.text = "Cut it in two"
                    }
                ]
            })
        app.navigation.tasks.open("dev")
        try await app.settle { $0.fields.count == 1 }
        app.navigation.startNewSession(for: TaskChat.new(of: "dev", in: app.store.tasks))
        try await app.settle { $0.marks[.chatTitle] != nil && $0.window.firstResponder is InputTextView }
        try await app.holds { $0.conversations == 0 && $0.fields.count == 1 }
        let title = try #require(app.marks[.chatTitle])
        let field = try #require(app.fieldFrame)
        #expect(app.marks[.inspectorToggle] != nil, "the column of its session to come is there")

        try app.send("Cut it in two")
        try await app.settle { $0.created.count == 1 }
        app.stream.connection.pushSession(session("chat", .chat, of: "dev"), seq: 1)
        try await app.settle { $0.conversations == 1 && $0.fields.count == 1 && $0.rows.count == 2 }

        #expect(app.rows == ["We are on the task Title dev, in app.\nWhat do you want to do?", "Cut it in two"])
        let after = try #require(app.marks[.chatTitle])
        #expect(abs(after.minX - title.minX) <= 0.5)
        #expect(abs(after.midY - title.midY) <= 0.5)
        #expect(app.fieldFrame == field)
    }

    @Test func escapeInAChatOpenedFromATaskComesBackToIt() async throws {
        let app = await TaskWindow(sessions: [session("chat", .worker, of: "dev")])
        app.navigation.tasks.open("share")
        app.navigation.openFromTasks("chat")
        try await app.settle { $0.window.firstResponder is InputTextView }

        try app.write("Half a thought")
        try app.escape()
        try await Task.sleep(for: .milliseconds(600))
        try await app.holds { !$0.navigation.tasks.isShown }
        let field = try #require(app.fields.first)
        #expect(field.string == "Half a thought", "what is written keeps the reader in the chat")
        field.insertText("", replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        try app.escape()

        try await app.settle { $0.navigation.tasks.isShown }
        #expect(app.navigation.tasks.place == .task("share"))
    }
}

@Suite struct TaskChatToggleTests {
    @Test func theButtonNamesTheColumnItHides() {
        #expect(InspectorToggle.help(isShown: true, isTaskChat: true) == "Hide chat (⌥⌘I)")
        #expect(InspectorToggle.help(isShown: false, isTaskChat: true) == "Show chat (⌥⌘I)")
        #expect(InspectorToggle.menuTitle(isShown: true, isTaskChat: true) == "Hide Chat")
        #expect(InspectorToggle.menuTitle(isShown: false, isTaskChat: true) == "Show Chat")
    }
}

/// TaskWindow is the main window on the tasks of a service, off every screen and never ordered in,
/// which says it takes the keys as the window in front does.
@MainActor private final class TaskWindow {
    let transport = FakeTransport()
    let stream = ScriptedStreamTransport()
    let store: Store
    let navigation = Navigation()
    let settings = PreviewFixtures.settingsModel()
    let window: NSWindow
    private let host: NSView
    private let probe = TitleBarProbe()

    private final class KeyWindow: OffscreenWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    /// The tasks of the space: share, which holds dev, in its folder.
    private static let tasks: [Hubloo_V1_Task] = [("share", ""), ("dev", "share")].map { id, parent in
        .with {
            $0.id = id
            $0.title = "Title \(id)"
            $0.spaceID = "spc_1"
            $0.parentID = parent
            if id == "dev" {
                $0.folders = [
                    .with {
                        $0.name = "app"
                        $0.path = "/dev/app"
                    }
                ]
            }
        }
    }

    init(sessions: [Hubloo_V1_Session] = []) async {
        let machineID = PreviewFixtures.machineID
        let tasks = Self.tasks
        transport.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        transport.on("GET", "/v1/spaces/spc_1/tasks", answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = tasks })
        for task in tasks {
            transport.on("GET", "/v1/tasks/\(task.id)", answer: Hubloo_V1_GetTaskResponse.with { $0.task = task })
        }
        transport.on("GET", "/v1/machine", answer: Hubloo_V1_GetMachineResponse.with { $0.machine.id = machineID })
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = sessions })
        let store = Store(snapshot: StoreSnapshot(machines: [machineID: .init(sessions: sessions)]))
        self.store = store
        // The machine is live: a session starts only on such a one.
        await store.connect(
            machine: machineID, client: ServiceClient(transport: LocalFakeTransport(transport)), transport: stream)
        store.followTasks(of: machineID)
        await eventually("the tasks") {
            store.tasks.tree(of: "spc_1") != nil && store.connectionState(of: machineID) == .live
        }
        // The scripted stream names no machine: the settings do, for the new sessions to offer it.
        try? settings.update {
            $0.machines = [
                MachineEntry(
                    id: machineID, name: "Mac", transport: .localSocket(path: "/tmp/hubloo"), importOffered: true)
            ]
        }
        navigation.tasks.isShown = true
        navigation.tasks.openSpace("spc_1")
        window = KeyWindow(size: CGSize(width: 1300, height: 800))
        let probe = probe
        host = NSHostingView(
            rootView: HublooWindow(secrets: InMemorySecretStore()) { id in
                ChatScreen(sessionID: id, store: store)
            } inspector: { id in
                InspectorScreen(sessionID: id, store: store)
            }
            .overlayPreferenceValue(LayoutMarks.self) { anchors in
                Color.clear.onGeometryChange(for: [LayoutMark: CGRect].self) { proxy in
                    anchors.mapValues { proxy[$0] }
                } action: {
                    probe.marks = $0
                }
            }
            .previewEnvironment(.light, store: store, settings: settings, navigation: navigation))
        window.contentView = host
    }

    /// The texts of the composers of the window.
    var fields: [InputTextView] { views { $0 as? InputTextView } }

    /// Where the views the tests read stand in the window.
    var marks: [LayoutMark: CGRect] { probe.marks }

    /// Where the text of the only composer of the window stands.
    var fieldFrame: CGRect? { fields.first.map { $0.convert($0.bounds, to: nil) } }

    /// What the rows of the conversation in view say, those that say something.
    var rows: [String] {
        views { $0 as? RowCanvas }.filter { !$0.isHidden }
            .sorted { $0.frame.minY < $1.frame.minY }
            .compactMap { $0.rowLayout.texts.first?.block.text.string }
    }

    /// How many conversations the window shows.
    var conversations: Int {
        views { String(describing: type(of: $0)) == "TranscriptDocument" ? $0 : nil }.count
    }

    /// The sessions the window asked the service for.
    var created: [Hubloo_V1_CreateSessionRequest] {
        transport.requests.filter { $0.method == "POST" && $0.path == "/v1/sessions" }
            .compactMap { try? Hubloo_V1_CreateSessionRequest(serializedBytes: $0.body) }
    }

    private func views<Found>(_ match: (NSView) -> Found?) -> [Found] {
        func find(_ view: NSView) -> [Found] { match(view).map { [$0] } ?? view.subviews.flatMap(find) }
        return find(host)
    }

    /// Types text in the only composer of the window.
    func write(_ text: String) throws {
        let field = try #require(fields.first)
        window.makeFirstResponder(field)
        field.insertText(text, replacementRange: field.selectedRange())
        host.layoutSubtreeIfNeeded()
    }

    /// Presses Escape in the only composer of the window.
    func escape() throws {
        try #require(fields.first).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    /// Types text in the only composer of the window, then sends it as Return does.
    func send(_ text: String) throws {
        try write(text)
        let field = try #require(fields.first)
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Lays the window out a few more passes, and checks that kept stays true all along.
    func holds(_ kept: (TaskWindow) -> Bool) async throws {
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
            try #require(kept(self))
        }
    }

    /// Lays the window out, the tasks of the main actor running between the passes as in the app,
    /// until done says so.
    func settle(until done: (TaskWindow) -> Bool) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
        await eventually("the window to settle") {
            if done(self) { return true }
            host.layoutSubtreeIfNeeded()
            return false
        }
        try #require(done(self))
    }
}
