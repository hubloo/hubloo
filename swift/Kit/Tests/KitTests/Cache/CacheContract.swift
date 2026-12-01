import Foundation
import Testing

@testable import Kit

private func session(_ id: String, title: String = "") -> Hubloo_V1_Session {
    .with {
        $0.id = id
        $0.title = title
    }
}

private func item(_ id: String, at position: Int64, in sessionID: String = "ses_1") -> Hubloo_V1_Item {
    .with {
        $0.id = id
        $0.sessionID = sessionID
        $0.position = position
        $0.agentText = .with { $0.text = id }
    }
}

private func module(_ id: String, of sessionID: String = "ses_1") -> Hubloo_V1_ModuleState {
    .with {
        $0.moduleID = id
        $0.sessionID = sessionID
        $0.version = 1
    }
}

private func git(_ branch: String, of sessionID: String = "ses_1") -> Hubloo_V1_GitState {
    .with {
        $0.sessionID = sessionID
        $0.branch = branch
    }
}

private func project(_ id: String, name: String) -> Hubloo_V1_Project {
    .with {
        $0.id = id
        $0.name = name
    }
}

/// CacheContract is what every Cache does; the tests of each implementation run it with their
/// constructor, each check on a cache of its own.
struct CacheContract {
    let make: () async throws -> any Cache

    func run() async throws {
        let checks: [(any Cache) async throws -> Void] = [
            startsEmpty, holdsAMachineFromAReplacement, neverHoldsTheSettingsOfASession, appliesAnAmendment,
            dropsAnAmendmentOfAMachineItDoesNotHold, dropsAPageOfASessionItDoesNotHold,
            replacesWhatItHeldOfAMachine, forgetsAMachine, wipesEverything, keepsThePagesOpenedMostRecently,
            amendsThePageItHolds, dropsAPage, keepsTheSessionsOfEachMachineApart, holdsTheGitStatesAndTheProjects,
            holdsTheScopeOfAPage, dropsAPageAnAmendmentOfAnotherScopeReaches,
        ]
        for check in checks {
            try await check(make())
        }
    }

    /// A replacement of machine m1 holding ses_1 with a page of two items and a module, and ses_2
    /// without.
    private func replacement() -> CacheBatch {
        CacheBatch(machines: [
            "m1": .init(
                replaces: true, identity: "mch_1", cursor: 5, sessions: [session("ses_1"), session("ses_2")],
                itemPages: ["ses_1": .init(items: [item("itm_2", at: 2), item("itm_1", at: 1)], hasOlder: true)],
                modules: ["ses_1": [module("git")]])
        ])
    }

    private func startsEmpty(_ cache: any Cache) async throws {
        #expect(await cache.load().machines.isEmpty)
    }

