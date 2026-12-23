import SwiftUI

/// The spacings of the app: the only paddings and gaps a view uses, at the zoom of the app.
public enum Spacing {
    /// The one-point gap between the lines of a diff.
    public static var hairline: CGFloat { Zoom.current.points(1) }
    /// The gap between tight neighbours: the icons under a bubble, a value and its unit.
    public static var xxxs: CGFloat { Zoom.current.points(2) }
    /// The inset of a well in its group and of a segment in its track.
    public static var inset: CGFloat { Zoom.current.points(3) }
    public static var xxs: CGFloat { Zoom.current.points(4) }
    public static var xs: CGFloat { Zoom.current.points(6) }
    public static var s: CGFloat { Zoom.current.points(8) }
    /// The side padding of rows, chips and card headers.
    public static var sm: CGFloat { Zoom.current.points(10) }
    public static var m: CGFloat { Zoom.current.points(12) }
    public static var l: CGFloat { Zoom.current.points(16) }
    public static var xl: CGFloat { Zoom.current.points(24) }
    /// The room on each side of the chat in its card, its title and its conversation: the text of
    /// the conversation runs the whole width between, so it never touches the edges of the card.
    public static var chatSide: CGFloat { xl }
    /// The room a row of a list of the sidebar keeps above and below it: two rows, or two sessions
    /// of a group, stand twice as far apart, so the fill of one never touches the next.
    public static var rowMargin: CGFloat { xxxs }
}

/// The corner radii of the app, at the zoom of the app.
public enum Radius {
    /// Small buttons and tags.
    public static var tight: CGFloat { Zoom.current.points(6) }
    /// Rows, chips and menus items.
    public static var small: CGFloat { Zoom.current.points(8) }
    /// A well inside a card, and a track holding rows: concentric with both, `card` or `small`
    /// plus the inset.
    public static var well: CGFloat { Zoom.current.points(11) }
    /// Cards.
    public static var card: CGFloat { Zoom.current.points(14) }
    /// Pills and the composer.
    public static var pill: CGFloat { Zoom.current.points(20) }
}

