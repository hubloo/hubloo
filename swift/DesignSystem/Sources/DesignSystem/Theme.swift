import SwiftUI

/// The colors of the app, named by their role. A theme is one set of values for these roles; the
/// views never name a color themselves.
public struct Theme: Sendable {
    /// The background of the window.
    public var background: Color
    /// The cards laid on the background.
    public var surface: Color
    /// The grey surfaces grouping rows inside a card.
    public var surfaceSecondary: Color
    /// A grey button or card, or a field of card color in a grey group, under the pointer.
    public var surfaceSecondaryHover: Color
    /// The main text, and the fill of the strongest button.
    public var textPrimary: Color
    /// The fill of the strongest button under the pointer.
    public var textPrimaryHover: Color
    /// The secondary, grey text.
    public var textSecondary: Color
    /// The accent of selections and primary actions.
    public var accent: Color
    /// The accent behind white text: the highlighted row of a menu or a suggestion list.
    public var accentFill: Color
    /// The filled accent button under the pointer.
    public var accentFillHover: Color
    /// The faint accent line around the active chat of a group of chats.
    public var activeOutline: Color
    /// The soft fill of the block of a group of chats in the sidebar.
    public var groupFill: Color
    /// The fill of the block of the group of chats the window shows, tinted by the accent.
    public var groupShownFill: Color
    /// The tint over a place a drag hovers, where it may land.
    public var dropFill: Color
    /// The tint over a place a drag hovers, where it may not land.
    public var dropRefusedFill: Color
    /// The accent as text, darker than the accent so it reads on light surfaces.
    public var accentText: Color
    /// Success: a check that passed, a finished session.
    public var success: Color
    /// Attention: an unread session.
    public var attention: Color
    /// Attention as text, darker than the dot so it reads on light surfaces.
    public var attentionText: Color
    /// Danger: a failure.
    public var danger: Color
    /// Danger behind white text: the filled button of an action that cannot be undone.
    public var dangerFill: Color
    /// The filled button of an action that cannot be undone under the pointer.
    public var dangerFillHover: Color
    /// A merged pull request.
    public var merged: Color
    /// Merged as text, darker than the icon in light and lighter in dark so it reads on every surface.
    public var mergedText: Color
    /// The added lines of a diff as text, and success written in words.
    public var addition: Color
    /// The removed lines of a diff as text, and danger written in words.
    public var removal: Color
    /// The background of an added line in a diff.
    public var additionBackground: Color
    /// The background of a removed line in a diff.
    public var removalBackground: Color
    /// The well of card color a nested content sits in, inside a grey surface.
    public var surfaceWell: Color
    /// The light fill of a selected row, a hovered or open control, the track of a segmented control.
    public var fill: Color
    /// The fainter fill of a row under the pointer, so a hovered row never looks selected.
    public var hoverFill: Color
    /// The light fill as it shows on the background, opaque: a filled button looks the same on the
    /// background and on a card.
    public var solidFill: Color
    /// The darker fill of a filled button under the pointer when it lies on a card, whose surface
    /// segmentSelected would melt into.
    public var strongFill: Color
    /// The selected segment of a segmented control, raised above its track.
    public var segmentSelected: Color
    /// The track of a progress bar and the thin separators.
    public var separator: Color
    /// The floating lists laid over the conversation: the "/" and "@" suggestions.
    public var menu: Color
    /// The bubble of a message of the user.
    public var userBubble: Color
    /// The tint laid on the Liquid Glass of the composer and the floating elements.
    public var glass: Color
    /// The highlight of the matched words of a search.
    public var highlight: Color
    /// Text and icons laid on the accent fill.
    public var onAccent: Color
    /// The fill of a round button of an action that destroys nothing, under an icon in onAccent.
    public var actionNeutral: Color
    /// The shadow of a raised element: a selected segment, a menu, a dragged block.
    public var shadow: Color
    /// The shadow of a card: very light in the light appearance, none in the dark.
    public var cardShadow: Color
    /// The keywords of code.
    public var syntaxKeyword: Color
    /// The strings of code.
    public var syntaxString: Color
    /// The numbers of code.
    public var syntaxNumber: Color
    /// The comments of code.
    public var syntaxComment: Color
    /// The type names of code.
    public var syntaxType: Color
    /// The functions of code.
    public var syntaxFunction: Color
    /// The keys of JSON and YAML.
    public var syntaxProperty: Color
    /// The headers of code: the hunks of a diff, the headings of Markdown.
    public var syntaxMeta: Color
    /// The bar of a quote and the horizontal rules of a message.
    public var rule: Color

    /// The theme of the app: light and dark values adapt to the appearance of the Mac.
    public static let standard = Theme(palette: .standard)

