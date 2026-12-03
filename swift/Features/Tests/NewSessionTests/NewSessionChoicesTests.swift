import FeatureCore
import Foundation
import Kit
import Testing

@testable import NewSession

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(
    _ id: String, machine: String = "mac", cwd: String = "/Users/me/dev/api", archived: Bool = false,
    createdMinutesAgo: Double = 0
) -> Hubloo_V1_Session {
    var session = PreviewFixtures.session(
        id, "Title", cwd: cwd, state: .done, archived: archived, createdMinutesAgo: createdMinutesAgo, now: now)
    session.machineID = machine
    return session
}

private func machine(_ name: String) -> Hubloo_V1_Machine {
    .with { $0.name = name }
}

@Suite struct NewSessionChoicesTests {
    @Test func listsTheMachinesInTheOrderOfTheSettings() {
        let entries = [
            MachineEntry(id: "mini", name: "Mac mini", transport: .localSocket(path: "/tmp/a")),
            MachineEntry(id: "mbp", name: "MacBook Pro", transport: .localSocket(path: "/tmp/b")),
        ]
        let machines = NewSessionChoices.machines(
            info: ["mbp": machine("MacBook Pro"), "vps": machine("VPS"), "mini": machine(""), "box": machine("Box")],
            entries: entries)
        #expect(machines.map(\.name) == ["Mac mini", "MacBook Pro", "Box", "VPS"])
    }

    @Test func leavesOutTheMachinesNoSessionMayBeCreatedOn() {
        // A machine of the network waits for the secrets of a session to be sealed for it.
        let machines = NewSessionChoices.machines(
            info: ["mbp": machine("MacBook Pro"), "turing": machine("Turing")], entries: [],
            canCreate: { $0 != "turing" })
        #expect(machines.map(\.id) == ["mbp"])
    }

    @Test func listsTheFoldersOfTheUserWithAPathOnTheMachine() {
        let folders = FolderList(folders: [
            Folder(id: "landing", name: "landing", paths: ["mac": "/Users/me/dev/landing"], created: now),
            Folder(id: "box", name: "box", paths: ["other": "/srv/box"], created: now),
            Folder(
                id: "api", name: "hubloo", paths: ["mac": "/Users/me/dev/api", "other": "/srv/api"], created: now),
        ])
        let choices = NewSessionChoices.folders(on: "mac", folders: folders, home: "/Users/me")
        #expect(choices.map(\.name) == ["landing", "hubloo"])
        #expect(choices.map(\.id) == ["/Users/me/dev/landing", "/Users/me/dev/api"])
        #expect(choices.map(\.detail) == ["~/dev", "~/dev"])
        #expect(NewSessionChoices.folders(on: nil, folders: folders).isEmpty)
    }

    @Test func listsTheRecentFoldersOutsideTheFoldersOfTheUser() {
        let sessions = [
            session("a", cwd: "/Users/me/dev/api", createdMinutesAgo: 30),
            session("b", cwd: "/Users/me/notes", createdMinutesAgo: 10),
            session("c", cwd: "/Users/me/notes/", createdMinutesAgo: 5),
            session("d", machine: "other", cwd: "/srv/box"),
        ]
        let folders = FolderList(folders: [
            Folder(id: "api", name: "api", paths: ["mac": "/Users/me/dev/api"], created: now)
        ])
        let recents = NewSessionChoices.recents(on: "mac", sessions: sessions, folders: folders, home: "/Users/me")
        #expect(recents.map(\.id) == ["/Users/me/notes"])
    }

    @Test func filtersTheFoldersAccentsAndCaseAside() {
        let folders = [
            FolderChoice(path: "/Users/me/dev/Été", home: "/Users/me"),
            FolderChoice(path: "/srv/api", home: "/Users/me"),
        ]
        #expect(NewSessionChoices.filter(folders, query: "dev ete").map(\.name) == ["Été"])
        #expect(NewSessionChoices.filter(folders, query: " ").count == 2)
    }

    @Test(arguments: [
        ("~", "/Users/me"), ("~/dev/api/", "/Users/me/dev/api"), ("/etc/nginx", "/etc/nginx"), (" /tmp ", "/tmp"),
    ])
    func readsAPastedPath(query: String, expected: String) {
        #expect(NewSessionChoices.typedPath(query, home: "/Users/me") == expected)
    }

    @Test func aSearchIsNotAPath() {
        #expect(NewSessionChoices.typedPath("api", home: "/Users/me") == nil)
    }

    @Test func startsOnTheMachineOfTheLatestSession() {
        let machines = [MachineChoice(id: "mac", name: "Mac"), MachineChoice(id: "mini", name: "Mini")]
        let sessions = [session("a", machine: "mini", createdMinutesAgo: 1), session("b", createdMinutesAgo: 5)]
        #expect(NewSessionChoices.defaultMachine(machines, sessions: sessions) == "mini")
        #expect(NewSessionChoices.defaultMachine(machines, sessions: [session("a", machine: "gone")]) == "mac")
        #expect(NewSessionChoices.defaultMachine([], sessions: sessions) == nil)
    }

    @Test func startsInTheOpenFolderThenTheLatestFolder() {
        let sessions = [
            session("a", cwd: "/a", createdMinutesAgo: 10), session("b", cwd: "/b/", createdMinutesAgo: 1),
            session("c", machine: "mini", cwd: "/c", createdMinutesAgo: 0),
        ]
        let folders = FolderList(folders: [
            Folder(id: "a", name: "a", paths: ["mac": "/a"], created: now),
            Folder(id: "c", name: "c", paths: ["mini": "/c"], created: now),
        ])
        #expect(
            NewSessionChoices.defaultFolder(on: "mac", openFolder: "a", sessions: sessions, folders: folders) == "/a")
        #expect(
            NewSessionChoices.defaultFolder(on: "mac", openFolder: "c", sessions: sessions, folders: folders) == "/b",
            "the open folder has no path on the machine")
        #expect(
            NewSessionChoices.defaultFolder(on: "mac", openFolder: nil, sessions: sessions, folders: folders) == "/b")
        #expect(
            NewSessionChoices.defaultFolder(on: "none", openFolder: nil, sessions: sessions, folders: folders) == nil)
    }

    @Test func anotherMachineTakesThePathOfTheSameFolderOrNone() {
        let folders = FolderList(folders: [
            Folder(id: "api", name: "api", paths: ["mac": "/Users/me/api", "mini": "/srv/api"], created: now),
            Folder(id: "notes", name: "notes", paths: ["mac": "/Users/me/notes"], created: now),
        ])
        #expect(NewSessionChoices.carried("/Users/me/api/", from: "mac", to: "mini", folders: folders) == "/srv/api")
        #expect(NewSessionChoices.carried("/Users/me/notes", from: "mac", to: "mini", folders: folders) == nil)
        #expect(NewSessionChoices.carried("/tmp/free", from: "mac", to: "mini", folders: folders) == nil)
    }
}
