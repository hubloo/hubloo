import Foundation
import Kit

/// ToolRow is a tool installed on a machine, such as Colony, as Settings › Machines shows it under
/// the machine (docs/tools.md).
struct ToolRow: Identifiable, Equatable {
    /// id is the stable name of the tool.
    let id: String
    /// title is its name as people read it, which the service gives.
    let title: String
    /// version is its version; empty when unknown.
    let version: String
    /// advice says why the machine cannot use the tool and what to do; nil when it uses it.
    let advice: String?

    /// rows are the rows of tools, in the order of the service: by name.
    static func rows(_ tools: [Hubloo_V1_Tool]) -> [ToolRow] {
        tools.map { tool in
            ToolRow(
                id: tool.name, title: tool.title.isEmpty ? tool.name : tool.title, version: tool.version,
                advice: advice(for: tool.problem))
        }
    }

    /// advice is what a row says of problem, the code of the service; nil for none. A code this
    /// app does not know yet reads as a tool that cannot be used.
    static func advice(for problem: String) -> String? {
        switch problem {
        case "":
            nil
        case "TOOL_OUTDATED":
            String(localized: "Too old for Hubloo: update it.", bundle: #bundle)
        case "TOOL_INCOMPATIBLE":
            String(
                localized: "Doesn’t speak the version Hubloo speaks: update the older of the two.", bundle: #bundle)
        case "TOOL_UNREACHABLE":
            String(localized: "Doesn’t answer on this machine.", bundle: #bundle)
        default:
            String(localized: "Can’t be used on this machine.", bundle: #bundle)
        }
    }
}
