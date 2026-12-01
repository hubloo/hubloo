import SwiftUI

/// SelectionMember is a text drawn on screen that takes part in a selection group: the group asks
/// it where it lies and which character lies under a point, and tells it when its part of the
/// selection changes.
@MainActor
protocol SelectionMember: AnyObject {
    /// Where the text lies, in the coordinates of its window, growing downwards; nil while it is
    /// off any window.
    var selectionFrame: CGRect? { get }
    /// The offset of the character boundary closest to point, in the coordinates of the window,
    /// growing downwards.
    func selectionOffset(at point: CGPoint) -> Int
    /// The part of the selection holding the text changed: it draws again.
    func selectionDidChange()
}

/// TextSelectionGroup lets the reader select across many texts as across one document, the way a
/// browser selects across the paragraphs of a page: a drag that starts in one text runs into the
/// next ones, and Copy copies what it holds of each, in the order they read.
///
/// Each text joins the group under a path its containers give it (`selectionIndex(_:joiner:)`),
/// which orders it among the others. A group spans one message, or a whole conversation when the
/// chat gives one to its list.
@MainActor
public final class TextSelectionGroup {
    private struct Entry {
        weak var member: (any SelectionMember)?
        var fragment: SelectionFragment
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    /// The selection, nil when none is made.
    public private(set) var selection: TextSelection?

    /// What Escape does while a text of the group has the focus, in place of the views above.
    public var onEscape: (() -> Void)?

    /// A group of no text yet.
    public init() {}

    /// The text of member joins the group, or tells it its new path or characters.
    func register(_ member: any SelectionMember, path: [Int], joiner: SelectionJoiner, text: String) {
        let fragment = SelectionFragment(path: path, joiner: joiner, text: text)
        let key = ObjectIdentifier(member)
        guard entries[key]?.fragment != fragment else { return }
        entries[key] = Entry(member: member, fragment: fragment)
    }

    /// The text of member leaves the group.
    func unregister(_ member: any SelectionMember) {
        entries[ObjectIdentifier(member)] = nil
    }

    /// The part of the selection holding the text at path, length long.
    func range(in path: [Int], length: Int) -> NSRange? {
        selection?.range(in: path, length: length)
    }

    /// The reader pressed at point: a new selection starts there, empty.
    func begin(at point: SelectionPoint) {
        select(TextSelection(at: point))
    }

    /// The reader dragged to point, in the coordinates of the window growing downwards: the
    /// selection runs from its anchor to the character under it.
    func drag(to point: CGPoint) {
        guard let anchor = selection?.anchor, let focus = self.point(at: point) else { return }
        select(TextSelection(anchor: anchor, focus: focus))
    }

    /// Selects the given range, or nothing.
    func select(_ selection: TextSelection?) {
        let old = self.selection
        guard old != selection else { return }
        self.selection = selection
        for entry in entries.values {
            let length = (entry.fragment.text as NSString).length
            if old?.range(in: entry.fragment.path, length: length)
                != selection?.range(in: entry.fragment.path, length: length)
            {
                entry.member?.selectionDidChange()
            }
        }
    }

    /// Selects every text under prefix: a whole message, from ⌘A.
    func selectAll(under prefix: [Int]) {
        let fragments = entries.values.map(\.fragment).filter { SelectionPath.path($0.path, startsWith: prefix) }
            .sorted { SelectionPath.precedes($0.path, $1.path) }
        guard let first = fragments.first, let last = fragments.last else { return }
        select(
            TextSelection(
                anchor: SelectionPoint(path: first.path, offset: 0),
                focus: SelectionPoint(path: last.path, offset: (last.text as NSString).length)))
    }

    /// The text the selection copies, empty without a selection.
    var copiedText: String {
        selection?.copiedText(of: entries.values.map(\.fragment)) ?? ""
    }

    /// The point of the selection under point, in the coordinates of the window growing
    /// downwards.
    func point(at point: CGPoint) -> SelectionPoint? {
        var members: [[Int]: any SelectionMember] = [:]
        var frames: [(path: [Int], frame: CGRect)] = []
        var lengths: [[Int]: Int] = [:]
        for entry in entries.values {
            guard let member = entry.member, let frame = member.selectionFrame else { continue }
            members[entry.fragment.path] = member
            frames.append((entry.fragment.path, frame))
            lengths[entry.fragment.path] = (entry.fragment.text as NSString).length
        }
        switch SelectionHit.pick(point, in: frames) {
        case .inside(let path):
            return members[path].map { SelectionPoint(path: path, offset: $0.selectionOffset(at: point)) }
        case .start(let path):
            return SelectionPoint(path: path, offset: 0)
        case .end(let path):
            return SelectionPoint(path: path, offset: lengths[path] ?? 0)
        case nil:
            return nil
        }
    }
}

extension EnvironmentValues {
    /// The group the texts below select in together; each text selects on its own without one.
    @Entry public var textSelectionGroup: TextSelectionGroup?
    /// Where the texts below read in their group.
    @Entry var selectionPath: [Int] = []
    /// What joins the first text below to the one before it in a copy.
    @Entry var selectionJoiner: SelectionJoiner = .block
}

extension View {
    /// Places the texts below at index among those of their container in the selection group:
    /// the chat numbers its rows with it, so a selection runs through them in order. joiner says
    /// what stands between them and the texts before in a copy.
    public func selectionIndex(_ index: Int, joiner: SelectionJoiner = .block) -> some View {
        transformEnvironment(\.selectionPath) { $0.append(index) }
            .environment(\.selectionJoiner, joiner)
    }
}
