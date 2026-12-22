import FeatureTesting
import Foundation
import Kit
import Testing

@testable import FeatureCore

private func task(_ id: String, under parent: String = "", folders: [String] = []) -> Hubloo_V1_Task {
    .with {
        $0.id = id
        $0.parentID = parent
        $0.spaceID = "spc_1"
        $0.title = "Title \(id)"
        $0.folders = folders.map { path in
            .with {
                $0.name = FolderPath.name(of: path) ?? ""
                $0.path = path
            }
        }
    }
}

private func session(_ title: String, of taskID: String) -> Hubloo_V1_Session {
    .with {
        $0.id = "ses_1"
        $0.title = title
        $0.taskID = taskID
        $0.taskRole = .chat
        $0.cwd = "/dev/api"
    }
}

private let tasks = [
    task("share"), task("dev", under: "share", folders: ["/dev/app"]),
    task("routes", under: "dev", folders: ["/dev/api"]), task("alone"),
]

/// What the lists of the chats write where the folder of a chat stands.
@Suite struct TaskLookupTests {
    private let lookup = TaskLookup(
        spaces: [
            .with {
                $0.id = "spc_1"
                $0.name = "Work"
            }
        ], trees: [TaskTree(tasks)])

    @Test func namesTheTaskAfterWhatItBelongsTo() {
        #expect(lookup.place(of: session("Look at the traffic", of: "dev")) == "Title share › Title dev")
        #expect(lookup.place(of: session("Conductor", of: "alone")) == "Title alone")
    }

    @Test func leavesOutTheNameTheChatAlreadyHasAsItsTitle() {
        #expect(lookup.place(of: session("Title routes", of: "routes")) == "Title share › Title dev")
        #expect(lookup.place(of: session("Title alone", of: "alone")) == "Work", "a task at the top leaves its space")
    }

    @Test func aChatWithoutATitleNamesItsTask() {
        #expect(lookup.place(of: session("", of: "dev")) == "Title share › Title dev")
    }

    @Test func aSessionWithoutAKnownTaskKeepsItsFolder() {
        #expect(lookup.place(of: session("Auth", of: "")) == nil)
        #expect(lookup.place(of: session("Auth", of: "gone")) == nil)
        let ordinary = SessionPresentation.summary(of: session("Auth", of: "gone"), now: .now, tasks: lookup)
        #expect(ordinary.task == nil)
        #expect(ordinary.folder == "api")
        let chat = SessionPresentation.summary(of: session("Auth", of: "dev"), now: .now, tasks: lookup)
        #expect(chat.task == "Title share › Title dev")
        #expect(chat.title == "Auth")
    }
}

/// The orange dot of a chat is for the user: the agents of a task end their turns for each other.
@Suite struct TaskAgentStatusTests {
    private func session(_ role: Hubloo_V1_TaskRole, asks: Bool = false) -> Hubloo_V1_Session {
        .with {
            $0.taskID = "dev"
            $0.taskRole = role
            $0.state = .waiting
            $0.unread = true
            if asks { $0.pendingPermissions = [.with { $0.requestID = "r" }] }
        }
    }

    @Test func anAgentThatRestsWaitsForNobody() {
        for role in [Hubloo_V1_TaskRole.orchestrator, .worker, .reviewer] {
            #expect(SessionPresentation.status(of: session(role)) == nil)
            #expect(
                SessionPresentation.status(of: session(role, asks: true)) == .unread,
                "a permission is asked of the user")
        }
        #expect(SessionPresentation.status(of: session(.chat)) == .unread)
    }

    @Test func itsTaskWaitingForTheUserLightsIt() {
        let blocked = TaskLookup(waiting: WaitingTasks(blocked: ["dev": "Dev"]))
        #expect(SessionPresentation.status(of: session(.worker), tasks: blocked) == .unread)
        let ready = TaskLookup(waiting: WaitingTasks(toReview: ["dev": "Dev"]))
        #expect(SessionPresentation.status(of: session(.orchestrator), tasks: ready) == .unread)
        #expect(SessionPresentation.status(of: session(.reviewer), tasks: ready) == nil)
    }
}

/// The task a new session carries, and the last column of the window.
@MainActor @Suite struct TaskChatTests {
    private let chat = TaskChat(task: SessionTask(id: "dev"), machineID: "mac", folder: "/dev/app")

