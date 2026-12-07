import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Synchronization
import Testing

@testable import SettingsScreen

@Suite struct MachineListTests {
    private func machine(_ id: String, _ name: String, versions: [String] = ["v1"]) -> Hubloo_V1_Machine {
        .with {
            $0.id = id
            $0.name = name
            $0.apiVersions = versions
        }
    }

    private func network(_ id: String, _ name: String) -> MachineEntry {
        MachineEntry(
            id: id, name: name,
            transport: .network(
                NetworkMachine(address: "https://\(id):7443", mode: .mtls, serverKeyID: "k", userID: "u")))
    }

    @Test func listsTheAddedMachinesThenTheConnectedOnes() {
        let entries = [MachineEntry(id: "b", name: "Mac mini", transport: .localSocket(path: "/s"))]
        let rows = MachineList.rows(
            entries: entries,
            info: ["b": machine("b", "Mac mini (renommé)"), "c": machine("c", "Zed"), "a": machine("a", "MacBook")],
            states: [:], localMachineID: "a")

        // A machine connected but no longer in the list, as one just removed, has no row.
        #expect(rows.map(\.id) == ["b", "a"])
        #expect(rows[0].name == "Mac mini (renommé)")
        #expect(rows[0].entry != nil)
        #expect(rows[1].entry == nil)
        #expect(rows.map(\.place) == [.otherDevice, .thisMac])
    }

    @Test func drawsEachMachineWithTheSymbolOfItsKind() {
        let entries = [
            MachineEntry(id: "mac", name: "MacBook", transport: .localSocket(path: "/s")), network("turing", "Turing"),
            network("vps", "VPS"), network("new", "New"),
        ]
        var linux = machine("vps", "VPS")
        linux.os = "linux"
        var darwin = machine("turing", "Turing")
        darwin.os = "darwin"
        let rows = MachineList.rows(
            entries: entries, info: ["turing": darwin, "vps": linux], states: [:], localMachineID: "mac")
        // A machine that did not say yet what it runs is drawn neutral.
        #expect(rows.map(\.symbol) == [.laptop, .macMini, .server, .remoteMachine])
    }

    @Test func placesEachMachineForThisDevice() {
        let entries = [
            MachineEntry(id: "mac", name: "MacBook", transport: .localSocket(path: "/s")),
            MachineEntry(id: "imac", name: "iMac", transport: .localSocket(path: "/s")), network("turing", "Turing"),
        ]
        let rows = MachineList.rows(entries: entries, info: [:], states: [:], localMachineID: "mac")
        #expect(rows.map(\.place) == [.thisMac, .otherDevice, .network])
        #expect(
            MachineList.rows(entries: entries, info: [:], states: [:], localMachineID: nil)[0].place == .otherDevice)
    }

    @Test func showsTheStateOfTheMachinesThisDeviceReaches() {
        let entries = [
            MachineEntry(id: "mac", name: "MacBook", transport: .localSocket(path: "/s")),
            MachineEntry(id: "imac", name: "iMac", transport: .localSocket(path: "/s")), network("turing", "Turing"),
            network("tesla", "Tesla"), network("new", "New"),
        ]
        let rows = MachineList.rows(
            entries: entries, info: ["tesla": machine("tesla", "Tesla", versions: ["v0"])],
            states: ["mac": .live, "imac": .live, "turing": .reconnecting(attempt: 9, next: nil), "tesla": .live],
            localMachineID: "mac")
        #expect(rows.map(\.status) == [.live, nil, .offline, .outdated, .connecting])

        let stopped = MachineList.rows(entries: entries, info: [:], states: ["mac": .offline], localMachineID: "mac")
        #expect(stopped[0].status == nil, "the window tells already that the service of this Mac does not answer")
    }

    @Test func saysWhatToDoAboutAMachineThatRefusesTheKeyOrDoesNotProveItsOwn() {
        let entries = [network("turing", "Turing"), network("tesla", "Tesla"), network("far", "Far")]
        let failures: [String: ConnectionFailure] = ["turing": .keyRefused, "tesla": .untrusted, "far": .unreachable]
        let rows = MachineList.rows(
            entries: entries, info: [:],
            states: entries.reduce(into: [:]) { $0[$1.id] = .reconnecting(attempt: 9, next: nil) },
            failure: { failures[$0] }, localMachineID: nil)
        #expect(rows.map(\.status) == [.keyRefused, .untrusted, .offline])
        #expect(MachineList.advice(for: .keyRefused)?.contains("hubloo pair --user") == true)
        #expect(MachineList.advice(for: .untrusted) != nil)
        #expect(MachineList.advice(for: .outdated)?.contains("hubloo update") == true)
        #expect(MachineList.advice(for: .offline) == nil)
        #expect(MachineList.advice(for: .live) == nil)
    }

    @Test func flagsAServiceThatDoesNotSpeakTheAPI() {
        let entries = [MachineEntry(id: "far", name: "VPS", transport: .localSocket(path: "/s"))]
        let rows = MachineList.rows(
            entries: entries, info: ["old": machine("old", "Old", versions: ["v0"])], states: ["old": .live],
            localMachineID: "old")
        #expect(rows.first { $0.id == "far" }?.status == nil)
        #expect(rows.first { $0.id == "old" }?.status == .outdated)
    }

    @Test func offersToAddThisMacAlone() {
        let info = ["a": machine("a", "MacBook"), "turing": machine("turing", "Turing")]
        let missing = MachineList.missingEntries(
            entries: [], info: info, localMachineID: "a", socketPath: "/tmp/hubloo.sock")
        #expect(
            missing == [
                MachineEntry(
                    id: "a", name: "MacBook", transport: .localSocket(path: "/tmp/hubloo.sock"), importOffered: true)
            ])
        #expect(
            MachineList.missingEntries(
                entries: missing, info: info, localMachineID: "a", socketPath: "/tmp/hubloo.sock"
            )
            .isEmpty)
        #expect(
            MachineList.missingEntries(entries: [], info: info, localMachineID: nil, socketPath: "/tmp/hubloo.sock")
                .isEmpty)
    }
}

