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
            entries: entries, isLive: { _ in true }, isLocal: { _ in false })
        #expect(machines.map(\.name) == ["Mac mini", "MacBook Pro", "Box", "VPS"])
    }

    @Test func offersEveryMachineOfTheSettingsThisMacFirst() {
        func network(_ id: String, _ name: String) -> MachineEntry {
            MachineEntry(
                id: id, name: name,
                transport: .network(
                    NetworkMachine(address: "https://\(id):7443", mode: .mtls, serverKeyID: "k", userID: "u")))
        }
        let entries = [
            network("turing", "Turing"),
            MachineEntry(id: "mbp", name: "MacBook Pro", transport: .localSocket(path: "/b")),
            network("tesla", "Tesla"), network("vps", "VPS"),
        ]
        let failures: [String: ConnectionFailure] = ["tesla": .unreachable, "vps": .keyRefused, "turing": .untrusted]
        let machines = NewSessionChoices.machines(
            info: ["mbp": machine("MacBook Pro"), "turing": machine("Turing (mini)")], entries: entries,
            isLive: { $0 == "mbp" || $0 == "turing" }, isLocal: { $0 == "mbp" }, failure: { failures[$0] })

        #expect(
            machines.map(\.id) == ["mbp", "turing", "tesla", "vps"], "this Mac first, then the settings in their order")
        #expect(
            machines.map(\.name) == ["MacBook Pro", "Turing (mini)", "Tesla", "VPS"], "the name a machine gives itself")
        #expect(
            machines.map(\.isConnected) == [true, true, false, false], "a machine not followed live is offered as such")
        #expect(machines.map(\.isLocal) == [true, false, false, false])
        #expect(machines.map(\.failure) == [nil, nil, .unreachable, .keyRefused], "why one not connected is offline")
        #expect(LocationLine.badge(of: machines[0]) == nil)
        #expect(LocationLine.badge(of: machines[2])?.symbol == .offline)
        #expect(LocationLine.badge(of: machines[3])?.symbol == .keyRefused, "the symbols of the settings")
        #expect(
            LocationLine.badge(of: MachineChoice(id: "x", name: "X", isConnected: false, failure: .untrusted))?.symbol
                == .untrusted)
        #expect(LocationLine.badge(of: machines[2])?.label != LocationLine.badge(of: machines[3])?.label)
    }

    @Test func followsTheMachinesAsTheyConnectUntilOneIsPicked() {
        let sessions = [session("a", machine: "turing", createdMinutesAgo: 1), session("b", createdMinutesAgo: 5)]
        func choices(mac: Bool, turing: Bool) -> [MachineChoice] {
            [
                MachineChoice(id: "mac", name: "Mac", isConnected: mac, isLocal: true),
                MachineChoice(id: "turing", name: "Turing", isConnected: turing),
            ]
        }
        // Nothing connected yet: the machine of the latest session.
        var current = NewSessionChoices.machine(
            current: nil, picked: false, machines: choices(mac: false, turing: false), sessions: sessions)
        #expect(current == "turing")
        // This Mac connects first, the machine chosen still offline: the new session moves to it.
        current = NewSessionChoices.machine(
            current: current, picked: false, machines: choices(mac: true, turing: false), sessions: sessions)
        #expect(current == "mac")
        // A machine connected stays chosen as another connects.
        current = NewSessionChoices.machine(
            current: current, picked: false, machines: choices(mac: true, turing: true), sessions: sessions)
        #expect(current == "mac")
        // A machine the user picked stays, offline or not.
        #expect(
            NewSessionChoices.machine(
                current: "turing", picked: true, machines: choices(mac: true, turing: false), sessions: sessions)
                == "turing")
        // A machine no longer offered is left, picked or not.
        #expect(
            NewSessionChoices.machine(
                current: "gone", picked: true, machines: choices(mac: true, turing: false), sessions: sessions)
                == "mac")
    }

    @Test func drawsEachMachineAsTheSettingsDo() {
        func network(_ id: String) -> MachineEntry {
            MachineEntry(
                id: id, name: id,
                transport: .network(
                    NetworkMachine(address: "https://\(id):7443", mode: .mtls, serverKeyID: "k", userID: "u")))
        }
        let entries = [
            MachineEntry(id: "mbp", name: "MacBook Pro", transport: .localSocket(path: "/a.sock")),
            MachineEntry(id: "air", name: "MacBook Air", transport: .localSocket(path: "/a.sock")),
            network("turing"), network("vps"), network("new"),
        ]
        let info: [String: Hubloo_V1_Machine] = [
            "turing": .with { $0.os = "darwin" }, "vps": .with { $0.os = "linux" },
        ]
        let machines = NewSessionChoices.machines(
            info: info, entries: entries, isLive: { _ in true }, isLocal: { $0 == "mbp" })

        #expect(
            Dictionary(uniqueKeysWithValues: machines.map { ($0.id, $0.symbol) }) == [
                "mbp": .laptop, "air": .laptop, "turing": .macMini, "vps": .server, "new": .remoteMachine,
            ])
    }

    @MainActor @Test func takesForThisMacTheIdThisDeviceKnowsNotAnySocketOfTheSettings() {
        // iCloud brings the entry of every Mac of the user, each reached through its own socket.
        let entries = [
            MachineEntry(id: "air", name: "MacBook Air", transport: .localSocket(path: "/a.sock")),
            MachineEntry(id: "mbp", name: "MacBook Pro", transport: .localSocket(path: "/a.sock")),
        ]

        let known = NewSessionChoices.machines(in: Store(), entries: entries, localMachineID: "mbp")
        #expect(known.map(\.id) == ["mbp", "air"], "this Mac first")
        #expect(known.map(\.isLocal) == [true, false], "another Mac is not browsed with this file panel")

        let unknown = NewSessionChoices.machines(in: Store(), entries: entries, localMachineID: nil)
        #expect(unknown.allSatisfy { !$0.isLocal }, "no Mac taken for this one before it is known")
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

    @Test func aPathFromTheHomeWaitsForTheHomeOfItsMachine() {
        #expect(NewSessionChoices.typedPath("~/dev/api", home: nil) == nil)
        #expect(NewSessionChoices.typedPath("~", home: nil) == nil)
        #expect(NewSessionChoices.typedPath("/srv/api", home: nil) == "/srv/api")
        #expect(NewSessionChoices.typedPath("~/dev/api", home: "/Users/alanturing") == "/Users/alanturing/dev/api")
    }

    @Test func startsOnAConnectedMachineRatherThanOneThatIsNot() {
        let sessions = [session("a", machine: "mini", createdMinutesAgo: 1), session("b", createdMinutesAgo: 5)]
        let miniDown = [
            MachineChoice(id: "mac", name: "Mac"), MachineChoice(id: "mini", name: "Mini", isConnected: false),
        ]
        #expect(NewSessionChoices.defaultMachine(miniDown, sessions: sessions) == "mac")
        let allDown = miniDown.map { MachineChoice(id: $0.id, name: $0.name, isConnected: false) }
        #expect(NewSessionChoices.defaultMachine(allDown, sessions: sessions) == "mini", "nothing connected yet")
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