    private func board() async -> TaskBoard {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        transport.on("GET", "/v1/spaces/spc_1/tasks", answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = tasks })
        let store = await Store.connected(machine: "mac", transport: transport)
        store.followTasks(of: "mac")
        await eventually("the tasks") { store.tasks.tree(of: "spc_1") != nil }
        return store.tasks
    }

    @Test func aNewChatStartsInTheFirstFolderOfItsTask() async {
        let board = await board()
        #expect(TaskChat.new(of: "dev", in: board) == chat)
        #expect(TaskChat.new(of: "share", in: board)?.folder == "/dev/app", "a folder of a sub-task is one of its own")
        #expect(TaskChat.new(of: "alone", in: board)?.folder == nil)
        #expect(TaskChat.new(of: "gone", in: board) == nil)
    }

    @Test func theSmallChatWorksInAFolderWhateverTheTask() async {
        let board = await board()
        let small = TaskChat.small(of: "dev", in: board, home: "/Users/me")
        #expect(small?.task == SessionTask(id: "dev", role: .panel))
        #expect(small?.folder == "/dev/app")
        #expect(small?.isSmall == true)
        #expect(TaskChat.small(of: "alone", in: board, home: "/Users/me")?.folder == "/Users/me")
    }

    @Test func theAppOpensTheChatsOfTheUserAlone() async {
        let board = await board()
        func opening(_ role: Hubloo_V1_TaskRole, of taskID: String) -> TaskOpening? {
            TaskOpening(
                of: .with {
                    $0.taskID = taskID
                    $0.taskRole = role
                }, in: board)
        }
        #expect(opening(.chat, of: "share") == TaskOpening(title: "Title share", folders: ["app", "api"]))
        #expect(opening(.chat, of: "gone") == nil, "a task the app does not know")
        #expect(opening(.unspecified, of: "") == nil)
        for role in [Hubloo_V1_TaskRole.panel, .orchestrator, .worker, .reviewer] {
            #expect(opening(role, of: "share") == nil, "\(role)")
        }
    }

    @Test func aChatWhoseAgentStartedOnItsOwnOpensWithoutAQuestion() async {
        let board = await board()
        let session = Hubloo_V1_Session.with {
            $0.taskID = "share"
            $0.taskRole = .chat
            $0.taskStart = .intention
        }
        let brief = TaskOpening(title: "Title share", folders: ["app", "api"], asks: false)
        #expect(TaskOpening(of: session, in: board) == brief)
    }

    @Test func twoPressesOnTheBriefAreOneChat() async throws {
        let board = await board()
        let navigation = Navigation()
        navigation.tasks.isShown = true
        navigation.startIntention(of: "dev", in: board)
        let chat = try #require(navigation.newSessionTask)
        #expect(chat.task.start == .intention)
        #expect(chat.task.role == .chat)
        #expect(chat.task.language == Bundle.main.preferredLocalizations.first)
        #expect(chat.folder == "/dev/app")
        #expect(!navigation.tasks.isShown)

        navigation.startIntention(of: "dev", in: board)
        #expect(navigation.newSessionTask == chat)
        navigation.tasks.isShown = true
        navigation.startIntention(of: "dev", in: board)
        #expect(navigation.newSessionTask == chat, "back on the page before the service answered, it is the same")

        navigation.endStart(of: chat)
        navigation.tasks.isShown = true
        navigation.startIntention(of: "dev", in: board)
        #expect(navigation.newSessionTask != chat, "the service answered: the next press asks for another")
        navigation.startIntention(of: "gone", in: board)
        #expect(navigation.newSessionTask?.task.id == "dev", "a task that left starts nothing")
    }

    @Test func aRefusalGoesBackToThePageUnlessTheUserLeft() async throws {
        let board = await board()
        let navigation = Navigation()
        navigation.tasks.openSpace("spc_1")
        navigation.tasks.open("dev")
        navigation.startIntention(of: "dev", in: board)
        let chat = try #require(navigation.newSessionTask)

        navigation.refuseStart(of: chat, saying: "No")
        #expect(navigation.tasks.isShown)
        #expect(navigation.tasks.place == .task("dev"))
        #expect(navigation.tasks.failure == "No")
        #expect(navigation.newSessionTask == nil)

        navigation.startIntention(of: "dev", in: board)
        navigation.open("ses_2")
        navigation.refuseStart(of: chat, saying: "No")
        #expect(!navigation.tasks.isShown, "the user reads another chat")
        #expect(navigation.selectedSessionID == "ses_2")
    }

    @Test func theNewSessionForgetsItsTaskOnceAnotherPlaceOpens() {
        let navigation = Navigation(selection: .session("ses_1"))
        navigation.tasks.isShown = true

        navigation.startNewSession(for: chat)
        #expect(navigation.selection == .newSession)
        #expect(!navigation.tasks.isShown, "the new session takes the place of the page")
        #expect(navigation.newSessionTask == chat)

        navigation.open("ses_2")
        #expect(navigation.newSessionTask == nil, "its message created a session, or another opened")
        navigation.startNewSession(for: chat)
        navigation.startNewSession()
        #expect(navigation.newSessionTask == nil, "⌘N asks for an ordinary session")
        navigation.startNewSession(for: chat)
        navigation.tasks.isShown = true
        #expect(navigation.newSessionTask == nil)
    }

    @Test func theLastColumnFollowsWhatTheWindowShows() {
        let navigation = Navigation(selection: .session("ses_1"))
        #expect(navigation.sideColumn == .inspector)
        navigation.tasks.isShown = true
        #expect(navigation.sideColumn == nil, "a board has none")
        navigation.tasks.open("dev")
        #expect(navigation.sideColumn == .taskChat("dev"))
        #expect(navigation.canToggleInspector)
        navigation.tasks.openArtefacts(of: "dev")
        #expect(navigation.sideColumn == nil)
        navigation.tasks.openIntention(of: "dev")
        #expect(navigation.sideColumn == nil)
        navigation.startNewSession()
        #expect(navigation.sideColumn == nil)
        navigation.startNewSession(for: chat)
        #expect(navigation.sideColumn == .inspector, "the one of its session to come: nothing moves as it opens")
        #expect(navigation.inspectedSessionID == nil)
    }

    @Test func theSmallChatAndTheInspectorHideApart() throws {
        let name = "com.hubloo.tests.tasks.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let navigation = Navigation(selection: .session("ses_1"), defaults: defaults)
        navigation.tasks.isShown = true
        navigation.tasks.open("dev")
        #expect(navigation.isSideColumnShown)

        navigation.toggleInspector()

        #expect(!navigation.isSideColumnShown)
        #expect(navigation.isInspectorShown, "the inspector of the chats keeps its own choice")
        #expect(InspectorCommand.of(navigation)?.isTaskChat == true)
        #expect(InspectorCommand.of(navigation)?.isShown == false)
        navigation.open("ses_1")
        #expect(navigation.isSideColumnShown)
        #expect(InspectorCommand.of(navigation)?.isTaskChat == false)
        #expect(!Navigation(defaults: defaults).tasks.isChatShown, "kept for the next launch")
    }

    @Test func aChatOpenedFromTheTasksLeadsBackToThem() async {
        let navigation = Navigation()
        navigation.tasks.isShown = true
        navigation.tasks.open("share")
        navigation.openFromTasks("ses_1")
        #expect(navigation.selection == .session("ses_1"))
        #expect(!navigation.tasks.isShown)

        #expect(navigation.returnToTasks(from: "ses_1", after: .seconds(60)))
        navigation.stayInChat()
        #expect(navigation.tasks.returning == nil, "a second press starts the rewind instead")
        #expect(navigation.returnToTasks(from: "ses_1", after: .zero))

        await eventually("the tasks") { navigation.tasks.isShown }
        #expect(navigation.tasks.place == .task("share"), "where the user was")
    }

    @Test func aChatOpenedFromElsewhereLeadsNowhere() {
        let navigation = Navigation()
        navigation.openFromTasks("ses_1")
        navigation.open("ses_2")
        #expect(!navigation.returnToTasks(from: "ses_2", after: .zero))
        navigation.open("ses_1")
        #expect(!navigation.returnToTasks(from: "ses_1", after: .zero), "opened from the lists of the chats since")
        navigation.openFromTasks("ses_1")
        navigation.tasks.isShown = true
        navigation.tasks.isShown = false
        #expect(!navigation.returnToTasks(from: "ses_1", after: .zero), "the switch went back already")
    }

    @Test func backFromTheIntentionIsItsTask() {
        let place = TaskNavigation()
        place.openSpace("spc_1")
        place.open("dev")
        place.openIntention(of: "dev")
        #expect(place.place.isIntention)
        #expect(place.place.taskID == "dev")
        #expect(place.level(in: TaskTree(tasks)) == "dev", "the sidebar stays on the sub-tasks")
        #expect(place.back(in: TaskTree(tasks)))
        #expect(place.place == .task("dev"))
    }
}