@MainActor @Suite struct AddMachineModelTests {
    let settings = PreviewFixtures.settingsModel()
    let pairings = Pairings()

    @Test func addsThePairedMachineWithTheIdOfThePerson() async throws {
        let model = AddMachineModel()
        model.code = "  " + pairingCode().text + "\n"

        #expect(await model.add(with: pairings.access { paired($0) }, to: settings))

        #expect(pairings.codes.map(\.codeID) == ["code-1"])
        #expect(pairings.displayNames == ["Maxime"], "the first name of the profile names the person")
        let entry = try #require(settings.settings.machines.first)
        #expect(entry.id == "mch_turing")
        #expect(entry.name == "Turing")
        guard case .network(let machine) = entry.transport else {
            Issue.record("the machine is not reached through the network")
            return
        }
        #expect(machine.userID == "usr_7")
        #expect(machine.serverKeyID == "server-key")
        #expect(model.failure == nil)
        #expect(!model.isPairing)
    }

    @Test func sendsNoDisplayNameWithoutAFirstName() async {
        let settings = PreviewFixtures.settingsModel(firstName: "")
        let model = AddMachineModel()
        model.code = pairingCode().text

        #expect(await model.add(with: pairings.access { paired($0) }, to: settings))

        #expect(pairings.displayNames == [""])
    }

    @Test func refusesATextThatIsNoCodeBeforeReachingAnything() async {
        let model = AddMachineModel()
        #expect(!model.canAdd)
        for text in ["hello", "hubloo1:not-a-code", "https://100.96.140.41:7443"] {
            model.code = text
            #expect(await model.add(with: pairings.access { paired($0) }, to: settings) == false)
            #expect(model.failure == .invalidCode)
        }
        #expect(pairings.codes.isEmpty)
        #expect(settings.settings.machines.isEmpty)
    }

    @Test(arguments: [
        (401, AddMachineFailure.codeRefused), (400, .keyRefused), (409, .keyTaken), (429, .tooManyAttempts),
        (500, .other),
    ])
    func saysWhyTheMachineRefused(status: Int, failure: AddMachineFailure) async {
        let model = AddMachineModel()
        model.code = pairingCode().text

        let refusal = APIError(status: status, code: "UNAUTHENTICATED", message: "")
        let added = await model.add(with: pairings.access { _ in throw refusal }, to: settings)

        #expect(!added)
        #expect(model.failure == failure)
        #expect(settings.settings.machines.isEmpty)
    }

