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

/// What replaces the composer when the agent needs an answer (a permission, a question, a plan to
/// validate): the question, what it is about, and the answers with their keys. The composer stays
/// blocked until the answer, and no helper sentence is added.
public struct PermissionDock: View {
    let question: String
    let subject: String?
    let isCode: Bool
    let actions: [DockAction]

    /// The dock of the given question and subject; a subject that is code (a command) is set in the
    /// monospaced style.
    public init(_ question: String, subject: String? = nil, isCode: Bool = true, actions: [DockAction]) {
        self.question = question
        self.subject = subject
        self.isCode = isCode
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
            HStack(spacing: Spacing.xs) {
                ForEach(actions) { action in
                    DockButton(action: action)
                }
            }
        }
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
        }
    }
}

#Preview("Light") { PermissionDockPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { PermissionDockPreview().previewSurface(.dark, width: Size.chat) }
// swiftlint:enable design_system_text
