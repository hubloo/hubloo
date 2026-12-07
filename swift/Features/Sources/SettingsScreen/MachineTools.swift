import DesignSystem
import FeatureCore
import Foundation
import Kit
import SwiftUI

/// ToolRow is a tool installed on a machine, such as Colony, as Settings › Machines shows it under
/// the machine (docs/tools.md).
struct ToolRow: Identifiable, Equatable {
    /// id is the stable name of the tool.
    let id: String
    /// title is its name as people read it, which the service gives.
    let title: String
    /// version is its version; empty when unknown.
    let version: String
    /// account is where a tool that is per user keeps the work of the user, shown while the machine
    /// uses the tool; nil otherwise.
    var account: ToolRow.Account?
    /// advice says why the machine cannot use the tool and what to do; nil when it uses it.
    let advice: String?
    /// canJoin tells the user has not joined the tool on this machine, which the row offers to do.
    var canJoin = false

    /// notJoined is the problem of a tool that is per user, installed, that the asking user has not
    /// joined on the machine.
    static let notJoined = "TOOL_NOT_JOINED"

    /// rows are the rows of tools, in the order of the service: by name.
    static func rows(_ tools: [Hubloo_V1_Tool]) -> [ToolRow] {
        tools.map { tool in
            let account = tool.hasAccount ? Account(tool.account) : nil
            let advice = advice(for: tool.problem, server: account.flatMap { $0.server.isEmpty ? nil : $0.host })
            return ToolRow(
                id: tool.name, title: tool.title.isEmpty ? tool.name : tool.title, version: tool.version,
                account: advice == nil ? account : nil, advice: advice, canJoin: tool.problem == notJoined)
        }
    }

