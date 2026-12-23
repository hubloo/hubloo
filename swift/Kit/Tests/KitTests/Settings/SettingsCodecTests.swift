import Foundation
import Testing

@testable import Kit

func blob(_ json: String) -> Data { Data(json.utf8) }

/// machineIDs returns the identifiers of the machines of a blob in order, "-" for an entry without one.
private func machineIDs(_ data: Data) throws -> [String] {
    let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let entries = envelope?["value"] as? [Any] ?? []
    return entries.map { ($0 as? [String: Any])?["id"] as? String ?? "-" }
}

func sampleSettings() -> AppSettings {
    var settings = AppSettings()
    settings.profile.firstName = "Alex"
    settings.profile.backgroundColorID = "blue"
    settings.claude.baseURL = "https://proxy.example"
    settings.claude.environmentNames = ["CLAUDE_CODE_NO_FLICKER"]
    settings.claude.code.autoMemory = false
    settings.sessions.model = "claude-opus-5-5"
    settings.sessions.effort = .high
    settings.sessions.permissionMode = .bypassPermissions
    settings.appearance.theme = .dark
    settings.appearance.chatTextSize = .large
    settings.machines = [
        MachineEntry(
            id: "mch_01", name: "MacBook Pro", transport: .localSocket(path: "/tmp/hubloo.sock"), importOffered: true)
    ]
    settings.order.sessions = ["ses_2", "ses_1"]
    settings.order.projects = ["prj_1"]
    settings.order.tasks = ["tsk_2", "tsk_1"]
    settings.integrations.gitHubLogin = "octocat"
    settings.folders = FolderList(
        folders: [
            Folder(
                id: "fld_1", name: "hubloo", remote: "github.com/hubloo/hubloo", place: "apps/mac",
                paths: ["mch_01": "/Users/alex/hubloo/apps/mac"], created: Date(timeIntervalSinceReferenceDate: 1000))
        ], removed: [RemovedFolder(machineID: "mch_01", path: "/tmp/old")])
    return settings
}

@Suite struct SettingsCodecTests {
    @Test func roundTripsEverySection() throws {
        let settings = sampleSettings()
        var read = AppSettings()
        for section in SettingsSection.allCases {
            try SettingsCodec.decode(section, from: SettingsCodec.encode(section, of: settings), into: &read)
        }
        #expect(read == settings)
    }

    @Test func writesTheSchemaVersion() throws {
        let object = try JSONSerialization.jsonObject(with: SettingsCodec.encode(.profile, of: AppSettings()))
        #expect((object as? [String: Any])?["version"] as? Int == AppSettings.schemaVersion)
    }

