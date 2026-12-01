import SwiftUI

/// The mascots a user picks for the profile: original drawings, not icons.
public enum Mascot: String, CaseIterable, Sendable, Codable {
    case drop
    case robot
    case ghost
    case kitten

    /// The name of the mascot in the onboarding.
    public var title: String {
        switch self {
        case .drop: String(localized: "Drop", bundle: #bundle)
        case .robot: String(localized: "Robot", bundle: #bundle)
        case .ghost: String(localized: "Ghost", bundle: #bundle)
        case .kitten: String(localized: "Kitten", bundle: #bundle)
        }
    }
}

/// The eight background colors of the avatar. They are the same in both appearances: the avatar
/// is the user's, not a part of the theme.
public enum MascotBackground: String, CaseIterable, Sendable, Codable {
    case orange, blue, teal, green, purple, pink, ink, cream

    var rgb: UInt32 {
        switch self {
        case .orange: 0xFF7A45
        case .blue: 0x0A84FF
        case .teal: 0x30B0C7
        case .green: 0x34C759
        case .purple: 0xAF52DE
        case .pink: 0xFF375F
        case .ink: 0x1D1D1F
        case .cream: 0xF5E6C8
        }
    }

    /// The color itself.
    public var color: Color { Color(rgb: rgb) }
}

/// The six colors of the mascot drawn on its background.
public enum MascotColor: String, CaseIterable, Sendable, Codable {
    case white, ink, yellow, orange, sky, rose

    var rgb: UInt32 {
        switch self {
        case .white: 0xFFFFFF
        case .ink: 0x1D1D1F
        case .yellow: 0xFFD60A
        case .orange: 0xFF9F0A
        case .sky: 0x64D2FF
        case .rose: 0xFF6482
        }
    }

    /// The color itself.
    public var color: Color { Color(rgb: rgb) }
}

/// The avatar of a user: a mascot, its color, and the color of the square behind it. The eyes of
/// the mascot take the background color, as if cut through the drawing.
public struct MascotStyle: Hashable, Sendable, Codable {
    /// The drawing.
    public var mascot: Mascot
    /// The color of the square, and of the eyes.
    public var background: MascotBackground
    /// The color of the drawing.
    public var color: MascotColor

    /// The contrast below which a mascot melts into its background, the WCAG minimum for shapes.
    static let minimumContrast = 3.0

    /// An avatar of the given drawing and colors.
    public init(mascot: Mascot, background: MascotBackground, color: MascotColor) {
        self.mascot = mascot
        self.background = background
        self.color = color
    }

    /// The avatar of a new profile.
    public static let standard = MascotStyle(mascot: .drop, background: .orange, color: .ink)

    /// Whether the mascot stands out from its background enough to be recognized.
    public var isLegible: Bool {
        Self.isLegible(color, on: background)
    }

    /// Whether the given mascot color stands out from the given background.
    public static func isLegible(_ color: MascotColor, on background: MascotBackground) -> Bool {
        RGBA(rgb: color.rgb).contrast(with: RGBA(rgb: background.rgb)) >= minimumContrast
    }

    /// The avatar laid on background: a mascot color that would melt into it is swapped for the one
    /// suggested on it, so the avatar never ends up invisible.
    public func on(_ background: MascotBackground) -> MascotStyle {
        var style = self
        style.background = background
        if !style.isLegible { style.color = Self.suggestedColor(on: background) }
        return style
    }

    /// The avatar drawn in color, unless color would melt into the background: the avatar then keeps
    /// its own.
    public func colored(_ color: MascotColor) -> MascotStyle {
        guard Self.isLegible(color, on: background) else { return self }
        var style = self
        style.color = color
        return style
    }

    /// The color of the mascot proposed with a background: white or ink, whichever stands out more.
    public static func suggestedColor(on background: MascotBackground) -> MascotColor {
        let ground = RGBA(rgb: background.rgb)
        let white = RGBA(rgb: MascotColor.white.rgb).contrast(with: ground)
        let ink = RGBA(rgb: MascotColor.ink.rgb).contrast(with: ground)
        return white >= ink ? .white : .ink
    }
}
