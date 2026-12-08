import FeatureTesting
import Foundation
import Kit
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(_ id: String, archived: Bool = false, minutesAgo: Double = 0) -> Hubloo_V1_Session {
    PreviewFixtures.session(
        id, "Title \(id)", cwd: "/dev/api", state: .done, archived: archived, minutesAgo: minutesAgo, now: now)
}

/// The session open once it leaves the sidebar: deleted, gone with its machine, or archived.
@MainActor @Suite struct NavigationLeaveTests {
    @Test func leavesTheOpenSessionArchivedForTheMostRecentOfTheSidebar() {
        var held = sessionsByID([
            session("a", minutesAgo: 30), session("b", minutesAgo: 1), session("c", minutesAgo: 5),
        ])
        let navigation = Navigation(selection: .session("b"))
        navigation.visibleSessionIDs = ["a", "b", "c"]

        navigation.follow(archiving("a", in: &held)) { held[$0] }
        #expect(navigation.selection == .session("b"), "another session archived changes nothing")
        navigation.follow(archiving("b", in: &held)) { held[$0] }
        #expect(navigation.selection == .session("c"), "the most recent of the others, archived ones passed over")
        navigation.follow(archiving("c", in: &held)) { held[$0] }
        #expect(navigation.selection == .newSession, "none left")
    }

    @Test func leavesTheOpenSessionDeletedForTheMostRecentOfTheSidebar() {
        var held = sessionsByID([
            session("a", minutesAgo: 30), session("b", minutesAgo: 1), session("c", minutesAgo: 5),
        ])
        let navigation = Navigation(selection: .session("c"))
        navigation.visibleSessionIDs = ["a", "b", "c"]

        let deleted = SessionChange(machineID: "m", previous: held.removeValue(forKey: "c"), current: nil, live: true)
        navigation.follow(deleted) { held[$0] }
        #expect(navigation.selection == .session("b"))

        navigation.visibleSessionIDs = ["a"]
        let gone = SessionChange(machineID: "m", previous: held.removeValue(forKey: "b"), current: nil, live: false)
        navigation.follow(gone) { held[$0] }
        #expect(navigation.selection == .session("a"), "the sidebar dropped it first")

        navigation.visibleSessionIDs = []
        let last = SessionChange(machineID: "m", previous: held.removeValue(forKey: "a"), current: nil, live: true)
        navigation.follow(last) { held[$0] }
        #expect(navigation.selection == .newSession)
    }

    @Test func staysOnAnArchivedSessionOpenedFromTheSearch() {
        let archived = session("z", archived: true)
        let held = sessionsByID([session("a"), archived])
        let navigation = Navigation(selection: .session("z"))
        navigation.visibleSessionIDs = ["a"]

        navigation.follow(SessionChange(machineID: "m", previous: nil, current: archived, live: false)) { held[$0] }
        #expect(navigation.selection == .session("z"), "read on demand as it opens")
        var renamed = archived
        renamed.title = "Renamed"
        navigation.follow(SessionChange(machineID: "m", previous: archived, current: renamed, live: true)) {
            held[$0]
        }
        #expect(navigation.selection == .session("z"), "an archived session that changes")
    }

    @Test func staysOnTheOpenSessionTheServiceArchivedOnItsOwn() {
        var held = sessionsByID([session("a", minutesAgo: 30), session("b", minutesAgo: 1)])
        let navigation = Navigation(selection: .session("b"))
        navigation.visibleSessionIDs = ["a", "b"]

        navigation.follow(archiving("b", in: &held, automatically: true)) { held[$0] }

        #expect(navigation.selection == .session("b"), "the pull request merged under the reader")
    }

    @Test func forgetsWhatWasWrittenInTheComposerOfASessionTheUserIsDoneWith() {
        var held = sessionsByID([session("a"), session("b")])
        let navigation = Navigation(selection: .session("b"))
        navigation.visibleSessionIDs = ["a", "b"]
        navigation.composerDrafts.keep(ComposerDraft(text: "Pour a"), for: "a")
        navigation.composerDrafts.keep(ComposerDraft(text: "Pour b"), for: "b")

        navigation.follow(archiving("a", in: &held)) { held[$0] }

        #expect(navigation.composerDrafts.draft(of: "a") == nil, "archived by the user, though not open")
        #expect(navigation.composerDrafts.draft(of: "b")?.text == "Pour b")
    }

