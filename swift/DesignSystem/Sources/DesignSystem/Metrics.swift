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
    /// The room on each side of the chat in its card, its title and its conversation: the text of
    /// the conversation runs the whole width between, so it never touches the edges of the card.
    public static let chatSide: CGFloat = xl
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
    /// The round buttons a swipe on a row of the sidebar reveals.
    public static let swipeAction: CGFloat = 32
    /// The height of the two blocks of the profile bar, and the side of its square gear button: the
    /// avatar with an inset around it.
    public static let profileBlock: CGFloat = 32
    /// The widest the name block of the profile bar grows before the name is cut.
    public static let profileName: CGFloat = 168
    /// The height of a progress bar.
    public static let bar: CGFloat = 4
    /// The shortest bar of a labelled value on a shared line: a line too narrow for it splits.
    public static let barMinimum: CGFloat = 32
    /// The width of the bar of a job in progress, in a settings row.
    public static let jobBar: CGFloat = 120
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
    /// The least room left on the left of a bubble.
    public static let bubbleIndent: CGFloat = 72
    /// The widest share of the width of the conversation a bubble takes.
    public static let bubbleShare: CGFloat = 0.75
    /// The side of an image attached in the composer, and of one waiting with its message.
    public static let imageChip: CGFloat = 48
    public static let queuedImage: CGFloat = 28
    /// The box an image of a message of the user fits in, in the conversation, and the shortest
    /// side it keeps, a long thin image cropped to it.
    public static let messageImageWidth: CGFloat = 160
    public static let messageImageHeight: CGFloat = 120
    public static let messageImageMinimum: CGFloat = 48
    /// The widest cell of a table before its text wraps.
    public static let tableCell: CGFloat = 320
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
    /// The widest the composer runs, at the bottom of a session or of a new one: the conversation
    /// above it takes the whole width of the card.
    public static let composer: CGFloat = 720
    /// How close to the bottom of the conversation the reader still follows the text being written.
    public static let followDistance: CGFloat = 40
    /// The width of a page of the gallery.
    public static let gallery: CGFloat = 640
    /// The narrowest sidebar, inspector and chat: the chat never goes under its own.
    public static let sidebarMinimum: CGFloat = 220
    public static let inspectorMinimum: CGFloat = 240
    public static let chatMinimum: CGFloat = 440
    /// The shortest window.
    public static let windowMinimumHeight: CGFloat = 520
    /// The size of the window on the first launch.
    public static let windowWidth: CGFloat = 1180
    public static let windowHeight: CGFloat = 760
    /// The height of the header row of the main window, from its top: the unified toolbar of AppKit,
    /// which centres the traffic lights in it.
    public static let titleBar: CGFloat = 52
    /// The gap from the top of the window to the controls of the header row, as high as
    /// profileBlock: it centres them on the traffic lights.
    public static let titleBarInset: CGFloat = (titleBar - profileBlock) / 2
    /// The room the traffic lights take at the start of the header row, up to the title beside
    /// them: AppKit lays them from 19 to 79 points, and the title stands a gap m after them.
    public static let trafficLights: CGFloat = 79 + Spacing.m
    /// The lowest row of a settings group.
    public static let settingsRow: CGFloat = 40
    /// The line of the "+ Ajouter…" button at the end of a settings group.
    public static let addRow: CGFloat = 36
    /// A text field in a settings row.
    public static let field: CGFloat = 240
    /// A value field beside a name field in a settings row.
    public static let shortField: CGFloat = 180
    /// The list of the sections of the settings.
    public static let settingsList: CGFloat = 200
    /// The smallest settings window.
    public static let settingsWidth: CGFloat = 760
    public static let settingsHeight: CGFloat = 520
    /// The editor of a settings file.
    public static let editorWidth: CGFloat = 520
    public static let editorHeight: CGFloat = 400
    /// The card of the onboarding.
    public static let onboarding: CGFloat = 520
    /// The sheet of a confirmation, as narrow as an alert of AppKit.
    public static let confirmation: CGFloat = 320
    /// The avatar at the top of the onboarding.
    public static let welcomeAvatar: CGFloat = 84
    /// A mascot drawn in a tile of the picker.
    public static let mascotInTile: CGFloat = 36
    /// A color swatch of the avatar pickers.
    public static let pickerSwatch: CGFloat = 26
    /// The menu of the folders of a new session.
    public static let folderMenu: CGFloat = 300
    /// The menu of the machines of a new session.
    public static let machineMenu: CGFloat = 200
    /// The menu of a popup of the settings.
    public static let popupMenu: CGFloat = 170
    /// The column of the models of the model picker.
    public static let modelList: CGFloat = 196
    /// The column of the efforts of the model picker.
    public static let modelOptions: CGFloat = 176
    /// The height of the two columns of the model picker, which holds every effort a model takes
    /// without scrolling.
    public static let modelPicker: CGFloat = 196

    /// The widest a bubble grows in a conversation width wide: `bubbleShare` of it, leaving at
    /// least `bubbleIndent` on its left.
    public static func bubble(in width: CGFloat) -> CGFloat {
        max(min(width - bubbleIndent, width * bubbleShare), 1)
    }
}

/// The opacities of the app, for what fades rather than changes color.
public enum Opacity {
    /// A message waiting to be sent.
    public static let faded: Double = 0.55
    /// A grey hint on the inverse fill of a primary button.
    public static let hint: Double = 0.7
    /// The conversation, but for the messages of the user, while the rewind chooses one.
    public static let receded: Double = 0.3
    /// The messages of the user the rewind has not chosen.
    public static let unchosen: Double = 0.6
    /// The cheeks of the ghost.
    public static let blush: Double = 0.35
    /// A choice that cannot be taken, such as a mascot color that would melt into its background.
    public static let unavailable: Double = 0.3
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

    /// The width of the column an icon of the size sits in, as wide as its widest symbol: the
    /// labels after icons of different widths, one line under the other, start at the same place.
    public var slot: CGFloat {
        switch self {
        case .small: 16
        case .medium: 20
        case .large: 24
        }
    }
}

extension View {
    /// Sets the size of the SF Symbols below to one of the icon sizes.
    public func iconSize(_ size: IconSize) -> some View {
        font(.system(size: size.points, weight: .medium))
    }

    /// Sets the size of the SF Symbol to one of the icon sizes and centres it in the column of that
    /// size, for an icon leading a line among others.
    public func iconSlot(_ size: IconSize) -> some View {
        iconSize(size).frame(width: size.slot)
    }
}
