import DesignSystem
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(
    _ id: String, cwd: String = "/dev/api", state: Hubloo_V1_SessionState = .done, unread: Bool = false,
    minutesAgo: Double = 0, createdMinutesAgo: Double? = nil
) -> Hubloo_V1_Session {
    PreviewFixtures.session(
        id, "Title \(id)", cwd: cwd, state: state, unread: unread, minutesAgo: minutesAgo,
        createdMinutesAgo: createdMinutesAgo, now: now)
}

@MainActor @Suite struct NavigationTests {
    @Test func stepsThroughTheSessionsOfTheSidebar() {
        let navigation = Navigation()
        navigation.visibleSessionIDs = ["a", "b", "c"]

        navigation.step(.next)
        #expect(navigation.selection == .session("a"))
        navigation.step(.next)
        navigation.step(.next)
        navigation.step(.next)
        #expect(navigation.selection == .session("c"))
        navigation.step(.previous)
        #expect(navigation.selection == .session("b"))
    }

    @Test func startsFromTheEndWhenTheOpenSessionIsNotListed() {
        #expect(Navigation.adjacent(to: nil, in: ["a", "b"], .previous) == "b")
        #expect(Navigation.adjacent(to: "z", in: ["a", "b"], .next) == "a")
        #expect(Navigation.adjacent(to: "a", in: [], .next) == nil)
    }

    @Test func leavesTheOpenSessionGoneForTheNextInTheSidebar() {
        let navigation = Navigation(selection: .session("b"))
        navigation.visibleSessionIDs = ["a", "b", "c"]

        navigation.leave("a")
        #expect(navigation.selection == .session("b"), "another session gone changes nothing")
        navigation.leave("b")
        #expect(navigation.selection == .session("c"))

        navigation.visibleSessionIDs = ["a"]
        navigation.leave("c")
        #expect(navigation.selection == .session("a"), "the sidebar dropped it first: its place is remembered")
        navigation.visibleSessionIDs = []
        navigation.leave("a")
        #expect(navigation.selection == .newSession)
    }

    @Test func choosesTheSuccessorOfASessionGone() {
        #expect(Navigation.successor(of: "b", in: ["a", "b", "c"], among: ["a", "b", "c"]) == "c")
        #expect(Navigation.successor(of: "c", in: ["a", "b", "c"], among: ["a", "b"]) == "b")
        #expect(Navigation.successor(of: "b", in: ["a", "b", "c"], among: ["a"]) == "a")
        #expect(Navigation.successor(of: "z", in: ["a", "b"], among: ["b"]) == "b")
        #expect(Navigation.successor(of: "a", in: ["a"], among: ["a"]) == nil)
    }

    @Test func staysOnTheNewSessionWithoutSessions() {
        let navigation = Navigation()
        navigation.step(.next)
        #expect(navigation.selection == .newSession)
    }

    @Test func focusingTheSearchOpensItsView() {
        let navigation = Navigation()
        navigation.focusSearch()
        navigation.focusSearch()
        #expect(navigation.sidebarMode == .search)
        #expect(navigation.searchFocusRequest == 2)
    }

    @Test func tellsTheOpenSession() {
        let navigation = Navigation()
        #expect(navigation.selectedSessionID == nil)
        navigation.open("a")
        #expect(navigation.selectedSessionID == "a")
        navigation.startNewSession()
        #expect(navigation.selection == .newSession)
    }
}

@Suite struct SessionPresentationTests {
    @Test(arguments: [
        (Hubloo_V1_SessionState.working, false, ActivityStatus?.some(.working)),
        (.starting, true, .working),
        (.waiting, true, .unread),
        (.done, true, .unread),
        (.done, false, .done),
        (.failed, false, .failed),
        (.interrupted, false, nil),
        (.waiting, false, nil),
    ])
    func showsTheStateAsAnIcon(state: Hubloo_V1_SessionState, unread: Bool, expected: ActivityStatus?) {
        #expect(SessionPresentation.status(of: session("s", state: state, unread: unread)) == expected)
    }

    @Test func aQuestionOfTheAgentWaitsToBeRead() {
        var waiting = session("s", state: .waiting)
        waiting.pendingPermissions = [.with { $0.requestID = "r" }]
        #expect(SessionPresentation.status(of: waiting) == .unread)
    }

    @Test func relaunchesWithTheSettingsOfTheAppOnlyAnImportedSessionWithoutAny() {
        var imported = session("s")
        imported.imported = true
        #expect(SessionPresentation.needsRelaunchSettings(imported))
        imported.settings.model = "claude-opus-5-5"
        #expect(!SessionPresentation.needsRelaunchSettings(imported))
        #expect(!SessionPresentation.needsRelaunchSettings(session("s")))
    }

    @Test func namesAnUntitledSession() {
        var untitled = session("s")
        untitled.title = "  "
        #expect(SessionPresentation.title(of: untitled) == "New session")
    }

    @Test func summarizesASession() {
        let summary = SessionPresentation.summary(of: session("s", minutesAgo: 14), now: now)
        #expect(summary.project == "api")
        #expect(summary.title == "Title s")
        #expect(summary.age == "14m")
        #expect(summary.status == .done)
    }

