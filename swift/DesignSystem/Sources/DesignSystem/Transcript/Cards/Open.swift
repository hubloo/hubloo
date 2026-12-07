import Foundation

#if os(macOS)
    import AppKit
#endif

/// OpenTargetKind is how a target of an open card opens, which the sentence of its button says.
public enum OpenTargetKind: Sendable, Hashable, CaseIterable {
    /// A file of the worksite, opened in its app.
    case file
    /// A file or a folder of the worksite, shown in the Finder.
    case finder
    /// A folder of the worksite, a terminal opened in it.
    case terminal
    /// A web page, opened in the browser.
    case web

    /// What a click on a target named name does, in the language of locale: the label of its
    /// button.
    func action(_ name: String, locale: Locale) -> String {
        let resource =
            switch self {
            case .file: LocalizedStringResource("Open \(name)", table: "CardOpen", bundle: #bundle)
            case .finder: LocalizedStringResource("Show \(name) in the Finder", table: "CardOpen", bundle: #bundle)
            case .terminal: LocalizedStringResource("Open a terminal in \(name)", table: "CardOpen", bundle: #bundle)
            case .web: LocalizedStringResource("Open \(name) in the browser", table: "CardOpen", bundle: #bundle)
            }
        return resource.string(in: locale)
    }
}

/// OpenCardContent is what an open card shows: the things the reader opens with a click, a button
/// each, on the Mac the session runs on alone.
public struct OpenCardContent: Sendable, Hashable {
    /// Target is one thing the card opens.
    public struct Target: Sendable, Hashable {
        /// How it opens.
        public var kind: OpenTargetKind
        /// What the agent called it; nil for the name the card gives it, the name of its file or
        /// folder, or the address of its page.
        public var label: String?
        /// Where it is: its path relative to the worksite, empty for the worksite itself, or the
        /// address of its page.
        public var location: String
        /// The command a click runs, which the element of the card chooses and handles.
        public var command: String

        public init(kind: OpenTargetKind, label: String? = nil, location: String, command: String) {
            self.kind = kind
            self.label = label
            self.location = location
            self.command = command
        }
    }

    /// The targets, in the order they are shown.
    public var targets: [Target]
    /// The name of the folder of the worksite, which names a target that is the worksite itself;
    /// empty when it is not known.
    public var folderName: String
    /// Whether the targets open from this Mac: a session of another machine shows them without a
    /// click, and says where they open.
    public var opensHere: Bool

    public init(targets: [Target], folderName: String = "", opensHere: Bool = true) {
        self.targets = targets
        self.folderName = folderName
        self.opensHere = opensHere
    }
}

extension OpenCardContent.Target {
    /// What its button calls it: its label, else the name of its file or folder, the folder of the
    /// worksite for the worksite itself, or the address of its page without its scheme.
    func name(folderName: String, locale: Locale) -> String {
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty { return label }
        switch kind {
        case .web:
            return Self.address(location)
        case .file, .finder, .terminal:
            if !location.isEmpty { return (location as NSString).lastPathComponent }
            if !folderName.isEmpty { return folderName }
            return LocalizedStringResource("Session folder", table: "CardOpen", bundle: #bundle).string(in: locale)
        }
    }

    /// Where it is, which VoiceOver says after its button: its path or its address; nil when its
    /// name says it already.
    func detail(folderName: String, locale: Locale) -> String? {
        let place = kind == .web ? Self.address(location) : location
        guard !place.isEmpty, place != name(folderName: folderName, locale: locale) else { return nil }
        return place
    }

    /// Where it is, as the tooltip of its button says it: the path of its file or folder, the whole
    /// address of its page; nil for the worksite itself, which its button names.
    var place: String? {
        location.isEmpty ? nil : location
    }

    /// The address of a page as a reader writes it: without its scheme nor a last slash alone.
    static func address(_ location: String) -> String {
        var text = Substring(location)
        if let scheme = text.range(of: "://") { text = text[scheme.upperBound...] }
        if text.hasSuffix("/") { text = text.dropLast() }
        return String(text)
    }
}

#if os(macOS)
    extension ConversationLayouts {
        /// The body of an open card: a push button per target, which says what a click opens ("Open
        /// project.yml", "Show widget in the Finder") and whose tooltip says where it is, the path of
        /// its file or the address of its page. A click runs the command of its target. A card of a
        /// session of another machine draws its buttons disabled, and says under them that they open
        /// from that machine.
        public static func openBody(_ content: OpenCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            let actions = content.targets.map {
                $0.kind.action($0.name(folderName: content.folderName, locale: locale), locale: locale)
            }
            let buttons = zip(content.targets, actions).map { target, action in
                CardFooterButton(
                    title: action, command: target.command, style: .secondary, isEnabled: content.opensHere)
            }
            var result = CardBody.buttons(buttons, width: width)
            for index in result.hits.indices {
                let target = content.targets.first { RowAction.command($0.command) == result.hits[index].action }
                result.hits[index].help = target?.place
            }
            var spoken = zip(content.targets, actions).map { target, action in
                AccessibilityText.sentence([action, target.detail(folderName: content.folderName, locale: locale)])
            }
            if !content.opensHere, !content.targets.isEmpty {
                let note = LocalizedStringResource(
                    "Open these from the machine the session runs on.", table: "CardOpen", bundle: #bundle
                ).string(in: locale)
                let block = TextBlock(
                    NativeText.label(note, style: .subtitle, color: .textSecondary), width: width, selectable: false)
                let top = result.height + Spacing.xs
                result.items.append(.text(block, origin: CGPoint(x: 0, y: top), clip: nil))
                result.height = top + block.size.height
                spoken.append(note)
            }
            result.accessibilityLabel = spoken.joined(separator: "\n")
            return result
        }

        /// What the app asks before it opens a page another machine serves, address being where the
        /// page is: "Open github.com/acme/api in your browser?", the whole address under it.
        public static func openConfirmation(_ address: URL, locale: Locale) -> Confirmation {
            let name = OpenCardContent.Target.address(address.absoluteString)
            return Confirmation(
                LocalizedStringResource("Open \(name) in your browser?", table: "CardOpen", bundle: #bundle)
                    .string(in: locale),
                message: address.absoluteString,
                action: LocalizedStringResource("Open", table: "CardOpen", bundle: #bundle).string(in: locale))
        }
    }
#endif
