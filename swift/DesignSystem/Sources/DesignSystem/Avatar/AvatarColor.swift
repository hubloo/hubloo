import SwiftUI

/// The eight colors of the square of an avatar. They are the same in both appearances: the avatar
/// is the user's, not a part of the theme.
public enum AvatarColor: String, CaseIterable, Sendable {
    case orange, blue, teal, green, purple, pink, ink, cream

    /// The color of a new profile.
    public static let standard = AvatarColor.orange

    var rgb: UInt32 {
        switch self {
        case .orange: 0xFF7A45
        case .blue: 0x0A84FF
        case .teal: 0x30B0C7
        case .green: 0x34C759
        case .purple: 0xA34BD4
        case .pink: 0xFF375F
        case .ink: 0x1D1D1F
        case .cream: 0xF5E6C8
        }
    }

    /// The color itself.
    public var color: Color { Color(rgb: rgb) }

    /// The color of the letter laid on it: white or ink, whichever stands out more.
    public var letterColor: Color { Color(rgb: letterRGB) }

    var letterRGB: UInt32 {
        let ground = RGBA(rgb: rgb)
        let white: UInt32 = 0xFFFFFF
        let ink = AvatarColor.ink.rgb
        return RGBA(rgb: white).contrast(with: ground) >= RGBA(rgb: ink).contrast(with: ground) ? white : ink
    }

    /// title names the color, for accessibility.
    public var title: String {
        switch self {
        case .orange: String(localized: "Orange", bundle: #bundle)
        case .blue: String(localized: "Blue", bundle: #bundle)
        case .teal: String(localized: "Teal", bundle: #bundle)
        case .green: String(localized: "Green", bundle: #bundle)
        case .purple: String(localized: "Purple", bundle: #bundle)
        case .pink: String(localized: "Pink", bundle: #bundle)
        case .ink: String(localized: "Ink", bundle: #bundle)
        case .cream: String(localized: "Cream", bundle: #bundle)
        }
    }
}