    @Test func summarizesTheGitStateOfASession() {
        var git = Hubloo_V1_GitState()
        git.sessionID = "s"
        git.isRepo = true
        git.root = "/dev/api"
        git.branch = "feat/auth"
        git.added = 48
        git.removed = 24
        let summary = SessionPresentation.summary(
            of: session("s"), now: now, lookup: ProjectLookup(gitStates: ["s": git]))
        #expect(summary.project == "api")
        #expect(summary.branch == "feat/auth")
        #expect(summary.added == 48)
        #expect(summary.removed == 24)
    }

    @Test func summarizesThePullRequestOfTheBranch() {
        var git = Hubloo_V1_GitState()
        git.sessionID = "s"
        git.isRepo = true
        git.branch = "feat/auth"
        let cases: [(Hubloo_V1_PullRequestState, PullRequestState?)] = [
            (.open, .open), (.draft, .draft), (.merged, .merged), (.closed, .closed), (.unspecified, nil),
            (.UNRECOGNIZED(9), nil),
        ]
        for (state, want) in cases {
            git.pullRequest = .with {
                $0.number = 7
                $0.state = state
                $0.checks = .failed
            }
            let summary = SessionPresentation.summary(
                of: session("s"), now: now, lookup: ProjectLookup(gitStates: ["s": git]))
            #expect(summary.pullRequest == want)
        }
        git.clearPullRequest()
        #expect(SessionPresentation.pullRequest(of: git) == nil)
    }

    @Test func aSessionWithoutGitHasNoBranchNorChanges() {
        let summary = SessionPresentation.summary(of: session("s"), now: now)
        #expect(summary.pullRequest == nil)
        #expect(summary.branch == nil)
        #expect(summary.added == 0 && summary.removed == 0)
    }

    @Test func aSessionWithoutFolderHasNoProject() {
        #expect(SessionPresentation.summary(of: session("s", cwd: ""), now: now).project == nil)
    }
}

@Suite struct ManualOrderingTests {
    private func ordered(_ sessions: [Hubloo_V1_Session], _ order: [String]) -> [String] {
        ManualOrdering.ordered(sessions, order: order, id: \.id, created: \.creation).map(\.id)
    }

    @Test func putsTheNewItemsOnTopTheNewestFirst() {
        let sessions = [
            session("old", createdMinutesAgo: 60), session("a", createdMinutesAgo: 30),
            session("new", createdMinutesAgo: 1), session("b", createdMinutesAgo: 90),
        ]
        #expect(ordered(sessions, ["b", "a"]) == ["new", "old", "b", "a"])
    }

    @Test func neverMovesAnItemThatChanges() {
        let before = [session("a", minutesAgo: 30), session("b", minutesAgo: 20)]
        let after = [session("a", minutesAgo: 0), session("b", minutesAgo: 20)]
        #expect(ordered(before, ["b", "a"]) == ordered(after, ["b", "a"]))
    }

    @Test func movesWhatTheUserDrags() {
        let order = ManualOrdering.moving(
            ["a", "b", "c"], fromOffsets: IndexSet(integer: 2), toOffset: 0, order: ["b", "offline", "a"])
        #expect(order == ["c", "a", "b", "offline"])
    }

    @Test(arguments: [
        (IndexSet(integer: 0), 2, ["b", "a", "c"]),
        (IndexSet(integer: 0), 3, ["b", "c", "a"]),
        (IndexSet([0, 1]), 3, ["c", "a", "b"]),
        (IndexSet(integer: 1), 1, ["a", "b", "c"]),
    ])
    func movesLikeAList(offsets: IndexSet, destination: Int, expected: [String]) {
        var items = ["a", "b", "c"]
        items.move(fromOffsets: offsets, toOffset: destination)
        #expect(items == expected)
    }
}

@MainActor @Suite struct SettingsSupportTests {
    @Test func recordsTheFirstRelaunchOfASession() {
        let settings = PreviewFixtures.settingsModel()
        let first = Date(timeIntervalSince1970: 1_000)

        settings.recordRelaunch(of: "ses_1", at: first)
        settings.recordRelaunch(of: "ses_1", at: first.addingTimeInterval(60))

        #expect(settings.settings.order.relaunches == ["ses_1": first])
    }

    @Test func readsTheAvatarOfAProfile() {
        var profile = Profile()
        profile.avatar = MascotStyle(mascot: .robot, background: .blue, color: .yellow)
        #expect(profile.mascotID == "robot")
        #expect(profile.backgroundColorID == "blue")
        #expect(profile.mascotColorID == "yellow")
        profile.mascotID = "unknown"
        #expect(profile.avatar.mascot == MascotStyle.standard.mascot)
    }

    @Test func bindsASettingToTheModel() {
        let model = PreviewFixtures.settingsModel(firstName: "")
        let binding = model.binding(\.appearance.animations)
        binding.wrappedValue = false
        #expect(model.settings.appearance.animations == false)
    }