    @Test func choosesTheMostRecentSessionLeft() {
        let held = sessionsByID([
            session("a", minutesAgo: 30), session("b", minutesAgo: 5), session("c", minutesAgo: 5),
            session("d", archived: true),
        ])
        #expect(Navigation.mostRecent(of: ["a", "c", "b", "d", "gone"]) { held[$0] } == "b", "ties go by id")
        #expect(Navigation.mostRecent(of: ["a"]) { held[$0] } == "a")
        #expect(Navigation.mostRecent(of: ["d", "gone"]) { held[$0] } == nil)
    }

    @Test func leavesTheOpenSessionTheStoreSeesArchived() async {
        let sessions = [session("a", minutesAgo: 30), session("b", minutesAgo: 1), session("c", minutesAgo: 5)]
        let store = Store(snapshot: StoreSnapshot(machines: ["m": .init(sessions: sessions)]))
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = sessions })
        let stream = ScriptedStreamTransport()
        await store.connect(machine: "m", client: ServiceClient(transport: transport), transport: stream)
        let navigation = Navigation(selection: .session("b"))
        navigation.visibleSessionIDs = ["a", "b", "c"]
        let following = Task { await navigation.followRemovals(of: store) }
        await Task.yield()

        stream.connection.pushSession(archived(sessions[1]), seq: 1)
        await eventually("the reader to leave b") { navigation.selection != .session("b") }
        #expect(navigation.selection == .session("c"), "the most recent of the others")

        navigation.visibleSessionIDs = ["a", "c"]
        stream.connection.pushSession(archived(sessions[0]), seq: 2)
        stream.connection.pushSession(archived(sessions[2]), seq: 3)
        await eventually("the reader to leave c") { navigation.selection != .session("c") }
        following.cancel()
        await store.disconnect(machine: "m")

        #expect(navigation.selection == .newSession, "none left")
    }

    @Test func staysOnTheOpenSessionTheStoreSeesArchivedOnMerge() async {
        let sessions = [session("a", minutesAgo: 30), session("b", minutesAgo: 1), session("c", minutesAgo: 5)]
        let store = Store(snapshot: StoreSnapshot(machines: ["m": .init(sessions: sessions)]))
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = sessions })
        let stream = ScriptedStreamTransport()
        await store.connect(machine: "m", client: ServiceClient(transport: transport), transport: stream)
        let navigation = Navigation(selection: .session("b"))
        navigation.visibleSessionIDs = ["a", "b", "c"]
        let following = Task { await navigation.followRemovals(of: store) }
        await Task.yield()

        // Had the archive moved the reader, they would be on c, then on a once c is archived too.
        stream.connection.pushSession(archived(sessions[1], automatically: true), seq: 1)
        stream.connection.pushSession(archived(sessions[2]), seq: 2)
        await eventually("c archived") { store.session("c")?.archived == true }
        await letRun(turns: 50)
        let afterArchives = navigation.selection
        stream.connection.pushSession(
            .with {
                $0.id = "b"; $0.deleted = true
            }, seq: 3)
        await eventually("the reader to leave b") { navigation.selection != .session("b") }
        following.cancel()
        await store.disconnect(machine: "m")

        #expect(afterArchives == .session("b"), "the pull request merged under the reader")
        #expect(navigation.selection == .session("a"), "a deletion still moves the reader")
    }

    private func sessionsByID(_ sessions: [Hubloo_V1_Session]) -> [String: Hubloo_V1_Session] {
        Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    }

    private func archived(_ session: Hubloo_V1_Session, automatically: Bool = false) -> Hubloo_V1_Session {
        var archived = session
        archived.archived = true
        archived.archivedAutomatically = automatically
        return archived
    }

    /// archiving archives the session id of held, as the service does on its own when
    /// automatically, and returns the change the store tells.
    private func archiving(
        _ id: String, in held: inout [String: Hubloo_V1_Session], automatically: Bool = false
    ) -> SessionChange {
        let previous = held[id]
        held[id] = previous.map { archived($0, automatically: automatically) }
        return SessionChange(machineID: "m", previous: previous, current: held[id], live: true)
    }

    /// letRun lets the main actor run for turns of a millisecond, for a check that something does not
    /// happen.
    private func letRun(turns: Int) async {
        for _ in 0..<turns {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
}
