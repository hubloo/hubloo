import FeatureCore
import Foundation
import Kit
import Testing

@testable import SettingsScreen

/// Pins are the keys the machines of a test must hold, by machine id, as the connections of the
/// machines tell them.
private struct Pins: PinnedKeys {
    let keys: [String: String]

    func pinnedKeyID(of machineID: String) -> String? { keys[machineID] }
}

/// Joins records the joins of tools a test asks for, answering them with answer, and the machines
/// whose tools it reads again, reading them with read and running whileReading meanwhile.
@MainActor
private final class Joins: ToolCommands {
    struct Join: Equatable {
        let name: String
        let machineID: String
        let code: String
        let pinnedKeyID: String?
    }

    private(set) var joins: [Join] = []
    private(set) var reads: [String] = []
    private(set) var tools: [Hubloo_V1_Tool]?
    var answer: () throws -> Hubloo_V1_Tool = { Hubloo_V1_Tool() }
    var read: () throws -> [Hubloo_V1_Tool] = { [] }
    var whileReading: () -> Void = {}

    func joinTool(_ name: String, on machineID: String, code: String, pinnedKeyID: String?) async throws
        -> Hubloo_V1_Tool
    {
        joins.append(Join(name: name, machineID: machineID, code: code, pinnedKeyID: pinnedKeyID))
        return try answer()
    }

    func loadTools(of machineID: String) async throws {
        reads.append(machineID)
        whileReading()
        tools = try read()
    }

    func tools(of machineID: String) -> [Hubloo_V1_Tool]? { tools }
}

/// remember is the tool Remember as the service answers it, with account when the user joined it.
private func remember(account server: String? = nil) -> Hubloo_V1_Tool {
    .with {
        $0.name = "remember"
        if let server {
            $0.account = .with {
                $0.server = server
                $0.name = "alanturing"
            }
        } else {
            $0.problem = "TOOL_NOT_JOINED"
        }
    }
}

@MainActor @Suite struct JoinToolModelTests {
    private let commands = Joins()
    private let pins = Pins(keys: ["mch_turing": "server-key"])

