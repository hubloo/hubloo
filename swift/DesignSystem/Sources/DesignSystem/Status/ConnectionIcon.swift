import SwiftUI

/// ConnectionStatus is how the app stands with a machine, drawn as an icon alone.
public enum ConnectionStatus: Sendable, Hashable, CaseIterable {
    /// Connected: what the machine does shows as it happens. A green check.
    case live
    /// Connecting, or connecting again after a short break: a rotating spinner.
    case connecting
    /// Out of reach for a while: what it showed stays, read only. A struck network, grey.
    case offline
    /// Its service is too old for this app: an orange warning.
    case outdated
    /// It refuses the key of the person, who pairs with it again: a struck key, red.
    case keyRefused
    /// It does not prove the key it was paired with: a shield with a warning, red.
    case untrusted

    /// The name of the state, which VoiceOver says in place of the icon and the pointer shows.
    var labelResource: LocalizedStringResource {
        switch self {
        case .live: LocalizedStringResource("Connected", bundle: #bundle)
        case .connecting: LocalizedStringResource("Connecting", bundle: #bundle)
        case .offline: LocalizedStringResource("Offline", bundle: #bundle)
        case .outdated: LocalizedStringResource("Service out of date", bundle: #bundle)
        case .keyRefused: LocalizedStringResource("Key refused", bundle: #bundle)
        case .untrusted: LocalizedStringResource("Key not proven", bundle: #bundle)
        }
    }

    /// The name of the state in the language of locale.
    func label(in locale: Locale) -> String {
        labelResource.string(in: locale)
    }

    /// The symbol of the state; `connecting` is a spinner rather than a symbol.
    var symbol: Symbol? {
        switch self {
        case .live: .done
        case .connecting: nil
        case .offline: .offline
        case .outdated: .warning
        case .keyRefused: .keyRefused
        case .untrusted: .untrusted
        }
    }

    /// The color of the symbol of the state; nil for the spinner, which takes its own.
    func color(in theme: Theme) -> Color? {
        switch self {
        case .live: theme.success
        case .connecting: nil
        case .offline: theme.textSecondary
        case .outdated: theme.attention
        case .keyRefused, .untrusted: theme.danger
        }
    }
}

/// ConnectionIcon is the state of the connection of a machine, an icon alone: the pointer and
/// VoiceOver tell its name, or help when given, such as what to do about it.
public struct ConnectionIcon: View {
    let status: ConnectionStatus
    let size: IconSize
    let help: String?
    @Environment(\.theme) private var theme

    /// The icon of status, at one of the icon sizes; help replaces its name on the pointer.
    public init(_ status: ConnectionStatus, size: IconSize = .medium, help: String? = nil) {
        self.status = status
        self.size = size
        self.help = help
    }

    public var body: some View {
        icon
            .help(help.map { Text($0) } ?? Text(status.labelResource))
            .accessibilityElement()
            .accessibilityLabel(Text(status.labelResource))
            .accessibilityHint(help.map { Text($0) } ?? Text(verbatim: ""))
    }

    @ViewBuilder private var icon: some View {
        if let symbol = status.symbol {
            Image(symbol)
                .iconSize(size)
                .foregroundStyle(status.color(in: theme) ?? theme.textSecondary)
        } else {
            // The spinner stands in the place of a symbol, its baseline included: a row aligned on the
            // baseline of its text keeps its height as the state changes.
            Image(Symbol.done)
                .iconSize(size)
                .hidden()
                .overlay { Spinner(size: size) }
        }
    }
}

#Preview("Light") {
    HStack(spacing: Spacing.l) {
        ForEach(ConnectionStatus.allCases, id: \.self) { ConnectionIcon($0) }
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    HStack(spacing: Spacing.l) {
        ForEach(ConnectionStatus.allCases, id: \.self) { ConnectionIcon($0) }
    }
    .previewSurface(.dark)
}