    /// advice is what a row says of problem, the code of the service; nil for none. server is the
    /// host of the server of a tool the user joined, which a tool that is per user names when the
    /// problem is its server rather than the tool on the machine; nil for another tool. A code this
    /// app does not know yet reads as a tool that cannot be used.
    static func advice(for problem: String, server: String? = nil) -> String? {
        switch (problem, server) {
        case ("", _):
            nil
        case ("TOOL_OUTDATED", _):
            String(localized: "Too old for Hubloo: update it.", bundle: #bundle)
        case ("TOOL_INCOMPATIBLE", let server?):
            String(
                localized: "Its server at \(server) speaks another version: update the older of the two.",
                bundle: #bundle)
        case ("TOOL_INCOMPATIBLE", nil):
            String(
                localized: "Doesn’t speak the version Hubloo speaks: update the older of the two.", bundle: #bundle)
        case ("TOOL_UNREACHABLE", let server?):
            String(
                localized:
                    "Its server at \(server) doesn’t answer. Check that it runs and that this machine reaches it.",
                bundle: #bundle)
        case ("TOOL_UNREACHABLE", nil):
            String(localized: "Doesn’t answer on this machine.", bundle: #bundle)
        case (notJoined, _):
            String(localized: "You haven’t joined it on this machine yet.", bundle: #bundle)
        default:
            String(localized: "Can’t be used on this machine.", bundle: #bundle)
        }
    }
}

extension ToolRow {
    /// Account is the server a tool keeps the work of the user on, and the name it knows them by.
    struct Account: Equatable {
        /// server is the address of the server, such as https://host:7444.
        let server: String
        /// name is the name the server knows the user by.
        let name: String

        /// Account reads what the service tells of it; nil when it tells nothing.
        init?(_ account: Hubloo_V1_ToolAccount) {
            self.init(server: account.server, name: account.name)
        }

        /// Account holds server and name; nil when both are empty.
        init?(server: String, name: String) {
            guard !server.isEmpty || !name.isEmpty else { return nil }
            self.server = server
            self.name = name
        }

        /// host is the server as the row shows it: its host and its port, without the scheme, the same
        /// https for every server; the address whole when it does not read as a URL.
        var host: String {
            guard let url = URLComponents(string: server), let host = url.host, !host.isEmpty else { return server }
            // An address of IPv6 keeps its brackets, so its port reads apart.
            let shown = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
            return url.port.map { "\(shown):\($0)" } ?? shown
        }

        /// line is what the row says of the account: the name of the user on the host of the server.
        var line: String {
            if name.isEmpty { return host }
            if server.isEmpty { return name }
            return String(localized: "\(name) on \(host)", bundle: #bundle)
        }
    }
}

/// ToolRowView is the row of a tool under its machine in Settings › Machines: its title and version,
/// then the account of the user while the machine uses it, the button that joins it while the user
/// has not, or what to do about its problem.
struct ToolRowView: View {
    let tool: ToolRow
    let join: () -> Void
    @Environment(\.theme) private var theme

    /// ToolRowView shows tool, and runs join as the user asks to join it.
    init(_ tool: ToolRow, join: @escaping () -> Void) {
        self.tool = tool
        self.join = join
    }

    var body: some View {
        SettingsRow {
            VStack(alignment: .leading, spacing: Spacing.xxxs) {
                SettingsRowTitle(tool.title)
                if let advice = tool.advice {
                    Text(advice)
                        .textStyle(.subtitle)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let account = tool.account {
                    Text(verbatim: account.line)
                        .textStyle(.subtitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(account.server)
                }
            }
            .padding(.vertical, Spacing.xs)
        } control: {
            HStack(spacing: Spacing.s) {
                if !tool.version.isEmpty {
                    Text(verbatim: tool.version).textStyle(.mono)
                }
                if tool.canJoin {
                    SecondaryButton(String(localized: "Join…", bundle: #bundle), action: join)
                } else if tool.advice == nil {
                    Image(.done)
                        .iconSize(.small)
                        .foregroundStyle(theme.success)
                        .accessibilityLabel(LocalizedStringResource("In use", bundle: #bundle))
                } else {
                    Image(.warning)
                        .iconSize(.small)
                        .foregroundStyle(theme.attention)
                        .accessibilityLabel(LocalizedStringResource("Not in use", bundle: #bundle))
                }
            }
        }
    }
}

/// ToolCommands are the commands Settings › Machines sends about the tools of a machine. The Store
/// sends them to the service of the machine; the tests record them.
@MainActor
protocol ToolCommands: AnyObject {
    /// Joins the asking user to the server of the tool name on the machine machineID with code, the
    /// pairing code its server printed, sealed for the service whose signing key has the key id
    /// pinnedKeyID; returns the tool as the user now sees it.
    @discardableResult
    func joinTool(_ name: String, on machineID: String, code: String, pinnedKeyID: String?) async throws
        -> Hubloo_V1_Tool
    /// Reads the tools of the machine machineID again.
    func loadTools(of machineID: String) async throws
    /// Returns the tools of the machine machineID last read; nil while none are.
    func tools(of machineID: String) -> [Hubloo_V1_Tool]?
}

extension Store: ToolCommands {}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private let previewTools = [
    ToolRow(id: "colony", title: "Colony", version: "v0.9.2", advice: nil),
    ToolRow(
        id: "remember", title: "Remember", version: "v0.4.0",
        account: ToolRow.Account(server: "https://100.96.140.41:7444", name: "alanturing"), advice: nil),
    ToolRow(
        id: "remember", title: "Remember", version: "v0.4.0", advice: ToolRow.advice(for: ToolRow.notJoined),
        canJoin: true),
    ToolRow(
        id: "remember", title: "Remember", version: "v0.4.0",
        advice: ToolRow.advice(for: "TOOL_UNREACHABLE", server: "100.96.140.41:7444")),
]

#Preview("Light") {
    SettingsGroup {
        ForEach(previewTools.indices, id: \.self) { ToolRowView(previewTools[$0]) {} }
    }
    .padding(Spacing.l)
    .previewEnvironment(.light)
}

#Preview("Dark") {
    SettingsGroup {
        ForEach(previewTools.indices, id: \.self) { ToolRowView(previewTools[$0]) {} }
    }
    .padding(Spacing.l)
    .previewEnvironment(.dark)
}
// swiftlint:enable design_system_text