    // A line per color, and nothing else.
    // swiftlint:disable:next function_body_length
    init(palette: Palette) {
        background = Color(palette.background)
        surface = Color(palette.surface)
        surfaceSecondary = Color(palette.surfaceSecondary)
        surfaceSecondaryHover = Color(palette.surfaceSecondaryHover)
        textPrimary = Color(palette.textPrimary)
        textPrimaryHover = Color(palette.textPrimaryHover)
        textSecondary = Color(palette.textSecondary)
        accent = Color(palette.accent)
        accentFill = Color(palette.accentFill)
        accentFillHover = Color(palette.accentFillHover)
        activeOutline = Color(palette.activeOutline)
        groupFill = Color(palette.groupFill)
        groupShownFill = Color(palette.groupShownFill)
        dropFill = Color(palette.dropFill)
        dropRefusedFill = Color(palette.dropRefusedFill)
        accentText = Color(palette.accentText)
        success = Color(palette.success)
        attention = Color(palette.attention)
        attentionText = Color(palette.attentionText)
        danger = Color(palette.danger)
        dangerFill = Color(palette.dangerFill)
        dangerFillHover = Color(palette.dangerFillHover)
        merged = Color(palette.merged)
        mergedText = Color(palette.mergedText)
        addition = Color(palette.addition)
        removal = Color(palette.removal)
        additionBackground = Color(palette.additionBackground)
        removalBackground = Color(palette.removalBackground)
        surfaceWell = Color(palette.surfaceWell)
        fill = Color(palette.fill)
        hoverFill = Color(palette.hoverFill)
        solidFill = Color(palette.solidFill)
        strongFill = Color(palette.strongFill)
        segmentSelected = Color(palette.segmentSelected)
        separator = Color(palette.separator)
        menu = Color(palette.menu)
        userBubble = Color(palette.userBubble)
        glass = Color(palette.glass)
        highlight = Color(palette.highlight)
        onAccent = Color(palette.onAccent)
        actionNeutral = Color(palette.actionNeutral)
        shadow = Color(palette.shadow)
        cardShadow = Color(palette.cardShadow)
        syntaxKeyword = Color(palette.syntaxKeyword)
        syntaxString = Color(palette.syntaxString)
        syntaxNumber = Color(palette.syntaxNumber)
        syntaxComment = Color(palette.syntaxComment)
        syntaxType = Color(palette.syntaxType)
        syntaxFunction = Color(palette.syntaxFunction)
        syntaxProperty = Color(palette.syntaxProperty)
        syntaxMeta = Color(palette.syntaxMeta)
        rule = Color(palette.rule)
    }

    /// The color of code of the given kind.
    public func syntaxColor(_ kind: SyntaxKind) -> Color {
        switch kind {
        case .keyword: syntaxKeyword
        case .string: syntaxString
        case .number: syntaxNumber
        case .comment: syntaxComment
        case .type: syntaxType
        case .function: syntaxFunction
        case .property: syntaxProperty
        case .inserted: addition
        case .deleted: removal
        case .meta: syntaxMeta
        }
    }
}

extension EnvironmentValues {
    /// The theme of the views below.
    @Entry public var theme: Theme = .standard
}

extension Color {
    /// A color with a value for the light appearance and one for the dark.
    init(_ swatch: Swatch) {
        self.init(platformLight: swatch.light, dark: swatch.dark)
    }

    /// A color that stays the same in both appearances, as 0xRRGGBB.
    init(rgb: UInt32) {
        let rgba = RGBA(rgb: rgb)
        self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue)
    }
}

/// The components of a color written as 0xRRGGBB, between 0 and 1.
struct RGBA: Sendable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var opacity: Double

    init(red: Double, green: Double, blue: Double, opacity: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    init(rgb: UInt32, opacity: Double = 1) {
        red = Double((rgb >> 16) & 0xFF) / 255
        green = Double((rgb >> 8) & 0xFF) / 255
        blue = Double(rgb & 0xFF) / 255
        self.opacity = opacity
    }

    /// The relative luminance of WCAG, from 0 (black) to 1 (white).
    var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.039_28 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// This color laid over an opaque one, as the eye sees it: a translucent fill on a surface.
    func composited(over base: RGBA) -> RGBA {
        func mix(_ top: Double, _ bottom: Double) -> Double { top * opacity + bottom * (1 - opacity) }
        return RGBA(red: mix(red, base.red), green: mix(green, base.green), blue: mix(blue, base.blue), opacity: 1)
    }

    /// The contrast ratio of WCAG between two colors, from 1 (none) to 21 (black on white).
    func contrast(with other: RGBA) -> Double {
        let lighter = max(luminance, other.luminance)
        let darker = min(luminance, other.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

#if canImport(AppKit)
    import AppKit

    extension Color {
        fileprivate init(platformLight light: RGBA, dark: RGBA) {
            self.init(
                nsColor: NSColor(name: nil) { appearance in
                    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    return NSColor(rgba: isDark ? dark : light)
                })
        }
    }

    extension NSColor {
        fileprivate convenience init(rgba: RGBA) {
            self.init(srgbRed: rgba.red, green: rgba.green, blue: rgba.blue, alpha: rgba.opacity)
        }
    }
#else
    import UIKit

    extension Color {
        fileprivate init(platformLight light: RGBA, dark: RGBA) {
            self.init(
                uiColor: UIColor { traits in
                    UIColor(rgba: traits.userInterfaceStyle == .dark ? dark : light)
                })
        }
    }

    extension UIColor {
        fileprivate convenience init(rgba: RGBA) {
            self.init(red: rgba.red, green: rgba.green, blue: rgba.blue, alpha: rgba.opacity)
        }
    }
#endif