    @Test func saysPlainlyAKeyNoKeychainKeeps() async {
        let model = AddMachineModel()
        model.code = pairingCode().text

        #expect(
            await model.add(with: pairings.access { _ in throw RemoteMachineError.keyNotKept }, to: settings) == false)

        #expect(model.failure == .keyNotKept)
        #expect(AddMachineFailure.keyNotKept.message.contains("no keychain"))
        #expect(settings.settings.machines.isEmpty)
    }

    @Test func pairsAgainAMachineInItsPlace() async throws {
        let code = pairingCode(address: "https://hubloo.example.com")
        try settings.update {
            $0.machines = [
                MachineEntry(id: "mac", name: "MacBook", transport: .localSocket(path: "/s"), importOffered: true),
                entry(pairingCode(), name: "Old name"),
                MachineEntry(id: "tesla", name: "Tesla", transport: .localSocket(path: "/s")),
            ]
        }
        let model = AddMachineModel()
        model.code = code.text

        #expect(await model.add(with: pairings.access { paired($0) }, to: settings))

        #expect(settings.settings.machines.map(\.id) == ["mac", "mch_turing", "tesla"])
        #expect(settings.settings.machines[1] == entry(code))
    }

    @Test func connectsTheMachineAdded() async throws {
        let store = Store()
        let connections = MachineConnections(store: store, settings: settings)
        let following = Task {
            await connections.follow { _, _ in
                MachineLink(client: ServiceClient(transport: FakeTransport()), stream: OfflineStreamTransport())
            }
        }
        let model = AddMachineModel()
        model.code = pairingCode().text

        #expect(await model.add(with: pairings.access { paired($0) }, to: settings))

        await eventually("the machine added to connect") { store.connectionStates["mch_turing"] == .connecting }
        #expect(connections.isRemote("mch_turing"))
        following.cancel()
        await store.disconnect(machine: "mch_turing")
    }

    @Test func tellsEveryFailureInItsOwnWords() {
        let failures: [AddMachineFailure] = [
            .invalidCode, .codeRefused, .keyRefused, .keyTaken, .tooManyAttempts, .unproven,
            .unreachable(address: "https://100.96.140.41:7443"), .keychain, .keyNotKept, .other,
        ]
        #expect(Set(failures.map(\.message)).count == failures.count)
        #expect(
            AddMachineFailure.unreachable(address: "https://10.0.0.1:7443").message.contains("https://10.0.0.1:7443"))
        #expect(AddMachineFailure.codeRefused.message.contains("hubloo pair"))
    }

    @Test func readsTheErrorsOfThePairing() {
        let address = "https://10.0.0.1:7443"
        #expect(AddMachineFailure(RemoteMachineError.serverKeyMismatch, address: address) == .unproven)
        #expect(AddMachineFailure(RemoteMachineError.serverProofMismatch, address: address) == .unproven)
        #expect(AddMachineFailure(RemoteMachineError.invalidServerKeys, address: address) == .unproven)
        #expect(AddMachineFailure(RemoteMachineError.invalidPairingCode, address: address) == .invalidCode)
        #expect(AddMachineFailure(SecretStoreError.unreadable, address: address) == .keychain)
        #expect(AddMachineFailure(RemoteMachineError.keyNotKept, address: address) == .keyNotKept)
        #expect(AddMachineFailure(RemoteMachineError.keyRefused, address: address) == .keyRefused)
        #expect(AddMachineFailure(TimeoutError(), address: address) == .unreachable(address: address))
        #expect(AddMachineFailure(URLError(.cannotConnectToHost), address: address) == .unreachable(address: address))
        #expect(AddMachineFailure(CancellationError(), address: address) == .other)
    }
}

@Suite struct ToolRowTests {
    private func tool(
        _ name: String, title: String = "", version: String = "", problem: String = "",
        account: (server: String, name: String)? = nil
    ) -> Hubloo_V1_Tool {
        .with {
            $0.name = name
            $0.title = title
            $0.version = version
            $0.problem = problem
            if let account {
                $0.account = .with {
                    $0.server = account.server
                    $0.name = account.name
                }
            }
        }
    }

