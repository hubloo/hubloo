import DesignSystem
import Kit

extension Symbol {
    /// machine is the symbol of a machine, reached through the network or not, as machine says of
    /// itself: for a machine of the network, a server when it runs Linux, a Mac mini when it runs
    /// macOS, a neutral machine until it said; the laptop for the Macs of the user.
    public static func machine(throughNetwork: Bool, _ machine: Hubloo_V1_Machine?) -> Symbol {
        guard throughNetwork else { return .laptop }
        switch machine?.os {
        case "linux": return .server
        case "darwin": return .macMini
        default: return .remoteMachine
        }
    }
}