    private func holdsAMachineFromAReplacement(_ cache: any Cache) async throws {
        try await cache.write(replacement())

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.identity == "mch_1")
        #expect(machine.cursor == 5)
        #expect(Set(machine.sessions.map(\.id)) == ["ses_1", "ses_2"])
        #expect(machine.items["ses_1"]?.map(\.id) == ["itm_1", "itm_2"])
        #expect(machine.items["ses_2"] == nil)
        #expect(machine.sessionsWithOlderItems == ["ses_1"])
        #expect(machine.modules["ses_1"]?.map(\.moduleID) == ["git"])
        #expect(machine.modules["ses_2"] == nil)
    }

    private func neverHoldsTheSettingsOfASession(_ cache: any Cache) async throws {
        var secret = session("ses_1")
        secret.settings = .with {
            $0.model = "model"
            $0.env = ["ANTHROPIC_API_KEY": "key"]
        }
        try await cache.write(CacheBatch(machines: ["m1": .init(replaces: true, sessions: [secret])]))

        let held = try #require(await cache.load().machines["m1"]?.sessions.first)
        #expect(!held.hasSettings)
    }

    private func appliesAnAmendment(_ cache: any Cache) async throws {
        try await cache.write(replacement())

        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(
                    identity: "mch_1b", cursor: 9, sessions: [session("ses_1", title: "renamed"), session("ses_3")],
                    removedSessions: ["ses_2"], itemPages: ["ses_3": .init(items: [item("itm_9", at: 9, in: "ses_3")])],
                    modules: ["ses_3": [module("ci", of: "ses_3")]])
            ]))

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.identity == "mch_1b")
        #expect(machine.cursor == 9)
        #expect(Set(machine.sessions.map(\.id)) == ["ses_1", "ses_3"])
        #expect(machine.sessions.first { $0.id == "ses_1" }?.title == "renamed")
        #expect(machine.items["ses_1"]?.count == 2)
        #expect(machine.items["ses_3"]?.map(\.id) == ["itm_9"])
        #expect(machine.sessionsWithOlderItems == ["ses_1"])
        #expect(machine.modules["ses_1"]?.map(\.moduleID) == ["git"])
        #expect(machine.modules["ses_3"]?.map(\.moduleID) == ["ci"])

        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(
                    itemPages: ["ses_1": .init(items: [item("itm_3", at: 3)])],
                    modules: ["ses_1": [module("ci"), module("pr")]])
            ]))
        let replaced = try #require(await cache.load().machines["m1"])
        #expect(replaced.items["ses_1"]?.map(\.id) == ["itm_3"])
        #expect(replaced.sessionsWithOlderItems.isEmpty)
        #expect(Set(replaced.modules["ses_1"]?.map(\.moduleID) ?? []) == ["ci", "pr"])
    }

    private func dropsAnAmendmentOfAMachineItDoesNotHold(_ cache: any Cache) async throws {
        try await cache.write(CacheBatch(machines: ["m2": .init(cursor: 4, sessions: [session("ses_4")])]))

        #expect(await cache.load().machines.isEmpty)
    }

    private func dropsAPageOfASessionItDoesNotHold(_ cache: any Cache) async throws {
        try await cache.write(replacement())

        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(
                    itemPages: ["ses_9": .init(items: [item("itm_1", at: 1, in: "ses_9")])],
                    modules: ["ses_9": [module("git", of: "ses_9")]])
            ]))

        let machine = await cache.load().machines["m1"]
        #expect(machine?.items["ses_9"] == nil)
        #expect(machine?.modules["ses_9"] == nil)
    }

    private func replacesWhatItHeldOfAMachine(_ cache: any Cache) async throws {
        try await cache.write(replacement())

        try await cache.write(
            CacheBatch(machines: ["m1": .init(replaces: true, cursor: 2, sessions: [session("ses_5")])]))

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.sessions.map(\.id) == ["ses_5"])
        #expect(machine.items.isEmpty)
        #expect(machine.sessionsWithOlderItems.isEmpty)
        #expect(machine.modules.isEmpty)
        #expect(machine.cursor == 2)
        #expect(machine.identity == "")
    }

    private func forgetsAMachine(_ cache: any Cache) async throws {
        try await cache.write(replacement())
        try await cache.write(CacheBatch(machines: ["m2": .init(replaces: true, cursor: 1)]))

        try await cache.write(CacheBatch(forgottenMachines: ["m1"]))

        #expect(Set(await cache.load().machines.keys) == ["m2"])
    }

    /// Expects the default limit of twenty pages.
    private func keepsThePagesOpenedMostRecently(_ cache: any Cache) async throws {
        let sessionIDs = (0...20).map { "ses_\($0)" }
        var pages: [String: CacheBatch.ItemPage] = [:]
        for (index, sessionID) in sessionIDs.enumerated() {
            pages[sessionID] = .init(
                items: [item("itm_\(index)", at: 1, in: sessionID)],
                openedAt: Date(timeIntervalSince1970: Double(1_000 + index)))
        }
        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(replaces: true, sessions: sessionIDs.map { session($0) }, itemPages: pages)
            ]))

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.items.count == 20)
        #expect(machine.items["ses_0"] == nil)
        #expect(machine.openedAt["ses_20"] == Date(timeIntervalSince1970: 1_020))

        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(itemPages: [
                    "ses_0": .init(
                        items: [item("itm_0", at: 1, in: "ses_0")], openedAt: Date(timeIntervalSince1970: 2_000))
                ])
            ]))

        let reopened = try #require(await cache.load().machines["m1"])
        #expect(reopened.items.count == 20)
        #expect(reopened.items["ses_0"]?.map(\.id) == ["itm_0"])
        #expect(reopened.items["ses_1"] == nil)
        #expect(reopened.sessions.count == 21)
    }

    private func amendsThePageItHolds(_ cache: any Cache) async throws {
        try await cache.write(replacement())

        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(itemPages: [
                    "ses_1": .init(
                        replaces: false, items: [item("itm_2", at: 2), item("itm_3", at: 3)], oldestPosition: 2,
                        openedAt: Date(timeIntervalSince1970: 3_000)),
                    "ses_2": .init(replaces: false, items: [item("itm_9", at: 9, in: "ses_2")]),
                ])
            ]))

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.items["ses_1"]?.map(\.id) == ["itm_2", "itm_3"])
        #expect(machine.sessionsWithOlderItems.isEmpty)
        #expect(machine.openedAt["ses_1"] == Date(timeIntervalSince1970: 3_000))
        #expect(machine.items["ses_2"] == nil)
    }

    private func dropsAPage(_ cache: any Cache) async throws {
        try await cache.write(replacement())

        try await cache.write(CacheBatch(machines: ["m1": .init(cursor: 6, droppedPages: ["ses_1"])]))

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.items.isEmpty)
        #expect(machine.sessionsWithOlderItems.isEmpty)
        #expect(machine.sessions.count == 2)
        #expect(machine.modules["ses_1"]?.count == 1)
        #expect(machine.cursor == 6)
    }

    private func keepsTheSessionsOfEachMachineApart(_ cache: any Cache) async throws {
        try await cache.write(replacement())
        try await cache.write(
            CacheBatch(machines: [
                "m2": .init(
                    replaces: true, sessions: [session("ses_1", title: "other")],
                    itemPages: ["ses_1": .init(items: [item("itm_7", at: 7)])])
            ]))

        try await cache.write(CacheBatch(machines: ["m1": .init(removedSessions: ["ses_1"])]))

        let machines = await cache.load().machines
        #expect(machines["m1"]?.sessions.map(\.id) == ["ses_2"])
        #expect(machines["m2"]?.sessions.first?.title == "other")
        #expect(machines["m2"]?.items["ses_1"]?.map(\.id) == ["itm_7"])
    }

    private func holdsTheGitStatesAndTheProjects(_ cache: any Cache) async throws {
        var batch = replacement()
        batch.machines["m1"]?.gitStates = ["ses_1": git("feat"), "ses_2": git("main", of: "ses_2")]
        batch.machines["m1"]?.projects = [project("prj_1", name: "api")]
        try await cache.write(batch)

        let held = try #require(await cache.load().machines["m1"])
        #expect(held.gitStates["ses_1"]?.branch == "feat")
        #expect(held.gitStates["ses_2"]?.branch == "main")
        #expect(held.projects.map(\.name) == ["api"])

        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(
                    removedSessions: ["ses_2"], gitStates: ["ses_1": git("fix"), "ses_9": git("x", of: "ses_9")],
                    projects: [project("prj_1", name: "api-renamed"), project("prj_2", name: "web")])
            ]))

        let amended = try #require(await cache.load().machines["m1"])
        #expect(amended.gitStates.mapValues(\.branch) == ["ses_1": "fix"])
        #expect(Set(amended.projects.map(\.name)) == ["api-renamed", "web"])

        try await cache.write(CacheBatch(machines: ["m1": .init(replaces: true, sessions: [session("ses_1")])]))

        let replaced = try #require(await cache.load().machines["m1"])
        #expect(replaced.gitStates.isEmpty)
        #expect(replaced.projects.isEmpty)
    }

    private func holdsTheScopeOfAPage(_ cache: any Cache) async throws {
        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(
                    replaces: true, sessions: [session("ses_1"), session("ses_2"), session("ses_3")],
                    itemPages: [
                        "ses_1": .init(items: [item("itm_1", at: 1)], hasOlder: true, scope: .main),
                        "ses_2": .init(items: [item("itm_2", at: 2, in: "ses_2")], scope: .agent("toolu_1")),
                        "ses_3": .init(items: [item("itm_3", at: 3, in: "ses_3")]),
                    ])
            ]))
        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(itemPages: [
                    "ses_1": .init(replaces: false, items: [item("itm_4", at: 4)], hasOlder: true, scope: .main)
                ])
            ]))

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.itemScopes == ["ses_1": .main, "ses_2": .agent("toolu_1")])
        #expect(machine.items["ses_1"]?.map(\.id) == ["itm_1", "itm_4"])
        #expect(machine.sessionsWithOlderItems == ["ses_1"])
        #expect(machine.items["ses_3"]?.map(\.id) == ["itm_3"])
    }

    private func dropsAPageAnAmendmentOfAnotherScopeReaches(_ cache: any Cache) async throws {
        try await cache.write(replacement())

        try await cache.write(
            CacheBatch(machines: [
                "m1": .init(itemPages: ["ses_1": .init(replaces: false, items: [item("itm_3", at: 3)], scope: .main)])
            ]))

        let machine = try #require(await cache.load().machines["m1"])
        #expect(machine.items["ses_1"] == nil, "the page of every agent no longer follows the store")
        #expect(machine.itemScopes.isEmpty)
        #expect(machine.sessionsWithOlderItems.isEmpty)
    }

    private func wipesEverything(_ cache: any Cache) async throws {
        try await cache.write(replacement())

        try await cache.wipe()

        #expect(await cache.load().machines.isEmpty)
        try await cache.write(CacheBatch(machines: ["m1": .init(cursor: 9)]))
        #expect(await cache.load().machines.isEmpty)
    }
}