/// The sizes of the controls, columns and folded contents, at the zoom of the app. The measures of
/// the windows and of their columns stay as they are: the reader sets them, AppKit draws the header
/// row, and a zoom changes what a window shows, never its frame.
public enum Size {
    /// The avatar of the profile bar.
    public static var avatar: CGFloat { Zoom.current.points(24) }
    /// The avatar of the profile in the settings, and of the gallery.
    public static var largeAvatar: CGFloat { Zoom.current.points(64) }
    /// A small icon button, and the icons under a bubble.
    public static var iconButton: CGFloat { Zoom.current.points(24) }
    /// The send button of the composer.
    public static var control: CGFloat { Zoom.current.points(28) }
    /// The round buttons inside a bubble.
    public static var smallControl: CGFloat { Zoom.current.points(20) }
    /// The round buttons a swipe on a row of the sidebar reveals.
    public static var swipeAction: CGFloat { Zoom.current.points(32) }
    /// The height of the two blocks of the profile bar, and the side of its square gear button: the
    /// avatar with an inset around it.
    public static var profileBlock: CGFloat { Zoom.current.points(32) }
    /// The widest the name block of the profile bar grows before the name is cut.
    public static var profileName: CGFloat { Zoom.current.points(168) }
    /// The height of a progress bar.
    public static var bar: CGFloat { Zoom.current.points(4) }
    /// The side of a dot that marks a line, as an event on the rail of a timeline.
    public static var dot: CGFloat { Zoom.current.points(7) }
    /// The shortest bar of a labelled value on a shared line: a line too narrow for it splits.
    public static var barMinimum: CGFloat { Zoom.current.points(32) }
    /// The width of the bar of a job in progress, in a settings row.
    public static var jobBar: CGFloat { Zoom.current.points(120) }
    /// The height of the separator of the context strip.
    public static var divider: CGFloat { Zoom.current.points(14) }
    /// The height of a line of a block of the sidebar.
    public static var sidebarLine: CGFloat { Zoom.current.points(17) }
    /// The height of a row of the limits.
    public static var progressRow: CGFloat { Zoom.current.points(21) }
    /// The column of the name of a limit.
    public static var labelColumn: CGFloat { Zoom.current.points(62) }
    /// The column of a percentage.
    public static var valueColumn: CGFloat { Zoom.current.points(34) }
    /// The gutter of the line numbers of a diff.
    public static var gutter: CGFloat { Zoom.current.points(24) }
    /// The height of the picture of a file on a page, and the narrowest its tile gets.
    public static var fileTile: CGFloat { Zoom.current.points(112) }
    public static var fileTileMinimum: CGFloat { Zoom.current.points(150) }
    /// The width of a piece of work of a graph of what waits for what.
    public static var graphNode: CGFloat { Zoom.current.points(190) }
    /// The least height of a column of a board, which a card is dropped on.
    public static var boardColumn: CGFloat { Zoom.current.points(140) }
    /// The narrowest column of a board before the board scrolls.
    public static var boardColumnMinimum: CGFloat { Zoom.current.points(150) }
    /// How near an edge of a page a drag scrolls it.
    public static var dragScroll: CGFloat { Zoom.current.points(48) }
    /// The least room left on the left of a bubble.
    public static var bubbleIndent: CGFloat { Zoom.current.points(72) }
    /// The widest share of the width of the conversation a bubble takes, at every zoom.
    public static let bubbleShare: CGFloat = 0.75
    /// The side of an image attached in the composer, and of one waiting with its message.
    public static var imageChip: CGFloat { Zoom.current.points(48) }
    public static var queuedImage: CGFloat { Zoom.current.points(28) }
    /// The box an image of a message of the user fits in, in the conversation, and the shortest
    /// side it keeps, a long thin image cropped to it.
    public static var messageImageWidth: CGFloat { Zoom.current.points(160) }
    public static var messageImageHeight: CGFloat { Zoom.current.points(120) }
    public static var messageImageMinimum: CGFloat { Zoom.current.points(48) }
    /// The widest cell of a table before its text wraps.
    public static var tableCell: CGFloat { Zoom.current.points(320) }
    /// The height of a folded code block.
    public static var foldedCode: CGFloat { Zoom.current.points(110) }
    /// The height of the fade over a cut content.
    public static var fade: CGFloat { Zoom.current.points(32) }
    /// The narrowest menu of a setting chip.
    public static var menu: CGFloat { Zoom.current.points(150) }
    /// A color swatch of the gallery.
    public static var swatch: CGFloat { Zoom.current.points(18) }
    /// The default widths of the columns of the window, at the actual size: the zoom scales them as
    /// it scales the widths the user chose (`ColumnLayout`).
    public static let sidebar: CGFloat = 260
    public static let inspector: CGFloat = 280
    /// The small chat beside the page of a task, in place of the inspector.
    public static let taskChat: CGFloat = 460
    public static let chat: CGFloat = 560
    /// The widest the composer runs, at the bottom of a session or of a new one: the conversation
    /// above it takes the whole width of the card.
    public static var composer: CGFloat { Zoom.current.points(720) }
    /// How close to the bottom of the conversation the reader still follows the text being written.
    public static var followDistance: CGFloat { Zoom.current.points(40) }
    /// The width of a page of the gallery.
    public static var gallery: CGFloat { Zoom.current.points(640) }
    /// The width of the line around the active chat of a group of chats.
    public static var activeOutline: CGFloat { Zoom.current.points(1) }
    /// The narrowest sidebar, inspector, small chat of a task and chat: the chat never goes under its
    /// own. They keep their size at every zoom.
    public static let sidebarMinimum: CGFloat = 220
    public static let inspectorMinimum: CGFloat = 240
    public static let taskChatMinimum: CGFloat = 320
    public static let chatMinimum: CGFloat = 440
    /// The shortest window, at every zoom.
    public static let windowMinimumHeight: CGFloat = 520
    /// The size of the window on the first launch, at every zoom.
    public static let windowWidth: CGFloat = 1180
    public static let windowHeight: CGFloat = 760
    /// The height of the header row of the main window, from its top: the unified toolbar of AppKit,
    /// which centres the traffic lights in it, at every zoom.
    public static let titleBar: CGFloat = 52
    /// The gap from the top of the window to the controls of the header row, as high as
    /// profileBlock: it centres them on the traffic lights.
    public static var titleBarInset: CGFloat { (titleBar - profileBlock) / 2 }
    /// The gap from the line of the controls of the header row to an icon button of a card centred on it,
    /// smaller than they are.
    public static var cardIconInset: CGFloat { (profileBlock - iconButton) / 2 }
    /// The room the traffic lights take at the start of the header row, up to the title beside
    /// them: AppKit lays them from 19 to 79 points at every zoom, and the title stands a gap m after
    /// them.
    public static var trafficLights: CGFloat { 79 + Spacing.m }
    /// The lowest row of a settings group.
    public static var settingsRow: CGFloat { Zoom.current.points(40) }
    /// The line of the "+ Ajouter…" button at the end of a settings group.
    public static var addRow: CGFloat { Zoom.current.points(36) }
    /// A text field in a settings row.
    public static var field: CGFloat { Zoom.current.points(240) }
    /// A value field beside a name field in a settings row.
    public static var shortField: CGFloat { Zoom.current.points(180) }
    /// The list of the sections of the settings.
    public static var settingsList: CGFloat { Zoom.current.points(200) }
    /// The smallest settings window, at every zoom.
    public static let settingsWidth: CGFloat = 760
    public static let settingsHeight: CGFloat = 520
    /// The editor of a settings file.
    public static var editorWidth: CGFloat { Zoom.current.points(520) }
    public static var editorHeight: CGFloat { Zoom.current.points(400) }
    /// The card of the onboarding.
    public static var onboarding: CGFloat { Zoom.current.points(520) }
    /// The sheet of a confirmation, as narrow as an alert of AppKit.
    public static var confirmation: CGFloat { Zoom.current.points(320) }
    /// The avatar at the top of the onboarding.
    public static var welcomeAvatar: CGFloat { Zoom.current.points(84) }
    /// A color swatch of the avatar pickers.
    public static var pickerSwatch: CGFloat { Zoom.current.points(26) }
    /// The menu of the folders of a new session.
    public static var folderMenu: CGFloat { Zoom.current.points(300) }
    /// The menu of the machines of a new session.
    public static var machineMenu: CGFloat { Zoom.current.points(200) }
    /// The tallest the list of the directories of a machine runs in the menu of the folders, before
    /// it scrolls.
    public static var directoryList: CGFloat { Zoom.current.points(260) }
    /// The tallest the list of the things a sheet offers to tick runs before it scrolls: eight lines
    /// and a half, so that a line cut says that more follow.
    public static var checkList: CGFloat { Zoom.current.points(238) }
    /// The tallest the list of the things a dock asks about runs before it scrolls, its answers always
    /// in view: a dozen lines.
    public static var dockList: CGFloat { Zoom.current.points(240) }
    /// The tallest a menu of a page runs before its entries scroll.
    public static var menuHeight: CGFloat { Zoom.current.points(400) }
    /// The menu of a popup of the settings.
    public static var popupMenu: CGFloat { Zoom.current.points(170) }
    /// The column of the models of the model picker.
    public static var modelList: CGFloat { Zoom.current.points(196) }
    /// The column of the efforts of the model picker.
    public static var modelOptions: CGFloat { Zoom.current.points(176) }
    /// The height of the two columns of the model picker, which holds every effort a model takes
    /// without scrolling.
    public static var modelPicker: CGFloat { Zoom.current.points(196) }

