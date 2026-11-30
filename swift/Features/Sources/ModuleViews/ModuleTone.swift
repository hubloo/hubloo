import DesignSystem
import SwiftUI

/// ModuleTone is the color role of a piece of a node, among those of the theme. The default color
/// of the place is no tone at all.
public enum ModuleTone: Equatable, Sendable, CaseIterable {
    /// The grey of secondary text.
    case secondary
    /// The accent.
    case accent
    /// Success, green.
    case success
    /// Attention, orange.
    case warning
    /// Danger, red.
    case danger
    /// Merged, purple.
    case merged

    /// The tone of a text of this role: the darker text colors of the theme, which read on every
    /// surface.
    public var textTone: TextTone {
        switch self {
        case .secondary: .secondary
        case .accent: .accent
        case .success: .success
        case .warning: .attention
        case .danger: .danger
        case .merged: .merged
        }
    }

    /// The color of the tone in theme, for icons and bars only: a text takes textTone.
    public func color(in theme: Theme) -> Color {
        switch self {
        case .secondary: theme.textSecondary
        case .accent: theme.accent
        case .success: theme.success
        case .warning: theme.attention
        case .danger: theme.danger
        case .merged: theme.merged
        }
    }
}
