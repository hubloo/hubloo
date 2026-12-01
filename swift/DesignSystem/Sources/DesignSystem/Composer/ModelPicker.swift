import SwiftUI

/// ModelPicker is the one button that sets the model and its effort, "Opus 5.5 · 1M · High ⌄". It
/// opens a panel of two columns: the models with their search on the left, the efforts of the
/// chosen model on the right, and a switch at the foot that leaves them to a configuration. The
/// keys go through it all from the search, which keeps the focus.
public struct ModelPicker: View {
    /// Style is how the button reads: a chip of the composer, or a popup of a settings row.
    public enum Style: Sendable {
        case chip
        case field
    }

    let content: ModelPickerContent
    let title: String
    let style: Style
    let onOpen: (() -> Void)?
    let onChoose: (ModelPickerChoice) -> Void
    @State private var isPresented = false

    /// ModelPicker shows content and hands each choice to onChoose: the owner applies it, and the
    /// panel shows the content it gets next. title names what it picks for VoiceOver, and stands
    /// in grey while the summary is not known. onOpen runs each time the panel opens, for an owner
    /// that fetches its models then.
    public init(
        _ content: ModelPickerContent, title: String, style: Style = .chip, onOpen: (() -> Void)? = nil,
        onChoose: @escaping (ModelPickerChoice) -> Void
    ) {
        self.content = content
        self.title = title
        self.style = style
        self.onOpen = onOpen
        self.onChoose = onChoose
    }

    public var body: some View {
        let text = content.summary.text
        Button {
            isPresented.toggle()
            if isPresented { onOpen?() }
        } label: {
            switch style {
            case .chip: ChipFace(text: text ?? title, isGrey: text == nil || content.summary.isTentative)
            case .field: FieldFace(text: text ?? title, isGrey: text == nil || content.summary.isTentative)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(content.spokenSummary)
        // The arrow on the bottom edge puts the panel above the button, over the conversation.
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ModelPickerPanel(content: content, onChoose: onChoose) { isPresented = false }
        }
    }
}

/// ModelPickerPanel is the content of the popover of a model picker. It keeps one height whatever
/// the model chosen, so the popover never moves as the user picks.
struct ModelPickerPanel: View {
    let content: ModelPickerContent
    let onChoose: (ModelPickerChoice) -> Void
    let onClose: () -> Void
    @State private var navigation = ModelPickerNavigation()
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: Spacing.xxs) {
            HStack(alignment: .top, spacing: Spacing.xxs) {
                modelColumn
                    .frame(width: Size.modelList)
                optionColumn
                    .frame(width: Size.modelOptions)
                    .background(theme.hoverFill, in: .rect(cornerRadius: Radius.small))
            }
            .frame(height: Size.modelPicker)
            footer
        }
        .frame(width: Self.width)
        .padding(Spacing.xxs)
    }

    /// The width of the two columns and the gap between them, which the switch at the foot spans.
    static var width: CGFloat { Size.modelList + Spacing.xxs + Size.modelOptions }

    // MARK: - The models

    private var modelColumn: some View {
        let highlighted = navigation.column == .models ? navigation.highlightedModel(in: content) : nil
        return VStack(alignment: .leading, spacing: Spacing.xxs) {
            PickerSearchField(
                content.titles.search, text: Binding(get: { navigation.query }, set: { navigation.search($0) }),
                onKey: key)
            // A list that fits needs no scroll view, which would cost the opening of the panel.
            ViewThatFits(in: .vertical) {
                modelList(highlighted: highlighted)
                ScrollViewReader { proxy in
                    ScrollView {
                        modelList(highlighted: highlighted)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: highlighted) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(content.titles.models)
    }

    private func modelList(highlighted: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(MenuSection.sections(of: navigation.models(in: content))) { section in
                if let title = section.title {
                    MenuHeading(title: title, isPrimary: section.level == .primary)
                }
                ForEach(section.options) { option in
                    modelRow(option, isHighlighted: option.id == highlighted)
                }
            }
        }
    }

    private func modelRow(_ option: MenuOption<String>, isHighlighted: Bool) -> some View {
        let isChecked = option.id == content.model
        return Button {
            onChoose(navigation.pick(model: option.id))
        } label: {
            PickerRow(title: option.title, tag: option.subtitle, isChecked: isChecked, isHighlighted: isHighlighted)
        }
        .buttonStyle(.plain)
        .id(option.id)
        .onHover { if $0 { navigation.hover(model: option.id) } }
        .accessibilityAddTraits(isChecked ? .isSelected : [])
    }

    // MARK: - The options of the model

    private var optionColumn: some View {
        PickerOptionColumn(
            content: content,
            highlighted: navigation.column == .options ? navigation.highlightedOption(in: content) : nil,
            onPick: { row in
                if let choice = navigation.pick(row, in: content) { onChoose(choice) }
            },
            onHover: { navigation.hover(option: $0) }
        )
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: - The switch

    private var footer: some View {
        let isHighlighted = navigation.column == .options && navigation.highlightedOption(in: content) == .follow
        return HStack(spacing: Spacing.s) {
            Text(content.titles.follow)
                .textStyle(.heading, tone: .primary, weight: .regular)
                .lineLimit(1)
                .accessibilityHidden(true)
            Spacer(minLength: Spacing.s)
            SettingsToggle(
                content.titles.follow,
                isOn: Binding(
                    get: { content.follows },
                    set: { _ in
                        if let choice = navigation.pick(.follow, in: content) { onChoose(choice) }
                    })
            )
            .disabled(!content.canSwitchFollow)
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.xs)
        .background(isHighlighted ? theme.fill : theme.hoverFill, in: .rect(cornerRadius: Radius.small))
        .onHover { if $0 { navigation.hover(option: .follow) } }
    }

    // MARK: - The keys

    /// Takes a key of the search before its text does; false gives it back to the text.
    private func key(_ key: PickerKey) -> Bool {
        switch navigation.press(key, in: content) {
        case .ignored: return false
        case .handled: return true
        case .choose(let choice):
            onChoose(choice)
            return true
        case .close:
            onClose()
            return true
        }
    }
}

/// PickerOptionColumn is the right column of the model picker: the name of the model chosen and
/// its efforts. The most a model takes, every effort, fits the height of the panel without a scroll
/// view.
struct PickerOptionColumn: View {
    let content: ModelPickerContent
    let highlighted: ModelPickerNavigation.Option?
    let onPick: (ModelPickerNavigation.Option) -> Void
    let onHover: (ModelPickerNavigation.Option) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let heading = content.heading {
                Text(heading)
                    .textStyle(.heading)
                    .lineLimit(1)
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, Spacing.xs)
                    .accessibilityAddTraits(.isHeader)
            }
            MenuHeading(title: content.titles.efforts, isPrimary: true)
            ForEach(content.efforts) { option in
                row(.effort(option.id), option, isChecked: option.id == content.effort)
            }
        }
        .padding(Spacing.xxs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(content.titles.options)
    }

    private func row(_ row: ModelPickerNavigation.Option, _ option: MenuOption<String>, isChecked: Bool)
        -> some View
    {
        Button {
            onPick(row)
        } label: {
            PickerRow(
                title: option.title, tag: option.subtitle, isChecked: isChecked, isHighlighted: row == highlighted)
        }
        .buttonStyle(.plain)
        .onHover { if $0 { onHover(row) } }
        .accessibilityAddTraits(isChecked ? .isSelected : [])
    }
}

