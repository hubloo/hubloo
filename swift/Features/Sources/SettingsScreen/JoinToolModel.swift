import FeatureCore
import Foundation
import Kit
import Network
import Observation

/// JoinToolFailure is why the user could not join the server of a tool, in words for the user,
/// after what the service answered (docs/tools.md, the errors of JoinTool).
enum JoinToolFailure: Equatable, Sendable {
    /// notACode: the server of the tool reads no pairing code in the text pasted.
    case notACode
    /// codeRefused: the server of the tool refused the code: used, expired, burnt or mistyped.
    case codeRefused
    /// tooManyAttempts: the server of the tool holds back the joins of this machine for a while.
    case tooManyAttempts
    /// outdated: the tool on the machine is too old to join, or to join a server of the kind the
    /// code names.
    case outdated
    /// incompatible: the server of the tool serves no version of its API the tool on the machine
    /// speaks (409).
    case incompatible
    /// machineProblem: the tool on the machine cannot join as it stands, its home or its files to
    /// mend, which its doctor tells (409).
    case machineProblem
    /// nameRefused: the server of the tool refused the name of the machine.
    case nameRefused
    /// notJoinable: the service knows no tool of that name that is joined per user (404).
    case notJoinable
    /// notInstalled: the tool is no longer installed on the machine (409 TOOL_NOT_INSTALLED).
    case notInstalled
    /// unreadable: the service of the machine could not read the code the app sent, as a seal that
    /// does not open (400 INVALID_ARGUMENT); sending it again may do.
    case unreadable
    /// serverUnreachable: the server of the tool does not answer the machine (503), or not before the
    /// service gave up the join (504).
    case serverUnreachable
    /// keysUnproven: the machine did not prove the keys the code would be sealed for; the code did
    /// not leave.
    case keysUnproven
    /// machineUnreachable: the app does not reach the machine.
    case machineUnreachable
    /// timedOut: the machine did not answer in time, and its tools could not be read since: it may
    /// still be joining.
    case timedOut
    /// timedOutUnjoined: the machine did not answer in time, and its tools, read again, show the tool
    /// not joined.
    case timedOutUnjoined
    /// other: anything else.
    case other

    /// JoinToolFailure reads error, thrown joining the tool.
    init(_ error: any Error) {
        switch error {
        case let error as APIError: self.init(status: error.status, code: error.code)
        case RemoteMachineError.serverKeyMismatch, RemoteMachineError.serverProofMismatch,
            RemoteMachineError.invalidServerKeys:
            self = .keysUnproven
        case is TimeoutError: self = .timedOut
        case is StoreError, is NWError, is HTTPError, is WebSocketError, is URLError, is POSIXError:
            self = .machineUnreachable
        default: self = .other
        }
    }

    /// JoinToolFailure reads the status the service answered and its stable code, which, for a code
    /// the server of the tool refused, is the one of the tool.
    init(status: Int, code: String) {
        self =
            switch (status, code) {
            case (_, "RATE_LIMITED"), (429, _): .tooManyAttempts
            case (400, _): Self.refusal(code)
            case (404, _): .notJoinable
            case (409, _): Self.conflict(code)
            case (503, _), (504, _): .serverUnreachable
            default: .other
            }
    }

    /// refusal reads the code of a 400: the server of the tool, or the tool, refused the join.
    private static func refusal(_ code: String) -> JoinToolFailure {
        switch code {
        case "INVALID_PAIRING_CODE": .notACode
        case "UNSUPPORTED_MODE": .outdated
        case "JOIN_NAME_REFUSED": .nameRefused
        case "INVALID_ARGUMENT": .unreadable
        default: .codeRefused
        }
    }

    /// conflict reads the code of a 409: the tool on the machine cannot join as it stands.
    private static func conflict(_ code: String) -> JoinToolFailure {
        switch code {
        case "TOOL_NOT_INSTALLED": .notInstalled
        case "TOOL_OUTDATED": .outdated
        case "TOOL_INCOMPATIBLE": .incompatible
        // Its home or its files, as PAIRING_EXPOSED, KEY_EXPOSED or INVALID_HOME.
        default: .machineProblem
        }
    }

    /// message says what went wrong and what to do about it, in Markdown: doctor is the command that
    /// tells what is wrong with the tool on a machine, nil for a tool the app knows none of.
    func message(doctor: String?) -> String {
        switch self {
        case .notACode, .codeRefused, .tooManyAttempts, .nameRefused: refusal
        case .outdated, .incompatible, .machineProblem, .notJoinable, .notInstalled, .unreadable:
            problem(doctor: doctor)
        case .serverUnreachable, .keysUnproven, .machineUnreachable, .timedOut, .timedOutUnjoined, .other:
            unreached
        }
    }