    /// The widest a bubble grows in a conversation width wide: `bubbleShare` of it, leaving at
    /// least `bubbleIndent` on its left, or all of it where span says so.
    public static func bubble(in width: CGFloat, span: BubbleSpan = .share) -> CGFloat {
        switch span {
        case .share: max(min(width - bubbleIndent, width * bubbleShare), 1)
        case .whole: max(width, 1)
        }
    }
}

/// How far across a conversation the bubble of a message of the user may run. A short message stays
/// as wide as its text, on the right, either way.
public enum BubbleSpan: Hashable, Sendable {
    /// Its share of the width, a gap kept on its left.
    case share
    /// The whole width, in a conversation too narrow to keep a gap.
    case whole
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
    /// A choice that cannot be taken, such as a faded row of a menu.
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

    /// The point size of the symbol at the zoom of the app, in whole points as the text beside it.
    public var points: CGFloat {
        Zoom.current.textPoints(basePoints)
    }

    /// The point size of the symbol at the actual size.
    var basePoints: CGFloat {
        switch self {
        case .small: 11
        case .medium: 13
        case .large: 15
        }
    }

    /// The width of the column an icon of the size sits in, as wide as its widest symbol: the
    /// labels after icons of different widths, one line under the other, start at the same place.
    public var slot: CGFloat {
        let base: CGFloat =
            switch self {
            case .small: 16
            case .medium: 20
            case .large: 24
            }
        return Zoom.current.points(base)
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