    @Test func keepsTheDefaultsOfMissingFields() throws {
        var settings = AppSettings()
        try SettingsCodec.decode(
            .sessions, from: blob(#"{"version":1,"value":{"model":"claude-sonnet-5"}}"#), into: &settings)
        #expect(settings.sessions.model == "claude-sonnet-5")
        #expect(settings.sessions.permissionMode == .auto)
        #expect(settings.sessions.archiveOnMerge)

        try SettingsCodec.decode(.claude, from: blob(#"{"version":1,"value":{"code":{}}}"#), into: &settings)
        #expect(settings.claude.code.autoMemory)
    }

    @Test func ignoresTheFieldsOfANewerSchema() throws {
        var settings = AppSettings()
        try SettingsCodec.decode(
            .appearance, from: blob(#"{"version":99,"value":{"theme":"light","sparkles":true}}"#), into: &settings)
        #expect(settings.appearance.theme == .light)
    }

    @Test func leavesTheSettingsAsTheyAreWhenABlobIsUnreadable() {
        var settings = sampleSettings()
        #expect(throws: (any Error).self) {
            try SettingsCodec.decode(.profile, from: blob("not json"), into: &settings)
        }
        #expect(throws: (any Error).self) {
            try SettingsCodec.decode(.appearance, from: blob(#"{"version":1,"value":{"theme":7}}"#), into: &settings)
        }
        #expect(settings == sampleSettings())
    }

    @Test func readsAnUnknownValueAsTheDefaultOfItsFieldOnly() throws {
        var settings = AppSettings()
        try SettingsCodec.decode(
            .appearance, from: blob(#"{"version":2,"value":{"theme":"sepia","chatTextSize":"large"}}"#),
            into: &settings)
        #expect(settings.appearance.theme == .auto)
        #expect(settings.appearance.chatTextSize == .large)

        try SettingsCodec.decode(
            .sessions,
            from: blob(#"{"version":2,"value":{"effort":"ultra","permissionMode":"yolo","model":"claude-next"}}"#),
            into: &settings)
        #expect(settings.sessions.effort == nil)
        #expect(settings.sessions.permissionMode == .auto)
        #expect(settings.sessions.model == "claude-next")
    }

    @Test func showsTheToolsAndTheEditsUntilTheUserHidesThem() throws {
        var settings = AppSettings()
        try SettingsCodec.decode(.appearance, from: blob(#"{"version":1,"value":{"theme":"dark"}}"#), into: &settings)
        #expect(settings.appearance.showToolsAndEdits)

        try SettingsCodec.decode(
            .appearance, from: blob(#"{"version":1,"value":{"showToolsAndEdits":false}}"#), into: &settings)
        #expect(!settings.appearance.showToolsAndEdits)
        #expect(settings.appearance.theme == .auto)
    }

    @Test func readsAMachineNeverOfferedTheImportAsOneToOffer() throws {
        var settings = AppSettings()
        let json = #"""
            {"version":2,"value":[
              {"id":"mch_1","name":"Studio","transport":{"localSocket":{"path":"/tmp/a.sock"}},"autoImport":true}
            ]}
            """#
        try SettingsCodec.decode(.machines, from: blob(json), into: &settings)
        #expect(settings.machines.map(\.importOffered) == [false])
    }

    @Test func readsAndWritesAMachineReachedThroughTheNetwork() throws {
        var settings = AppSettings()
        settings.machines = [
            MachineEntry(id: "mch_1", name: "Studio", transport: .localSocket(path: "/tmp/a.sock")),
            MachineEntry(
                id: "mch_2", name: "Turing",
                transport: .network(
                    NetworkMachine(
                        address: "https://100.96.140.41:7443", mode: .mtls, serverKeyID: "tNM7yOTm", userID: "usr_01"))),
        ]

        let data = try SettingsCodec.encode(.machines, of: settings)
        var read = AppSettings()
        try SettingsCodec.decode(.machines, from: data, into: &read)

        #expect(read.machines == settings.machines)
        #expect(read.unreadableMachines.isEmpty)
        let entries =
            try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])["value"] as? [[String: Any]]
        let transports = try #require(entries).map { $0["transport"] as? [String: Any] ?? [:] }
        #expect(transports[0] as NSDictionary == ["localSocket": ["path": "/tmp/a.sock"]] as NSDictionary)
        #expect(
            transports[1] as NSDictionary
                == [
                    "network": [
                        "address": "https://100.96.140.41:7443", "mode": "mtls", "serverKeyID": "tNM7yOTm",
                        "userID": "usr_01", "gate": "open",
                    ]
                ] as NSDictionary)
    }

    @Test func anOlderAppKeepsAMachineReachedThroughTheNetworkAsItIs() throws {
        var settings = AppSettings()
        settings.machines = [
            MachineEntry(id: "mch_1", name: "Studio", transport: .localSocket(path: "/tmp/a.sock")),
            MachineEntry(
                id: "mch_2", name: "Turing",
                transport: .network(
                    NetworkMachine(
                        address: "https://hubloo.example.com", mode: .cloudflare, serverKeyID: "k", userID: "u"))
            ),
        ]
        let data = try SettingsCodec.encode(.machines, of: settings)
        let entries = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])["value"] as? [Any]

        let older = try #require(entries).map { entry in
            try? JSONDecoder().decode(
                OlderMachineEntry.self, from: JSONSerialization.data(withJSONObject: entry, options: .sortedKeys))
        }

        #expect(older.map { $0?.id } == ["mch_1", nil])
    }

    @Test func keepsAMachineReachedInAWayThisAppDoesNotKnow() throws {
        var settings = AppSettings()
        let json = #"""
            {"version":1,"value":[
              {"id":"mch_1","name":"Mini","transport":{"network":{"address":"https://a.example","mode":"tailscale","serverKeyID":"k","userID":"u","gate":"open"}}},
              {"id":"mch_2","name":"VPS","transport":{"network":{"address":"https://b.example","mode":"cloudflare","serverKeyID":"k","userID":"u","gate":"cloudflareAccess"}}},
              {"id":"mch_3","name":"Edge","transport":{"network":{"address":"https://c.example","mode":"mtls","serverKeyID":"k","gate":"open"}}}
            ]}
            """#

        try SettingsCodec.decode(.machines, from: blob(json), into: &settings)

        #expect(settings.machines.isEmpty)
        #expect(settings.unreadableMachines.map(\.position) == [0, 1, 2])
        #expect(try machineIDs(SettingsCodec.encode(.machines, of: settings)) == ["mch_1", "mch_2", "mch_3"])
    }

    @Test func keepsTheMachinesItCannotRead() throws {
        var settings = AppSettings()
        let json = #"""
            {"version":2,"value":[
              {"id":"mch_1","name":"Studio","transport":{"localSocket":{"path":"/tmp/a.sock"}}},
              {"id":"mch_2","name":"VPS","transport":{"tls":{"host":"vps.example"}},"autoImport":true},
              "not a machine",
              {"id":"mch_3","name":"Mini","transport":{"localSocket":{"path":"/tmp/b.sock"}},"importOffered":true}
            ]}
            """#
        try SettingsCodec.decode(.machines, from: blob(json), into: &settings)
        #expect(
            settings.machines == [
                MachineEntry(id: "mch_1", name: "Studio", transport: .localSocket(path: "/tmp/a.sock")),
                MachineEntry(
                    id: "mch_3", name: "Mini", transport: .localSocket(path: "/tmp/b.sock"), importOffered: true),
            ])
        #expect(settings.unreadableMachines.map(\.position) == [1, 2])
        #expect(try machineIDs(SettingsCodec.encode(.machines, of: settings)) == ["mch_1", "mch_2", "-", "mch_3"])

        settings.machines.removeFirst()
        var read = AppSettings()
        try SettingsCodec.decode(.machines, from: SettingsCodec.encode(.machines, of: settings), into: &read)
        #expect(read.machines.map(\.id) == ["mch_3"])
        #expect(read.unreadableMachines == settings.unreadableMachines)
        #expect(try machineIDs(SettingsCodec.encode(.machines, of: settings)) == ["mch_3", "mch_2", "-"])

        SettingsCodec.reset(.machines, in: &settings)
        #expect(settings.unreadableMachines.isEmpty)
        #expect(throws: (any Error).self) {
            try SettingsCodec.decode(.machines, from: blob(#"{"version":1,"value":{}}"#), into: &settings)
        }
        #expect(throws: (any Error).self) {
            try SettingsCodec.decode(.machines, from: blob("[]"), into: &settings)
        }
    }

    @Test func readsTheVersionOfABlob() throws {
        #expect(SettingsCodec.version(of: try SettingsCodec.encode(.order, of: AppSettings())) == 1)
        #expect(SettingsCodec.version(of: blob("[]")) == nil)
    }

    @Test func resetsASectionToItsDefaults() {
        var settings = sampleSettings()
        for section in SettingsSection.allCases { SettingsCodec.reset(section, in: &settings) }
        #expect(settings == AppSettings())
    }

    @Test func everySectionAtItsLargestFitsInICloud() {
        let keys = SettingsSection.allCases.map(\.key.utf8.count).reduce(0, +)
        #expect(SettingsSection.maximumSize * SettingsSection.allCases.count + keys < 1024 * 1024)
    }

    @Test func prunesTheOrderOfTheSessions() {
        var order = ManualOrder()
        order.sessions = (0...ManualOrder.maximumSessions).map { "ses_\($0)" }
        order.projects = ["prj_1"]
        let pruned = order.pruned()
        #expect(pruned.sessions == Array(order.sessions.prefix(ManualOrder.maximumSessions)))
        #expect(pruned.projects == ["prj_1"])
        #expect(pruned.pruned() == pruned)
    }

    @Test func keepsTheLatestRelaunches() {
        var order = ManualOrder()
        let start = Date(timeIntervalSince1970: 1_000_000)
        for index in 0...ManualOrder.maximumRelaunches {
            order.relaunches["ses_\(index)"] = start.addingTimeInterval(Double(index))
        }
        let pruned = order.pruned()
        #expect(pruned.relaunches.count == ManualOrder.maximumRelaunches)
        #expect(pruned.relaunches["ses_0"] == nil)
        #expect(pruned.relaunches["ses_\(ManualOrder.maximumRelaunches)"] != nil)
    }

    @Test func readsAnOrderWithoutRelaunches() throws {
        var settings = AppSettings()
        try SettingsCodec.decode(.order, from: blob(#"{"version":1,"value":{"sessions":["ses_1"]}}"#), into: &settings)
        #expect(settings.order.sessions == ["ses_1"])
        #expect(settings.order.projects.isEmpty)
        #expect(settings.order.relaunches.isEmpty)
        #expect(settings.order.tasks.isEmpty)
    }

    @Test func roundTripsTheRelaunches() throws {
        var settings = AppSettings()
        settings.order.relaunches = ["ses_1": Date(timeIntervalSince1970: 1_700_000_000)]
        var read = AppSettings()
        try SettingsCodec.decode(.order, from: SettingsCodec.encode(.order, of: settings), into: &read)
        #expect(read.order == settings.order)
    }

    @Test func migratesNothingFromTheCurrentSchema() {
        let value = SettingsCodec.migrated(["a": 1], of: .profile, from: AppSettings.schemaVersion)
        #expect((value as? [String: Int]) == ["a": 1])
    }

    @Test func readsTheSectionsOfAnOlderSchemaThroughTheMigration() throws {
        var settings = AppSettings()
        try SettingsCodec.decode(
            .appearance, from: blob(#"{"version":0,"value":{"theme":"dark"}}"#), into: &settings)
        try SettingsCodec.decode(
            .machines,
            from: blob(
                #"{"version":0,"value":[{"id":"mch_1","name":"Mac","transport":{"localSocket":{"path":"/s"}}}]}"#),
            into: &settings)
        #expect(settings.appearance.theme == .dark)
        #expect(settings.machines.map(\.id) == ["mch_1"])
    }

    @Test func readsAnEnvelopeWithoutVersionAsTheFirstSchema() throws {
        var settings = AppSettings()
        try SettingsCodec.decode(.sessions, from: blob(#"{"value":{"model":"claude-sonnet-5"}}"#), into: &settings)
        #expect(settings.sessions.model == "claude-sonnet-5")
        #expect(throws: (any Error).self, "an envelope without value") {
            try SettingsCodec.decode(.profile, from: blob(#"{"version":1}"#), into: &settings)
        }
    }

    @Test func overlaysObjectsKeyByKey() {
        let merged = SettingsCodec.overlay(
            ["a": ["b": 2], "list": [3]], on: ["a": ["b": 1, "c": 1], "list": [1, 2]])
        #expect(
            NSDictionary(dictionary: merged as? [String: Any] ?? [:])
                == NSDictionary(dictionary: ["a": ["b": 2, "c": 1], "list": [3]]))
    }

    @Test func findsASectionByItsKey() {
        #expect(SettingsSection(key: "hubloo.settings.claude") == .claude)
        #expect(SettingsSection(key: "other") == nil)
    }
}

/// OlderMachineEntry is a machine as an app older than the network machines reads it, its transport
/// a local socket alone.
private struct OlderMachineEntry: Decodable {
    enum Transport: Decodable {
        case localSocket(path: String)
    }

    let id: String
    let name: String
    let transport: Transport
}

/// The order the user gives to the tasks, kept with that of the sessions within the size of its section.
@Suite struct TaskOrderSettingsTests {
    @Test func prunesTheOrderOfTheTasks() {
        var order = ManualOrder()
        order.sessions = ["ses_1"]
        order.tasks = (0...ManualOrder.maximumTasks).map { "tsk_\($0)" }
        let pruned = order.pruned()
        #expect(pruned.tasks == Array(order.tasks.prefix(ManualOrder.maximumTasks)))
        #expect(pruned.sessions == ["ses_1"])
    }

    @Test func anOrderAtItsLargestFitsInItsSection() throws {
        var settings = AppSettings()
        let id = "01magq4m1vfe28v7c9a5wxam66"
        settings.order.sessions = (0...ManualOrder.maximumSessions).map { _ in "ses_\(id)" }
        settings.order.tasks = (0...ManualOrder.maximumTasks).map { _ in "tsk_\(id)" }
        for index in 0...ManualOrder.maximumRelaunches {
            settings.order.relaunches["ses_\(id)\(index)"] = Date(timeIntervalSinceReferenceDate: 1_000_000.123456)
        }
        settings.order = settings.order.pruned()
        // What is left is for the projects.
        #expect(try SettingsCodec.encode(.order, of: settings).count < SettingsSection.maximumSize * 3 / 4)
    }
}
