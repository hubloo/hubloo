#if os(macOS)
    import AppKit

    /// RowLayout is a row of the conversation laid out at a width: what to draw, where a click does
    /// something, and its height. It is computed once, on any thread, so the row only draws it: a
    /// scroll lays nothing out.
    public struct RowLayout: Sendable {
        /// The width the row was laid out at.
        public var width: CGFloat
        /// The height of the row.
        public var height: CGFloat
        /// What the row draws, in order, from its top left corner.
        public var items: [DrawItem]
        /// What the row draws while the pointer is over it: the actions of a message.
        public var hoverItems: [DrawItem]
        /// Where a click does something.
        public var hits: [RowHit]
        /// The buttons the row draws that cannot act where they stand, as a disabled button of a
        /// card: no click reaches them, and VoiceOver reads them among the others, dimmed.
        public var disabledButtons: [RowDisabledButton]
        /// Where a view of its own stands in the row, drawn by SwiftUI: an open detail.
        public var slots: [RowSlot]
        /// The zoom the row was laid out at, which its drawing reads too: the radii and the symbols
        /// a row draws on any thread match its frames, whatever the zoom of the app meanwhile.
        public var zoom: Zoom
        /// What VoiceOver reads of the row in place of its texts, as a card says where it stands;
        /// nil reads its images and its texts.
        public var accessibilityLabel: String?

        /// RowLayout is a row at the zoom of the code laying it out.
        public init(
            width: CGFloat, height: CGFloat, items: [DrawItem] = [], hoverItems: [DrawItem] = [], hits: [RowHit] = [],
            disabledButtons: [RowDisabledButton] = [], slots: [RowSlot] = [], zoom: Zoom = .current,
            accessibilityLabel: String? = nil
        ) {
            self.width = width
            self.height = height
            self.items = items
            self.hoverItems = hoverItems
            self.hits = hits
            self.disabledButtons = disabledButtons
            self.slots = slots
            self.zoom = zoom
            self.accessibilityLabel = accessibilityLabel
        }

        /// An empty row.
        public static func empty(width: CGFloat) -> RowLayout {
            RowLayout(width: width, height: 0)
        }

        /// The number of images the row draws.
        public var imageCount: Int {
            items.reduce(0) { count, item in
                if case .image = item { count + 1 } else { count }
            }
        }

        /// The texts of the row, where they stand.
        public var texts: [(block: TextBlock, origin: CGPoint)] {
            items.compactMap { item in
                if case .text(let block, let origin, _) = item { (block, origin) } else { nil }
            }
        }

        /// What VoiceOver reads of the row: its label, or how many images it shows and its texts,
        /// one a line.
        public var spokenText: String {
            if let accessibilityLabel { return accessibilityLabel }
            let images = imageCount > 0 ? [AccessibilityText.images(imageCount)] : []
            return (images + texts.map(\.block.text.string)).joined(separator: "\n")
        }

        /// The row moved right and down, to sit inside another.
        public func offset(right: CGFloat = 0, down: CGFloat = 0) -> RowLayout {
            RowLayout(
                width: width, height: height, items: items.map { $0.offset(right: right, down: down) },
                hoverItems: hoverItems.map { $0.offset(right: right, down: down) },
                hits: hits.map { $0.offset(right: right, down: down) },
                disabledButtons: disabledButtons.map { $0.offset(right: right, down: down) },
                slots: slots.map { RowSlot(key: $0.key, frame: $0.frame.offsetBy(dx: right, dy: down)) }, zoom: zoom,
                accessibilityLabel: accessibilityLabel)
        }

        /// Appends what another layout draws and does, as it stands. Where either has a label, the
        /// row reads what each reads, one after the other.
        public mutating func append(_ other: RowLayout) {
            if accessibilityLabel != nil || other.accessibilityLabel != nil {
                accessibilityLabel = [spokenText, other.spokenText].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            items += other.items
            hoverItems += other.hoverItems
            hits += other.hits
            disabledButtons += other.disabledButtons
            slots += other.slots
        }
    }

    /// DrawItem is one thing a row draws.
    public enum DrawItem: Sendable {
        /// A rounded rectangle filled with a color.
        case fill(CGRect, radius: CGFloat, color: NativeColor)
        /// The bubble of a message of the user: its bottom right corner tighter.
        case bubble(CGRect, color: NativeColor)
        /// A text with its top left corner at a point, clipped to a rectangle when given.
        case text(TextBlock, origin: CGPoint, clip: CGRect?)
        /// A symbol centered in a rectangle, turned by an angle in degrees.
        case symbol(Symbol, frame: CGRect, size: IconSize, color: NativeColor, rotation: CGFloat)
        /// A fade from clear at the top to a color at the bottom, over a cut content.
        case fade(CGRect, color: NativeColor)
        /// A spinner turning in a rectangle: the render server turns it, the row draws nothing.
        case spinner(CGRect, color: NativeColor)
        /// How long something has run, written in a rectangle, at its left and centred in its
        /// height, once it runs past the delay of the clock: the row writes it on a layer of its
        /// own every second, and its bands draw nothing of it.
        case clock(RunningClock, frame: CGRect, color: NativeColor)
        /// An image in a rectangle, filling it cropped or fitting it whole, its corners rounded.
        case image(RowImage, frame: CGRect, radius: CGFloat, fit: ImageFit)
        /// A path stroked in a color, a line width wide, dashed by the lengths of dash when it holds
        /// any: the lines of a chart, a diagram or an annotation.
        case stroke(RowPath, color: NativeColor, width: CGFloat, dash: [CGFloat])

        /// The rectangle the item covers.
        public var frame: CGRect {
            switch self {
            case .fill(let rect, _, _), .bubble(let rect, _), .fade(let rect, _), .spinner(let rect, _): rect
            case .symbol(_, let rect, _, _, _): rect
            case .text(let block, let point, let clip): clip ?? CGRect(origin: point, size: block.size)
            case .image(_, let rect, _, _): rect
            case .clock(_, let rect, _): rect
            case .stroke(let path, _, let width, _): path.path.boundingBoxOfPath.insetBy(dx: -width / 2, dy: -width / 2)
            }
        }

        /// Whether the item draws the same as another: the same text at the same place, or the same
        /// shape.
        public func isSame(as other: DrawItem) -> Bool {
            switch (self, other) {
            case (.text(let left, let leftPoint, let leftClip), .text(let right, let rightPoint, let rightClip)):
                left === right && leftPoint == rightPoint && leftClip == rightClip
            case (.fill(let left, let leftRadius, let leftColor), .fill(let right, let rightRadius, let rightColor)):
                left == right && leftRadius == rightRadius && leftColor == rightColor
            case (.bubble(let left, let leftColor), .bubble(let right, let rightColor)):
                left == right && leftColor == rightColor
            case (
                .symbol(let leftSymbol, let left, let leftSize, let leftColor, let leftTurn),
                .symbol(let rightSymbol, let right, let rightSize, let rightColor, let rightTurn)
            ):
                leftSymbol == rightSymbol && left == right && leftSize == rightSize && leftColor == rightColor
                    && leftTurn == rightTurn
            case (.fade(let left, let leftColor), .fade(let right, let rightColor)):
                left == right && leftColor == rightColor
            case (.spinner(let left, let leftColor), .spinner(let right, let rightColor)):
                left == right && leftColor == rightColor
            case (
                .image(let left, let leftFrame, let leftRadius, let leftFit),
                .image(let right, let rightFrame, let rightRadius, let rightFit)
            ):
                left === right && leftFrame == rightFrame && leftRadius == rightRadius && leftFit == rightFit
            case (.clock(let left, let leftFrame, let leftColor), .clock(let right, let rightFrame, let rightColor)):
                left == right && leftFrame == rightFrame && leftColor == rightColor
            case (
                .stroke(let left, let leftColor, let leftWidth, let leftDash),
                .stroke(let right, let rightColor, let rightWidth, let rightDash)
            ):
                left == right && leftColor == rightColor && leftWidth == rightWidth && leftDash == rightDash
            default: false
            }
        }

        func offset(right: CGFloat, down: CGFloat) -> DrawItem {
            switch self {
            case .fill(let rect, let radius, let color):
                .fill(rect.offsetBy(dx: right, dy: down), radius: radius, color: color)
            case .bubble(let rect, let color): .bubble(rect.offsetBy(dx: right, dy: down), color: color)
            case .text(let block, let point, let clip):
                .text(
                    block, origin: CGPoint(x: point.x + right, y: point.y + down),
                    clip: clip?.offsetBy(dx: right, dy: down))
            case .symbol(let symbol, let rect, let size, let color, let rotation):
                .symbol(symbol, frame: rect.offsetBy(dx: right, dy: down), size: size, color: color, rotation: rotation)
            case .fade(let rect, let color): .fade(rect.offsetBy(dx: right, dy: down), color: color)
            case .spinner(let rect, let color): .spinner(rect.offsetBy(dx: right, dy: down), color: color)
            case .image(let image, let rect, let radius, let fit):
                .image(image, frame: rect.offsetBy(dx: right, dy: down), radius: radius, fit: fit)
            case .clock(let clock, let rect, let color):
                .clock(clock, frame: rect.offsetBy(dx: right, dy: down), color: color)
            case .stroke(let path, let color, let width, let dash):
                .stroke(path.moved(right: right, down: down), color: color, width: width, dash: dash)
            }
        }
    }

    /// ImageFit is how an image takes its rectangle: filling it, cropped on its long side, or fitting
    /// it whole, clear bands along its short side.
    public enum ImageFit: Sendable, Hashable {
        case fill
        case fit
    }

    /// RowPath is a path a row strokes, copied as it is made so nothing changes it after: any thread
    /// lays it out and draws it, as a CGMutablePath could not be.
    public struct RowPath: @unchecked Sendable, Equatable {
        public let path: CGPath

        /// RowPath holds a copy of path.
        public init(_ path: CGPath) {
            self.init(copy: path.copy() ?? path)
        }

        private init(copy: CGPath) {
            path = copy
        }

        /// The path moved right and down.
        func moved(right: CGFloat, down: CGFloat) -> RowPath {
            guard right != 0 || down != 0 else { return self }
            var translation = CGAffineTransform(translationX: right, y: down)
            return path.copy(using: &translation).map { RowPath(copy: $0) } ?? self
        }
    }

    /// RowHit is a place of a row a click acts on, and how it shows under the pointer.
    public struct RowHit: Sendable {
        public var frame: CGRect
        public var action: RowAction
        /// The fill it takes under the pointer, nil for none.
        public var hoverFill: NativeColor?
        /// The radius of that fill.
        public var radius: CGFloat
        /// Whether it acts only while the pointer is over the row, as the actions it shows then.
        public var onlyWhileHovered: Bool
        /// What VoiceOver reads of it.
        public var label: String
        /// The tooltip it shows under the pointer, for an action drawn as an icon alone.
        public var help: String?
        /// Whether what it opens is open, for what opens and closes; nil for the rest.
        public var isExpanded: Bool?

        public init(
            _ frame: CGRect, action: RowAction, label: String, hoverFill: NativeColor? = nil,
            radius: CGFloat = Radius.tight, onlyWhileHovered: Bool = false, help: String? = nil,
            isExpanded: Bool? = nil
        ) {
            self.frame = frame
            self.action = action
            self.label = label
            self.help = help
            self.isExpanded = isExpanded
            self.hoverFill = hoverFill
            self.radius = radius
            self.onlyWhileHovered = onlyWhileHovered
        }

        func offset(right: CGFloat, down: CGFloat) -> RowHit {
            var hit = self
            hit.frame = frame.offsetBy(dx: right, dy: down)
            return hit
        }
    }

    /// RowDisabledButton is a button a row draws that cannot act where it stands: where it is and
    /// what VoiceOver reads of it.
    public struct RowDisabledButton: Sendable, Equatable {
        public var frame: CGRect
        /// What VoiceOver reads of it.
        public var label: String

        public init(_ frame: CGRect, label: String) {
            self.frame = frame
            self.label = label
        }

        func offset(right: CGFloat, down: CGFloat) -> RowDisabledButton {
            RowDisabledButton(frame.offsetBy(dx: right, dy: down), label: label)
        }
    }

    /// RowAction is what a click on a row does: a command of the screen, named by a key it reads,
    /// or a text copied.
    public enum RowAction: Sendable, Hashable {
        /// A command the screen holding the row runs.
        case command(String)
        /// Copies a text, then runs the command of the key so the row can say it was copied.
        case copy(String, key: String)
    }

    /// RowSlot is a place of a row where a view of its own stands.
    public struct RowSlot: Sendable, Hashable {
        /// What stands there, as the screen names it.
        public var key: String
        public var frame: CGRect

        public init(key: String, frame: CGRect) {
            self.key = key
            self.frame = frame
        }
    }
#endif