    @Test func joinsWithTheCodeSealedForTheKeyOfTheMachineThenForgetsIt() async {
        let model = JoinToolModel(tool: "remember", machineID: "mch_turing")
        model.text = "  remember1:CgRjb2Rl\n"

        #expect(await model.join(through: commands, pins: pins))

        #expect(
            commands.joins == [
                .init(name: "remember", machineID: "mch_turing", code: "remember1:CgRjb2Rl", pinnedKeyID: "server-key")
            ])
        #expect(model.text.isEmpty, "the code is not kept once used")
        #expect(model.failure == nil)
        #expect(!model.isJoining)
    }

    @Test func joinsNothingWithoutACode() async {
        let model = JoinToolModel(tool: "remember", machineID: "mch_turing")
        for text in ["", "  \n"] {
            model.text = text
            #expect(!model.canJoin)
            #expect(await model.join(through: commands, pins: pins) == false)
        }
        #expect(commands.joins.isEmpty)
    }

    @Test func keepsTheCodeAndSaysWhyTheJoinFailed() async {
        let model = JoinToolModel(tool: "remember", machineID: "mch_turing")
        model.text = "remember1:CgRjb2Rl"
        commands.answer = { throw APIError(status: 400, code: "PAIRING_REFUSED", message: "") }

        #expect(await model.join(through: commands, pins: pins) == false)

        #expect(model.failure == .codeRefused)
        #expect(model.text == "remember1:CgRjb2Rl", "the user may correct it")
        #expect(model.canJoin)
        #expect(commands.reads.isEmpty, "the service answered: the row already tells the truth")

        commands.answer = { Hubloo_V1_Tool() }
        #expect(await model.join(through: commands, pins: pins))
        #expect(model.failure == nil, "a new attempt clears the last failure")
    }

    @Test(arguments: [
        ("remember join remember1:CgRjb2Rl", "remember1:CgRjb2Rl"),
        ("  remember1:CgRjb2Rl\n", "remember1:CgRjb2Rl"),
        ("\"remember1:Cg-R_jb2Rl\".", "remember1:Cg-R_jb2Rl"),
        ("Pairing code: remember1:CgRjb2Rl (expires in 10 minutes)", "remember1:CgRjb2Rl"),
        (" not a code ", "not a code"),
    ])
    func findsTheCodeInTheTextPasted(text: String, code: String) {
        let model = JoinToolModel(tool: "remember", machineID: "mch_turing", codePrefix: "remember1:")
        model.text = text
        #expect(model.code == code)
    }

    @Test func takesTheTextPastedWholeForAToolWhoseCodesItDoesNotKnow() {
        let model = JoinToolModel(tool: "later", machineID: "mch_turing")
        model.text = " later join later1:abc \n"
        #expect(model.code == "later join later1:abc")
    }

    @Test func readsTheToolsAgainBeforeOfferingToJoinAgainAfterAJoinThatTimedOut() async {
        let model = JoinToolModel(tool: "remember", machineID: "mch_turing")
        model.text = "remember1:CgRjb2Rl"
        commands.answer = { throw TimeoutError() }
        commands.read = { [remember()] }
        var couldJoin: Bool?
        commands.whileReading = { couldJoin = model.canJoin }

        #expect(await model.join(through: commands, pins: pins) == false)

        #expect(commands.reads == ["mch_turing"], "the machine may have joined meanwhile")
        #expect(couldJoin == false, "no second join spends the code before the tools tell")
        #expect(model.failure == .timedOutUnjoined)
        #expect(model.canJoin)
    }

    @Test func takesAJoinThatTimedOutForDoneOnceTheToolShowsItsAccount() async {
        let model = JoinToolModel(tool: "remember", machineID: "mch_turing")
        model.text = "remember1:CgRjb2Rl"
        commands.answer = { throw TimeoutError() }
        commands.read = { [remember(account: "https://100.96.140.41:7444")] }

        #expect(await model.join(through: commands, pins: pins))

        #expect(model.failure == nil)
        #expect(model.text.isEmpty, "the code is not kept once used")
    }

    @Test func staysUnsureOfAJoinThatTimedOutWhileTheToolsCannotBeRead() async {
        let model = JoinToolModel(tool: "remember", machineID: "mch_turing")
        model.text = "remember1:CgRjb2Rl"
        commands.answer = { throw TimeoutError() }
        commands.read = { throw TimeoutError() }

        #expect(await model.join(through: commands, pins: pins) == false)

        #expect(model.failure == .timedOut)
        #expect(model.text == "remember1:CgRjb2Rl")
    }

    @Test(arguments: [
        (400, "INVALID_PAIRING_CODE", JoinToolFailure.notACode), (400, "PAIRING_REFUSED", .codeRefused),
        (400, "JOIN_REFUSED", .codeRefused), (400, "RATE_LIMITED", .tooManyAttempts), (429, "", .tooManyAttempts),
        (400, "UNSUPPORTED_MODE", .outdated), (400, "JOIN_NAME_REFUSED", .nameRefused),
        (400, "INVALID_ARGUMENT", .unreadable),
        (404, "TOOL_NOT_FOUND", .notJoinable), (409, "TOOL_NOT_INSTALLED", .notInstalled),
        (409, "TOOL_OUTDATED", .outdated), (409, "TOOL_INCOMPATIBLE", .incompatible),
        (409, "PAIRING_EXPOSED", .machineProblem), (409, "KEY_EXPOSED", .machineProblem),
        (409, "INVALID_HOME", .machineProblem), (503, "TOOL_UNREACHABLE", .serverUnreachable),
        (504, "DEADLINE_EXCEEDED", .serverUnreachable), (500, "INTERNAL", .other),
    ])
    func readsWhatTheServiceAnswered(status: Int, code: String, failure: JoinToolFailure) {
        #expect(JoinToolFailure(APIError(status: status, code: code, message: "")) == failure)
    }

    @Test func readsWhatKeptTheCodeFromLeaving() {
        #expect(JoinToolFailure(RemoteMachineError.serverKeyMismatch) == .keysUnproven)
        #expect(JoinToolFailure(RemoteMachineError.invalidServerKeys) == .keysUnproven)
        #expect(JoinToolFailure(StoreError.unknownMachine("mch_turing")) == .machineUnreachable)
        #expect(JoinToolFailure(TimeoutError()) == .timedOut)
        #expect(JoinToolFailure(URLError(.cannotConnectToHost)) == .machineUnreachable)
        #expect(JoinToolFailure(CancellationError()) == .other)
    }

    @Test func tellsEveryFailureInItsOwnWords() {
        let failures: [JoinToolFailure] = [
            .notACode, .codeRefused, .tooManyAttempts, .outdated, .incompatible, .machineProblem, .nameRefused,
            .notJoinable, .notInstalled, .unreadable, .serverUnreachable, .keysUnproven, .machineUnreachable,
            .timedOut, .timedOutUnjoined, .other,
        ]
        #expect(Set(failures.map { $0.message(doctor: "remember doctor") }).count == failures.count)
        #expect(JoinToolFailure.keysUnproven.message(doctor: nil).contains("wasn’t sent"))
        #expect(JoinToolFailure.outdated.message(doctor: nil).contains("update it"))
    }

    @Test func sendsTheUserToTheDoctorOfTheToolForAProblemOfTheMachine() {
        #expect(JoinToolFailure.machineProblem.message(doctor: "remember doctor").contains("`remember doctor`"))
        #expect(
            JoinToolFailure.machineProblem.message(doctor: nil) == "It can’t join from this machine as it stands.",
            "no command the app does not know")
        #expect(
            JoinToolFailure.codeRefused.message(doctor: "remember doctor")
                == JoinToolFailure.codeRefused.message(doctor: nil))
    }
}

@Suite struct ToolJoinTests {
    private func join(_ id: String, title: String) -> ToolJoin {
        ToolJoin(
            machineID: "mch_turing", machineName: "Turing",
            tool: ToolRow(id: id, title: title, version: "", advice: nil, canJoin: true))
    }

    @Test func tellsWhereTheCodeOfRememberComesFrom() {
        let remember = join("remember", title: "Remember")

        #expect(remember.prompt.contains("`remember pair`"))
        #expect(remember.codePrefix == "remember1:")
        #expect(remember.placeholder == "remember1:…")
        #expect(remember.doctor == "remember doctor")
        #expect(remember.id == "mch_turing/remember")
    }

    @Test func asksAnyOtherToolForTheCodeOfItsServer() {
        let other = join("later", title: "Later")

        #expect(other.prompt == "Paste the pairing code its server printed.")
        #expect(other.codePrefix == nil)
        #expect(other.placeholder.isEmpty)
        #expect(other.doctor == nil)
    }
}
