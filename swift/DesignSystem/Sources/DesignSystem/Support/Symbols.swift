import SwiftUI

/// The SF Symbols of the app, named once: a component takes a symbol rather than a raw name, and a
/// test checks that every case exists.
public enum Symbol: String, CaseIterable, Sendable {
    case folder
    case branch = "arrow.triangle.branch"
    case pullRequest = "arrow.triangle.pull"
    case merged = "arrow.triangle.merge"
    case checkmark
    case done = "checkmark.circle"
    case failed = "xmark.circle"
    case pending = "circle.dashed"
    case cancelled = "slash.circle"
    case skipped = "arrow.uturn.right.circle"
    case taskPending = "square"
    case taskActive = "square.lefthalf.filled"
    case taskDone = "checkmark.square.fill"
    case criterion = "checkmark.square"
    case checklist
    case columns = "rectangle.split.3x1"
    case ellipsis
    case link
    case chevronDown = "chevron.down"
    case chevronUp = "chevron.up"
    case chevronRight = "chevron.right"
    case externalLink = "arrow.up.right"
    case inProgress = "circle.dotted.circle"
    case clock
    case search = "magnifyingglass"
    case settings = "gearshape"
    case plus
    case document = "doc"
    case read = "eye"
    case fileText = "doc.text"
    case searchText = "text.magnifyingglass"
    case terminal
    case globe
    case plug = "powerplug"
    case book = "book.closed"
    case photo
    case agents = "person.2"
    case plan = "list.bullet"
    case paperclip
    case send = "arrow.up"
    case stop = "stop.fill"
    case close = "xmark"
    case copy = "doc.on.doc"
    case rewind = "arrow.uturn.backward"
    case edit = "pencil"
    case fork = "arrow.branch"
    case sessions = "bubble.left"
    case worktree = "folder.badge.gearshape"
    case commit = "smallcircle.filled.circle"
    case chevronLeft = "chevron.left"
    case clear = "xmark.circle.fill"
    case hide = "eye.slash"
    case cloud = "icloud"
    case laptop = "laptopcomputer"
    case macMini = "macmini"
    case remoteMachine = "rectangle.connected.to.line.below"
    case server = "server.rack"
    case offline = "network.slash"
    case keyRefused = "key.slash"
    case untrusted = "exclamationmark.shield"
    case inspector = "sidebar.right"
    case person
    case archive = "archivebox"
    case markRead = "envelope.open"
    case duplicate = "plus.square.on.square"
    case trash
    case browse = "folder.badge.plus"
    case folderRemove = "folder.badge.minus"
    case path = "arrow.turn.down.right"
    case alert = "exclamationmark.circle"
    case warning = "exclamationmark.triangle"
    case appearance = "circle.lefthalf.filled"
    case keyboard
    case remove = "minus.circle"
    case tool = "wrench.and.screwdriver"
    case readOnly = "lock"
    case history = "clock.arrow.circlepath"
    case compacted = "arrow.down.right.and.arrow.up.left"
    case message = "paperplane"
    case group = "rectangle.split.2x1"
    case ungroup = "rectangle.split.2x1.slash"
    case leaveGroup = "rectangle.portrait.and.arrow.right"
    case shield
    case card = "text.rectangle"
    case play = "play.circle.fill"
    case present = "play.display"
    // The symbols of the elements of the cards, by the name of their element, which a card names
    // by its raw value; the image takes `photo`, the timeline `clock`, the approval `shield` or
    // `warning`.
    case annotation = "pencil.tip.crop.circle"
    case chart = "chart.xyaxis.line"
    case choice = "questionmark.circle"
    case codeTour = "map"
    case compare = "square.split.2x1"
    case deck = "play.rectangle"
    case diagram = "point.3.connected.trianglepath.dotted"
    case diff = "plusminus"
    case filePreview = "doc.richtext"
    case form = "list.bullet.rectangle"
    case metrics = "gauge.with.dots.needle.33percent"
    case moduleView = "rectangle.3.group"
    case openApp = "arrow.up.forward.app"
    case recording = "film"
    case summary = "flag.checkered"
    case table = "tablecells"
}

extension Image {
    /// The image of one of the symbols of the app.
    public init(_ symbol: Symbol) {
        self.init(systemName: symbol.rawValue)
    }
}
