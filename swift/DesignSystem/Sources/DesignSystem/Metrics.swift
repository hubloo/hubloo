import SwiftUI

/// The spacings of the app: the only paddings and gaps a view uses.
public enum Spacing {
    /// The one-point gap between the lines of a diff.
    public static let hairline: CGFloat = 1
    /// The gap between tight neighbours: the icons under a bubble, a value and its unit.
    public static let xxxs: CGFloat = 2
    /// The inset of a well in its group and of a segment in its track.
    public static let inset: CGFloat = 3
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 6
    public static let s: CGFloat = 8
    /// The side padding of rows, chips and card headers.
    public static let sm: CGFloat = 10
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
}

/// The corner radii of the app.
public enum Radius {
    /// Small buttons and tags.
    public static let tight: CGFloat = 6
    /// Rows, chips and menus items.
    public static let small: CGFloat = 8
    /// A well inside a card, and a track holding rows: concentric with both, `card` or `small`
    /// plus the inset.
    public static let well: CGFloat = 11
    /// Cards.
    public static let card: CGFloat = 14
    /// Pills and the composer.
    public static let pill: CGFloat = 20
}

/// The fixed sizes of the controls, columns and folded contents.
public enum Size {
    /// The avatar of the profile bar.
    public static let avatar: CGFloat = 24
    /// The avatar of the onboarding and the gallery.
    public static let largeAvatar: CGFloat = 64
    /// A small icon button, and the icons under a bubble.
    public static let iconButton: CGFloat = 24
    /// The send button of the composer.
    public static let control: CGFloat = 28
    /// The round buttons inside a bubble.
    public static let smallControl: CGFloat = 20
    /// The gear segment of the profile bar.
    public static let segment: CGFloat = 34
    /// The height of a progress bar.
    public static let bar: CGFloat = 4
    /// The height of the separator of the context strip.
    public static let divider: CGFloat = 14
    /// The height of a line of a block of the sidebar.
    public static let sidebarLine: CGFloat = 17
    /// The height of a row of the limits.
    public static let progressRow: CGFloat = 21
    /// The column of the name of a limit.
    public static let labelColumn: CGFloat = 62
    /// The column of a percentage.
    public static let valueColumn: CGFloat = 34
    /// The gutter of the line numbers of a diff.
    public static let gutter: CGFloat = 24
    /// The widest subject of a chip before it is cut.
    public static let chipSubject: CGFloat = 380
    /// The room left on the left of a bubble.
    public static let bubbleIndent: CGFloat = 72
    /// The height of a folded code block.
    public static let foldedCode: CGFloat = 110
    /// The height of the fade over a cut content.
    public static let fade: CGFloat = 32
    /// The narrowest menu of a setting chip.
    public static let menu: CGFloat = 150
    /// A color swatch of the gallery.
    public static let swatch: CGFloat = 18
    /// The default widths of the columns of the window.
    public static let sidebar: CGFloat = 260
    public static let inspector: CGFloat = 280
    public static let chat: CGFloat = 560
    /// The width of a page of the gallery.
    public static let gallery: CGFloat = 640
}

/// The opacities of the app, for what fades rather than changes color.
public enum Opacity {
    /// A message waiting to be sent.
    public static let faded: Double = 0.55
    /// A grey hint on the inverse fill of a primary button.
    public static let hint: Double = 0.7
    /// The cheeks of the ghost.
    public static let blush: Double = 0.35
}

/// The three sizes of the SF Symbols of the app.
public enum IconSize: CaseIterable, Sendable {
    /// The icons beside a subtitle, chevrons and spinners of a line.
    case small
    /// The icons of rows, chips and cards.
    case medium
    /// The icons of the view switcher, the toolbar and the profile bar.
    case large

    /// The point size of the symbol.
    public var points: CGFloat {
        switch self {
        case .small: 11
        case .medium: 13
        case .large: 15
        }
    }
}

extension View {
    /// Sets the size of the SF Symbols below to one of the icon sizes.
    public func iconSize(_ size: IconSize) -> some View {
        font(.system(size: size.points, weight: .medium))
    }
}
