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
    /// The main text.
    public var textPrimary: Color
    /// The secondary, grey text.
    public var textSecondary: Color
    /// The accent of selections and primary actions.
    public var accent: Color
    /// Success: a check that passed, a finished session.
    public var success: Color
    /// Attention: an unread session.
    public var attention: Color
    /// Danger: a failure.
    public var danger: Color
    /// A merged pull request.
    public var merged: Color

    /// The theme of the app: light and dark values adapt to the appearance of the Mac.
    public static let standard = Theme(
        background: Color(light: 0xF2F2F5, dark: 0x18181B),
        surface: Color(light: 0xFFFFFF, dark: 0x1E1E21),
        surfaceSecondary: Color(light: 0xF3F3F5, dark: 0x2A2A2E),
        textPrimary: Color(light: 0x1D1D1F, dark: 0xECECEE),
        textSecondary: Color(light: 0x86868B, dark: 0x8E8E93),
        accent: Color(light: 0x0A84FF, dark: 0x5E9EFF),
        success: Color(light: 0x30A14E, dark: 0x30D158),
        attention: Color(light: 0xFF9F0A, dark: 0xFF9F0A),
        danger: Color(light: 0xE5484D, dark: 0xF85149),
        merged: Color(light: 0x8250DF, dark: 0xA371F7)
    )
}

extension EnvironmentValues {
    /// The theme of the views below.
    @Entry public var theme: Theme = .standard
}

extension Color {
    /// A color with a value for the light appearance and one for the dark, as 0xRRGGBB.
    init(light: UInt32, dark: UInt32) {
        self.init(nsLight: light, dark: dark)
    }
}

#if canImport(AppKit)
    import AppKit

    extension Color {
        fileprivate init(nsLight light: UInt32, dark: UInt32) {
            self.init(
                nsColor: NSColor(name: nil) { appearance in
                    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    return NSColor(rgb: isDark ? dark : light)
                })
        }
    }

    extension NSColor {
        fileprivate convenience init(rgb: UInt32) {
            self.init(
                srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: 1)
        }
    }
#else
    import UIKit

    extension Color {
        fileprivate init(nsLight light: UInt32, dark: UInt32) {
            self.init(
                uiColor: UIColor { traits in
                    UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
                })
        }
    }

    extension UIColor {
        fileprivate convenience init(rgb: UInt32) {
            self.init(
                red: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: 1)
        }
    }
#endif
