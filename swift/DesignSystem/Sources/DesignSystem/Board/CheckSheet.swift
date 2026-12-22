import SwiftUI

/// CheckOption is one of the things a sheet offers to tick.
public struct CheckOption: Identifiable, Hashable, Sendable {
    public let id: String
    /// title is its name.
    public let title: String
    /// help says more of it under the pointer, empty for nothing.
    public let help: String

    /// The option id of the given title.
    public init(id: String, title: String, help: String = "") {
        self.id = id
        self.title = title
        self.help = help
    }
}

/// CheckSheet asks which of a few things: its title, each thing behind its box, the line that adds
/// one, then Cancel and the action, which Return presses once something is ticked. Past a bound, the
/// things scroll, up to the one just added.
public struct CheckSheet: View {
    let title: String
    let options: [CheckOption]
    let checked: Set<String>
    let addition: String
    let action: String
    let onToggle: (String) -> Void
    let onAdd: () -> Void
    let onSubmit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    /// The sheet of the given title over options, those of checked ticked. onToggle takes the id of the
    /// one clicked, onAdd the line that reads addition, and onSubmit the button that reads action,
    /// which closes the sheet.
    public init(
        _ title: String, options: [CheckOption], checked: Set<String>, addition: String, action: String,
        onToggle: @escaping (String) -> Void, onAdd: @escaping () -> Void, onSubmit: @escaping () -> Void
    ) {
        self.title = title
        self.options = options
        self.checked = checked
        self.addition = addition
        self.action = action
        self.onToggle = onToggle
        self.onAdd = onAdd
        self.onSubmit = onSubmit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(title).textStyle(.heading).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 0) {
                    if !options.isEmpty { list }
                    CheckSheetLine(symbol: .plus, title: addition, tone: .secondary, action: onAdd)
                }
            }
            HStack(spacing: Spacing.s) {
                Spacer(minLength: 0)
                ActionButton(String(localized: "Cancel", bundle: #bundle)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                ActionButton(action, style: .prominent, isDisabled: checked.isEmpty) {
                    onSubmit()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.l)
        .frame(width: Size.confirmation, alignment: .leading)
        .background(theme.surface)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(options) { option in
                        let isChecked = checked.contains(option.id)
                        CheckSheetLine(symbol: isChecked ? .criterion : .taskPending, title: option.title) {
                            onToggle(option.id)
                        }
                        .help(option.help)
                        .accessibilityAddTraits(.isToggle)
                        .accessibilityValue(AccessibilityText.checkbox(isChecked))
                        .id(option.id)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Size.checkList)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: options.last?.id) { _, last in proxy.scrollTo(last) }
        }
    }
}

/// CheckSheetLine is a line of the sheet: a symbol, in the column of the boxes, and a name, which a
/// click anywhere on the line runs.
private struct CheckSheetLine: View {
    let symbol: Symbol
    let title: String
    var tone = TextTone.primary
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Image(symbol)
                    .iconSlot(.medium)
                    .foregroundStyle(tone.color(in: theme))
                    .accessibilityHidden(true)
                Text(title).textStyle(.text, tone: tone).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.vertical, Spacing.xs)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

extension CheckSheet {
    /// sample is the sheet of the gallery and of the previews.
    static var sample: CheckSheet {
        CheckSheet(
            "Which folders do we work in?",
            options: ["mobile-app", "api", "device", "hubloo"].map { CheckOption(id: $0, title: $0) },
            checked: ["mobile-app", "api"], addition: "Another folder…", action: "Continue", onToggle: { _ in },
            onAdd: {}, onSubmit: {})
    }
}

#Preview("Light") { CheckSheet.sample.previewSurface(.light) }

#Preview("Dark") { CheckSheet.sample.previewSurface(.dark) }