/// PickerRow is a row of a column of the model picker: a checkmark on the value chosen, its label,
/// a grey tag on the right, and a faint fill under the pointer or the keys.
struct PickerRow: View {
    let title: String
    let tag: String?
    let isChecked: Bool
    let isHighlighted: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.xxs) {
            MenuCheckmark(isChecked: isChecked, isHighlighted: false)
                .frame(width: IconSize.small.slot)
            Text(title)
                .textStyle(.heading, tone: .primary, weight: .regular)
                .lineLimit(1)
            Spacer(minLength: Spacing.xs)
            if let tag {
                Text(tag)
                    .textStyle(.subtitle, tone: .secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, Spacing.xs)
        .padding(.leading, Spacing.xxs)
        .padding(.trailing, Spacing.s)
        .background(isHighlighted ? theme.fill : .clear, in: .rect(cornerRadius: Radius.tight))
        .contentShape(.rect)
    }
}

// The previews and the gallery show their samples as they are.
// swiftlint:disable design_system_text
/// The sample content of the previews and the gallery.
enum ModelPickerSample {
    static func content(follows: Bool = false) -> ModelPickerContent {
        ModelPickerContent(
            summary: .known(["Opus 5.5", "1M", "High"].joined(separator: ModelPickerContent.separator)),
            models: [
                MenuOption("opus", title: "Opus 5.5", subtitle: "config", section: "Anthropic"),
                MenuOption("sonnet", title: "Sonnet 5.5", section: "Anthropic"),
                MenuOption("haiku", title: "Haiku 5.5", section: "Anthropic"),
            ],
            model: "opus", heading: "Opus 5.5",
            efforts: [
                MenuOption("low", title: "Low"), MenuOption("medium", title: "Medium", subtitle: "config"),
                MenuOption("high", title: "High"), MenuOption("max", title: "Max"),
            ],
            effort: "high", follows: follows, canSwitchFollow: true,
            titles: .init(
                search: "Search", models: "Models", options: "Options of the model", efforts: "Effort",
                follow: "Follow the config"))
    }
}

private struct ModelPickerPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            ModelPickerPanel(content: ModelPickerSample.content(), onChoose: { _ in }, onClose: {})
                .surface(.card)
            ModelPicker(ModelPickerSample.content(), title: "Model") { _ in }
        }
    }
}

#Preview("Light") { ModelPickerPreview().previewSurface(.light, on: .background, width: Size.composer) }

#Preview("Dark") { ModelPickerPreview().previewSurface(.dark, on: .background, width: Size.composer) }
// swiftlint:enable design_system_text