    @Test func listsTheModelsTheMostCapableFirst() {
        let options = SettingChoices.modelOptions()
        #expect(options.first?.title == "Claude Code config", "the settings of Claude Code, not known yet")
        #expect(options.first?.section == "Claude Code config")
        #expect(options.dropFirst().prefix(3).map(\.title) == ["Fable 5", "Opus 5.5", "Opus 5"])
        #expect(options.filter { $0.id.isEmpty }.count == 1)
        #expect(options[1].section == "Claude")
        #expect(options[1].group == "Fable")
        #expect(SettingChoices.modelOptions(keeping: "custom").map(\.id).last == "custom")
        #expect(SettingChoices.modelOptions(keeping: "claude-opus-5").count == options.count)
        #expect(SettingChoices.modelTitle("custom") == "Custom")
        #expect(SettingChoices.modelTitle("claude-opus-5-5") == "Opus 5.5")
    }

    @Test func listsTheModesAutoFirst() {
        #expect(SettingChoices.modeOptions.map(\.title).first == "Auto")
        #expect(SettingChoices.modeOptions.count == Kit.PermissionMode.allCases.count)
        #expect(
            SettingChoices.effortOptions(current: "").dropFirst().map(\.title) == [
                "Low", "Medium", "High", "XHigh", "Max",
            ])
    }
}

@MainActor @Suite struct ManualOrderKeeperTests {
    @Test func findsTheArchivedSessionsOfTheOrder() {
        let sessions = [
            PreviewFixtures.session("a", "A", cwd: "/a", state: .done, archived: true, now: now),
            PreviewFixtures.session("b", "B", cwd: "/b", state: .done, now: now),
            PreviewFixtures.session("c", "C", cwd: "/c", state: .done, archived: true, now: now),
        ]
        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        #expect(ManualOrderKeeper.archivedInOrder(["a", "b", "offline"]) { byID[$0] } == ["a"])
        #expect(ManualOrderKeeper.archivedInOrder([]) { byID[$0] }.isEmpty)
    }

    @Test func dropsTheSessionsTheStoreHoldsArchived() async throws {
        let archived = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, archived: true, now: now)
        let kept = PreviewFixtures.session("b", "B", cwd: "/b", state: .done, now: now)
        let store = Store(snapshot: StoreSnapshot(machines: ["m": .init(sessions: [archived, kept])]))
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.order.sessions = ["a", "b", "offline"] }

        let keeper = Task { await ManualOrderKeeper.run(store: store, settings: settings) }
        for _ in 0..<100 where settings.settings.order.sessions.contains("a") {
            await Task.yield()
        }
        keeper.cancel()

        #expect(settings.settings.order.sessions == ["b", "offline"])
    }

    @Test func dropsASessionArchivedOnceItRuns() async throws {
        let kept = PreviewFixtures.session("b", "B", cwd: "/b", state: .done, now: now)
        let store = Store(snapshot: StoreSnapshot(machines: ["m": .init(sessions: [kept])]))
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [kept] })
        let stream = ScriptedStreamTransport()
        await store.connect(machine: "m", client: ServiceClient(transport: transport), transport: stream)
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.order.sessions = ["b", "c"] }

        let keeper = Task { await ManualOrderKeeper.run(store: store, settings: settings) }
        var archived = kept
        archived.archived = true
        stream.connection.pushSession(archived, seq: 1)
        for _ in 0..<1_000 where settings.settings.order.sessions.contains("b") {
            await Task.yield()
        }
        keeper.cancel()
        await store.disconnect(machine: "m")

        #expect(settings.settings.order.sessions == ["c"])
    }

    @Test func dropsASessionTheCacheRestoresArchived() async throws {
        let archived = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, archived: true, now: now)
        let cache = FixedCache(snapshot: StoreSnapshot(machines: ["m": .init(sessions: [archived])]))
        let store = Store(cache: cache)
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.order.sessions = ["a", "b"] }

        let keeper = Task { await ManualOrderKeeper.run(store: store, settings: settings) }
        await Task.yield()
        await store.restoreCache()
        for _ in 0..<1_000 where settings.settings.order.sessions.contains("a") {
            await Task.yield()
        }
        keeper.cancel()

        #expect(settings.settings.order.sessions == ["b"])
    }

    @Test func dropsAnArchivedSessionTheOrderGains() async throws {
        let archived = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, archived: true, now: now)
        let store = Store(snapshot: StoreSnapshot(machines: ["m": .init(sessions: [archived])]))
        let settings = PreviewFixtures.settingsModel()

        let keeper = Task { await ManualOrderKeeper.run(store: store, settings: settings) }
        await Task.yield()
        try settings.update { $0.order.sessions = ["b", "a"] }
        for _ in 0..<1_000 where settings.settings.order.sessions.contains("a") {
            await Task.yield()
        }
        keeper.cancel()

        #expect(settings.settings.order.sessions == ["b"])
    }
}

/// FixedCache holds one snapshot and writes nothing.
private struct FixedCache: Cache {
    let snapshot: StoreSnapshot

    func load() async -> StoreSnapshot { snapshot }
    func write(_ batch: CacheBatch) async throws {}
    func wipe() async throws {}
}