    @Test func showsEachToolInTheOrderOfTheService() {
        let rows = ToolRow.rows([
            tool("colony", title: "Colony", version: "v0.1.0"), tool("other", problem: "TOOL_UNREACHABLE"),
        ])

        #expect(rows.map(\.id) == ["colony", "other"])
        #expect(rows[0] == ToolRow(id: "colony", title: "Colony", version: "v0.1.0", advice: nil))
        #expect(rows[1].title == "other", "a tool without a title shows its name")
        #expect(rows[1].advice == "Doesn’t answer on this machine.")
    }

    @Test func saysWhatToDoAboutEachProblem() {
        #expect(ToolRow.advice(for: "") == nil)
        #expect(ToolRow.advice(for: "TOOL_OUTDATED") == "Too old for Hubloo: update it.")
        #expect(
            ToolRow.advice(for: "TOOL_INCOMPATIBLE")
                == "Doesn’t speak the version Hubloo speaks: update the older of the two.")
        #expect(ToolRow.advice(for: "TOOL_UNREACHABLE") == "Doesn’t answer on this machine.")
        #expect(ToolRow.advice(for: "TOOL_NOT_JOINED") == "You haven’t joined it on this machine yet.")
        #expect(ToolRow.advice(for: "TOOL_LATER") == "Can’t be used on this machine.", "never the raw code")
    }

    @Test func showsWhereAToolInUseKeepsTheWorkOfTheUser() throws {
        let row = try #require(
            ToolRow.rows([
                tool(
                    "remember", title: "Remember", version: "v0.4.0",
                    account: ("https://100.96.140.41:7444", "alanturing"))
            ]).first)

        #expect(row.account == ToolRow.Account(server: "https://100.96.140.41:7444", name: "alanturing"))
        #expect(row.account?.line == "alanturing on 100.96.140.41:7444")
        #expect(row.advice == nil)
        #expect(!row.canJoin)
        #expect(ToolRow.rows([tool("colony", title: "Colony")])[0].account == nil, "a tool that is not per user")
    }

    @Test func offersToJoinAToolTheUserHasNotJoined() throws {
        let row = try #require(ToolRow.rows([tool("remember", title: "Remember", problem: "TOOL_NOT_JOINED")]).first)

        #expect(row.canJoin)
        #expect(row.advice == "You haven’t joined it on this machine yet.")
        #expect(row.account == nil)
    }

    @Test func showsTheProblemOfAToolRatherThanItsAccount() throws {
        func row(_ problem: String, server: String = "https://100.96.140.41:7444") throws -> SettingsScreen.ToolRow {
            try #require(ToolRow.rows([tool("remember", problem: problem, account: (server, "alanturing"))]).first)
        }
        for problem in ["TOOL_UNREACHABLE", "TOOL_INCOMPATIBLE", "TOOL_LATER"] {
            #expect(try row(problem).account == nil)
            #expect(try !row(problem).canJoin, "joining fixes none of them")
        }
        #expect(
            try row("TOOL_UNREACHABLE").advice
                == "Its server at 100.96.140.41:7444 doesn’t answer. Check that it runs and that this machine reaches it.",
            "the server it joined, rather than the tool on the machine")
        #expect(
            try row("TOOL_INCOMPATIBLE").advice
                == "Its server at 100.96.140.41:7444 speaks another version: update the older of the two.")
        #expect(try row("TOOL_LATER").advice == "Can’t be used on this machine.")
        #expect(try row("TOOL_UNREACHABLE", server: "").advice == "Doesn’t answer on this machine.", "no server known")
    }

    @Test func writesTheServerOfAnAccountWithoutItsScheme() throws {
        func line(_ server: String, _ name: String) -> String? { ToolRow.Account(server: server, name: name)?.line }

        #expect(line("https://memory.example.com", "alanturing") == "alanturing on memory.example.com")
        #expect(line("https://[fd7a:115c::1]:7444", "alanturing") == "alanturing on [fd7a:115c::1]:7444")
        #expect(line("memory", "alanturing") == "alanturing on memory", "an address that is no URL, whole")
        #expect(line("https://100.96.140.41:7444", "") == "100.96.140.41:7444")
        #expect(line("", "alanturing") == "alanturing")
        #expect(ToolRow.Account(server: "", name: "") == nil, "an account that tells nothing shows nothing")
    }
}
