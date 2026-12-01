import SwiftUI

/// Confirmation is what a sheet of the app asks before an action runs: its title, the line under it
/// and the label of the action, in red when the action cannot be undone. Return presses the button
/// of the action, destructive or not, and Escape presses Cancel. An alert that only tells something
/// has its action alone, which Return and Escape both press.
///
/// The sheet is drawn by the app rather than by AppKit: an alert of AppKit takes Return away from a
/// destructive button as it lays itself out.
public struct Confirmation: Equatable, Sendable {
    /// Choice is a button of the sheet: its label, its emphasis and the key that presses it.
    public struct Choice: Equatable, Sendable {
        /// title is the label of the button.
        public let title: String
        /// style is the emphasis of the button: filled for the default one, red for an action that
        /// cannot be undone.
        public let style: ActionButtonStyle
        /// shortcut is the key that presses the button.
        public let shortcut: KeyboardShortcut
    }

    /// title is the question, or what an alert tells.
    public let title: String
    /// message is the line under the title, nil for none.
    public let message: String?
    /// action is the label of the button that runs the action.
    public let action: String
    /// isDestructive tells an action that cannot be undone.
    public let isDestructive: Bool
    /// isCancellable tells a question the user may decline with Cancel; an alert is not.
    public let isCancellable: Bool

    /// Confirmation asks title, with message under it, before the action labelled action runs.
    public init(_ title: String, message: String? = nil, action: String, isDestructive: Bool = false) {
        self.init(title, message: message, action: action, isDestructive: isDestructive, isCancellable: true)
    }

    private init(_ title: String, message: String?, action: String, isDestructive: Bool, isCancellable: Bool) {
        self.title = title
        self.message = message
        self.action = action
        self.isDestructive = isDestructive
        self.isCancellable = isCancellable
    }

    /// alert tells title, with message under it, until the user presses OK.
    public static func alert(_ title: String, message: String? = nil) -> Confirmation {
        Confirmation(
            title, message: message, action: String(localized: "OK", bundle: #bundle), isDestructive: false,
            isCancellable: false)
    }

    /// confirm is the button of the action, the default one, which Return presses: filled, so the
    /// reader sees which button Return presses, in red when the action cannot be undone.
    public var confirm: Choice {
        Choice(title: action, style: isDestructive ? .prominentDestructive : .prominent, shortcut: .defaultAction)
    }

    /// cancel is the Cancel button, which Escape presses; nil for an alert, which Escape dismisses.
    public var cancel: Choice? {
        guard isCancellable else { return nil }
        return Choice(title: String(localized: "Cancel", bundle: #bundle), style: .secondary, shortcut: .cancelAction)
    }
}

extension View {
    /// confirmation shows the sheet of confirmation while subject holds a value, runs perform on
    /// that value once the user presses the action, and empties subject as the sheet closes, either
    /// way. A nil confirmation shows nothing.
    public func confirmation<Subject>(
        _ confirmation: Confirmation?, subject: Binding<Subject?>, perform: @escaping (Subject) -> Void
    ) -> some View {
        let asked = Binding(
            get: { subject.wrappedValue.flatMap { value in confirmation.map { AskedConfirmation(value, $0) } } },
            set: { if $0 == nil { subject.wrappedValue = nil } })
        return sheet(item: asked) { asked in
            ConfirmationSheet(confirmation: asked.confirmation) {
                subject.wrappedValue = nil
                perform(asked.value)
            } onCancel: {
                subject.wrappedValue = nil
            }
        }
    }
}

/// AskedConfirmation is the question a sheet shows, with the value its action runs on. A modifier
/// asks one question at a time, so every question is the same item: a new value updates the sheet
/// shown rather than closing it.
private struct AskedConfirmation<Subject>: Identifiable {
    let value: Subject
    let confirmation: Confirmation

    init(_ value: Subject, _ confirmation: Confirmation) {
        self.value = value
        self.confirmation = confirmation
    }

    var id: Int { 0 }
}

/// ConfirmationSheet draws a confirmation: its title and message on the filled surface of the
/// sheet, then Cancel and the action at the trailing end.
struct ConfirmationSheet: View {
    let confirmation: Confirmation
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(confirmation.title)
                    .textStyle(.heading)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = confirmation.message {
                    Text(message)
                        .textStyle(.text, tone: .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: Spacing.s) {
                Spacer(minLength: 0)
                if let cancel = confirmation.cancel {
                    ActionButton(cancel.title, style: cancel.style, action: onCancel)
                        .keyboardShortcut(cancel.shortcut)
                } else {
                    // An alert has nothing to decline: Escape dismisses it as its one button does.
                    Button(action: onCancel) { EmptyView() }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityHidden(true)
                }
                ActionButton(confirmation.confirm.title, style: confirmation.confirm.style, action: onConfirm)
                    .keyboardShortcut(confirmation.confirm.shortcut)
            }
        }
        .padding(Spacing.l)
        .frame(width: Size.confirmation, alignment: .leading)
        .background(theme.surface)
    }
}

// The previews show their samples as they are.
private struct ConfirmationPreview: View {
    var body: some View {
        VStack(spacing: Spacing.l) {
            ConfirmationSheet(
                confirmation: Confirmation(
                    "Delete this session?", message: "The conversation will be permanently deleted.",
                    action: "Delete", isDestructive: true),
                onConfirm: {}, onCancel: {})
            ConfirmationSheet(
                confirmation: Confirmation("Push the branch?", action: "Push"), onConfirm: {}, onCancel: {})
            ConfirmationSheet(confirmation: .alert("The service refused the action"), onConfirm: {}, onCancel: {})
        }
    }
}

#Preview("Light") { ConfirmationPreview().previewSurface(.light) }

#Preview("Dark") { ConfirmationPreview().previewSurface(.dark) }
