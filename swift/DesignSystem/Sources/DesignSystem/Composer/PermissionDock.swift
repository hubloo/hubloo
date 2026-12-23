import SwiftUI

/// A key that answers the dock, shown as a grey hint after the label of its button.
public enum DockKey: Sendable, Hashable {
    /// Return: the primary answer.
    case `return`
    /// Escape: the refusal.
    case escape

    var hint: String {
        switch self {
        case .return: "↩"
        case .escape: "esc"
        }
    }

    var shortcut: KeyboardShortcut {
        switch self {
        case .return: .defaultAction
        case .escape: .cancelAction
        }
    }
}

/// An answer of the dock.
public struct DockAction: Identifiable {
    /// The identity of the answer, stable across redraws: "allow", "always", "deny".
    public let id: String
    /// The label.
    public let title: String
    /// Whether this is the filled, primary answer.
    public let isPrimary: Bool
    /// The key that also answers it.
    public let key: DockKey?
    /// What answering does.
    public let action: () -> Void

    /// An answer of the given identity and label.
    public init(
        id: String, title: String, isPrimary: Bool = false, key: DockKey? = nil, action: @escaping () -> Void
    ) {
        self.id = id
        self.title = title
        self.isPrimary = isPrimary
        self.key = key
        self.action = action
    }

    /// boundKey is the key that answers it now: Return gives the primary answer only, so an answer
    /// that cannot be given yet, as a question not answered, never takes it.
    public var boundKey: DockKey? {
        key == .return && !isPrimary ? nil : key
    }
}

/// Things a dock asks about, under what they share: folders under the path of the folder that holds
/// them.
public struct DockGroup: Sendable, Equatable {
    /// What they share.
    public let title: String
    /// The things, in their order.
    public var items: [String]

    /// The given things under title.
    public init(_ title: String, items: [String]) {
        self.title = title
        self.items = items
    }
}

/// What replaces the composer when the agent needs an answer (a permission, a question, a plan to
/// validate): the question, what it is about, and the answers with their keys. The composer stays
/// blocked until the answer, and no helper sentence is added.
public struct PermissionDock: View {
    let question: String
    let subject: String?
    let isCode: Bool
    let groups: [DockGroup]
    let actions: [DockAction]

    /// The dock of the given question and subject; a subject that is code (a command) is set in the
    /// monospaced style. The things of groups, when it asks about several, are all listed, whole: a
    /// long list scrolls above the answers.
    public init(
        _ question: String, subject: String? = nil, isCode: Bool = true, groups: [DockGroup] = [],
        actions: [DockAction]
    ) {
        self.question = question
        self.subject = subject
        self.isCode = isCode
        self.groups = groups
        self.actions = actions
    }

    public var body: some View {
        GlassComposer {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(question).textStyle(.heading, tone: .secondary, weight: .regular)
                if let subject {
                    Text(subject)
                        .textStyle(isCode ? .mono : .text)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            if !groups.isEmpty { DockList(groups: groups) }
            HStack(spacing: Spacing.xs) {
                ForEach(actions) { action in
                    DockButton(action: action)
                }
            }
        }
    }
}

/// The things of a dock, each group under its title, which scroll once they run too tall.
private struct DockList: View {
    let groups: [DockGroup]

    var body: some View {
        CappedHeight(cap: Size.dockList) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: Spacing.xxxs) {
                            Text(group.title).textStyle(.subtitle, tone: .secondary)
                            ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                                Text(item).textStyle(.text)
                            }
                        }
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
        }
    }
}

/// CappedHeight lays a view that scrolls as tall as what it holds, up to cap, and no taller than the
/// room it is given: in a short window, the views under it keep theirs.
private struct CappedHeight: Layout {
    let cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let held = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) else {
            return .zero
        }
        return CGSize(width: proposal.width ?? held.width, height: min(held.height, cap, proposal.height ?? cap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct DockButton: View {
    let action: DockAction
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action.action) {
            HStack(spacing: Spacing.xxs) {
                Text(action.title)
                    .textStyle(
                        .heading, tone: action.isPrimary ? .inverse : .primary,
                        weight: action.isPrimary ? .semibold : .regular)
                if let key = action.boundKey {
                    Text(key.hint)
                        .textStyle(.subtitle, tone: action.isPrimary ? .inverse : .secondary)
                        .opacity(action.isPrimary ? Opacity.hint : 1)
                }
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.sm)
            .background(action.isPrimary ? theme.textPrimary : theme.surfaceSecondary, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(action.boundKey?.shortcut)
        .accessibilityLabel(action.title)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
extension DockGroup {
    /// The folders of the previews and the gallery, two of one name among them.
    static let samples = [
        DockGroup("~/Documents/development", items: ["api", "mobile-app"]),
        DockGroup("~/Documents/archive", items: ["api"]),
    ]
}

private struct PermissionDockPreview: View {
    var body: some View {
        VStack(spacing: Spacing.l) {
            PermissionDock(
                "Allow this command?", subject: "npm install express-rate-limit",
                actions: [
                    DockAction(id: "allow", title: "Allow", isPrimary: true, key: .return) {},
                    DockAction(id: "always", title: "Always") {},
                    DockAction(id: "deny", title: "Deny", key: .escape) {},
                ])
            PermissionDock(
                "Approve the plan?", subject: "Rate limit on /login · 4 steps", isCode: false,
                actions: [
                    DockAction(id: "run", title: "Run", isPrimary: true, key: .return) {},
                    DockAction(id: "edit", title: "Edit") {},
                    DockAction(id: "deny", title: "Deny", key: .escape) {},
                ])
            PermissionDock(
                "Add 3 folders to the task?", groups: DockGroup.samples,
                actions: [
                    DockAction(id: "allow", title: "Allow", isPrimary: true, key: .return) {},
                    DockAction(id: "always", title: "Always") {},
                    DockAction(id: "deny", title: "Deny", key: .escape) {},
                ])
        }
    }
}

#Preview("Light") { PermissionDockPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { PermissionDockPreview().previewSurface(.dark, width: Size.chat) }
// swiftlint:enable design_system_text