    /// refusal is what the server of the tool refused, in words.
    private var refusal: String {
        switch self {
        case .notACode:
            String(localized: "This isn’t a pairing code. Copy the whole code its server printed.", bundle: #bundle)
        case .tooManyAttempts: String(localized: "Too many attempts. Wait a minute, then try again.", bundle: #bundle)
        case .nameRefused:
            String(
                localized:
                    "Its server refused the name of this machine: it may be too long, or hold unusual characters.",
                bundle: #bundle)
        default:
            String(
                localized: "The server refused this code: it was used, it expired, or it was mistyped. Make a new one.",
                bundle: #bundle)
        }
    }

    /// problem is what keeps the tool on the machine from joining, in words, sending the user to doctor
    /// for a problem of its home or its files.
    private func problem(doctor: String?) -> String {
        switch self {
        case .outdated:
            String(localized: "Too old to join this server: update it on this machine.", bundle: #bundle)
        case .incompatible:
            String(localized: "Its server speaks another version: update the older of the two.", bundle: #bundle)
        case .notJoinable: String(localized: "The service of this machine can’t join this tool.", bundle: #bundle)
        case .notInstalled: String(localized: "It’s no longer installed on this machine.", bundle: #bundle)
        case .unreadable: String(localized: "This machine couldn’t read the code. Try again.", bundle: #bundle)
        default:
            if let doctor {
                String(
                    localized: "It can’t join from this machine as it stands: run `\(doctor)` on it to see why.",
                    bundle: #bundle)
            } else {
                String(localized: "It can’t join from this machine as it stands.", bundle: #bundle)
            }
        }
    }

    /// unreached is what kept the join from reaching its end, in words.
    private var unreached: String {
        switch self {
        case .serverUnreachable:
            String(
                localized: "Its server doesn’t answer. Check that it runs and that this machine reaches it.",
                bundle: #bundle)
        case .keysUnproven:
            String(localized: "This machine doesn’t prove its key, so the code wasn’t sent.", bundle: #bundle)
        case .machineUnreachable: String(localized: "Can’t reach this machine.", bundle: #bundle)
        case .timedOut:
            String(
                localized:
                    "The machine didn’t answer in time. It may still be joining: check its row before trying again.",
                bundle: #bundle)
        case .timedOutUnjoined:
            String(localized: "The machine didn’t answer in time, and hasn’t joined. Try again.", bundle: #bundle)
        default: String(localized: "Couldn’t join its server.", bundle: #bundle)
        }
    }
}

/// JoinToolModel joins the user to the server of a tool of a machine, such as Remember, with the
/// pairing code its server printed: the user pastes it, the service of the machine joins with it,
/// and the row of the tool shows what the service answers. The code goes sealed for the service, as
/// the secrets of the settings do; the model forgets it once the join succeeds, and nothing logs it.
@MainActor @Observable
final class JoinToolModel {
    /// tool is the stable name of the tool to join.
    let tool: String
    /// machineID is the machine the tool runs on.
    let machineID: String
    /// codePrefix is how the pairing codes of the tool start, followed by base64url; nil for a tool
    /// whose codes the app does not know.
    let codePrefix: String?
    /// text is the text pasted.
    var text = ""
    /// isJoining tells the join is under way, or the tools of the machine are read again after one
    /// that timed out.
    private(set) var isJoining = false
    /// failure is why the last attempt failed, until the next one.
    private(set) var failure: JoinToolFailure?

    /// JoinToolModel joins tool on the machine machineID, whose codes start with codePrefix, nothing
    /// pasted yet.
    init(tool: String, machineID: String, codePrefix: String? = nil) {
        self.tool = tool
        self.machineID = machineID
        self.codePrefix = codePrefix
    }

    /// code is the pairing code in the text pasted: the one that starts with codePrefix, so that a
    /// whole command copied, as `remember join remember1:…`, or a code between quotes, joins too;
    /// the text without the white space around it otherwise.
    var code: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let codePrefix, let start = trimmed.range(of: codePrefix) else { return trimmed }
        let base64URL = trimmed[start.upperBound...].prefix {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
        return codePrefix + base64URL
    }

    /// canJoin tells whether a code is pasted and no join runs.
    var canJoin: Bool {
        !isJoining && !code.isEmpty
    }

    /// join joins the tool with the code pasted through commands, sealed for the key pins says the
    /// machine holds, and returns whether it did. A join the machine does not answer in time may have
    /// gone through: the model reads the tools of the machine again before it lets the user join
    /// again, so that a second join does not spend a code the first used.
    @discardableResult
    func join(through commands: any ToolCommands, pins: any PinnedKeys) async -> Bool {
        guard canJoin else { return false }
        isJoining = true
        failure = nil
        defer { isJoining = false }
        do {
            try await commands.joinTool(tool, on: machineID, code: code, pinnedKeyID: pins.pinnedKeyID(of: machineID))
        } catch {
            let failure = JoinToolFailure(error)
            guard failure == .timedOut else {
                self.failure = failure
                return false
            }
            switch await joined(through: commands) {
            case true?: break
            case false?:
                self.failure = .timedOutUnjoined
                return false
            case nil:
                self.failure = .timedOut
                return false
            }
        }
        text = ""
        return true
    }

    /// joined reads the tools of the machine again through commands and tells whether the tool holds
    /// an account now, which only a join gives; nil when they cannot be read.
    private func joined(through commands: any ToolCommands) async -> Bool? {
        guard (try? await commands.loadTools(of: machineID)) != nil, let tools = commands.tools(of: machineID) else {
            return nil
        }
        return tools.contains { $0.name == tool && $0.hasAccount }
    }
}
