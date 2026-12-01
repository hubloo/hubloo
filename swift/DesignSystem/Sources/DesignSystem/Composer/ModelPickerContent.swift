import Foundation

/// ModelPickerContent is what a model picker shows, as plain values: the models on the left, the
/// efforts of the chosen one on the right, and whether the setting follows a configuration of its
/// own. The design system knows nothing of what they mean: the owner gives the entries, their
/// labels and their tags, and reads the choices back.
public struct ModelPickerContent: Equatable, Sendable {
    /// What the button shows of the choice, its parts joined by `ModelPickerContent.separator`.
    public var summary: ChipLabel
    /// The models, in the order of the list, under their sections and groups; the subtitle of an
    /// entry is the grey tag on its right.
    public var models: [MenuOption<String>]
    /// The model checked, nil while none is known.
    public var model: String?
    /// The heading of the right column: the name of the model chosen.
    public var heading: String?
    /// The efforts the model takes, tagged as the models are, and the one checked.
    public var efforts: [MenuOption<String>]
    public var effort: String?
    /// Whether the setting follows the configuration, which the switch at the foot turns.
    public var follows: Bool
    /// Whether the switch can be turned: off needs a value to name, which may not be known yet.
    public var canSwitchFollow: Bool
    /// The texts of the picker: the placeholder of the search, the names of the columns for
    /// VoiceOver, the title of the efforts and the label of the switch.
    public var titles: Titles

    /// Titles are the texts of the picker its owner writes.
    public struct Titles: Equatable, Sendable {
        public var search: String
        public var models: String
        public var options: String
        public var efforts: String
        public var follow: String

        public init(search: String, models: String, options: String, efforts: String, follow: String) {
            self.search = search
            self.models = models
            self.options = options
            self.efforts = efforts
            self.follow = follow
        }
    }

    /// What separates the parts of a summary: "Opus 5.5 · 1M · High".
    public static let separator = " · "

    public init(
        summary: ChipLabel, models: [MenuOption<String>], model: String?, heading: String?,
        efforts: [MenuOption<String>], effort: String?, follows: Bool, canSwitchFollow: Bool, titles: Titles
    ) {
        self.summary = summary
        self.models = models
        self.model = model
        self.heading = heading
        self.efforts = efforts
        self.effort = effort
        self.follows = follows
        self.canSwitchFollow = canSwitchFollow
        self.titles = titles
    }

    /// What VoiceOver reads of the summary: its parts as a list, a note when it is not confirmed,
    /// and a word when it is not known yet.
    public var spokenSummary: String {
        let text = summary.text?.replacingOccurrences(of: Self.separator, with: ", ")
        return summary.spoken(text)
    }
}

/// ModelPickerChoice is what the user picks in a model picker.
public enum ModelPickerChoice: Hashable, Sendable {
    /// A model of the list, by its id.
    case model(String)
    /// An effort, by its id.
    case effort(String)
    /// The switch at the foot, turned on or off.
    case follow(Bool)
}

/// ModelPickerNavigation is where the keys of a model picker stand: the column they move in, the
/// row highlighted in each, and the search typed. The search keeps the focus of the picker, so a
/// letter typed searches wherever the cursor stands; the other keys move this cursor rather than
/// the focus.
struct ModelPickerNavigation: Equatable {
    /// Column is a column of the picker.
    enum Column: Equatable {
        case models
        case options
    }

    /// Option is a row of the right column, the switch at the foot last.
    enum Option: Hashable {
        case effort(String)
        case follow
    }

    /// Outcome is what a key does.
    enum Outcome: Equatable {
        /// The key is not the picker's: the search takes it.
        case ignored
        /// The key moved the cursor.
        case handled
        /// The key picked a value.
        case choose(ModelPickerChoice)
        /// The key closes the picker.
        case close
    }

    private(set) var column = Column.models
    private(set) var query = ""
    /// The model highlighted, nil for the one checked, or the first.
    private(set) var modelCursor: String?
    /// The row of the right column highlighted, nil for the effort checked, or the first.
    private(set) var optionCursor: Option?

    /// The models the search finds, in the order of the list: those with a word starting with the
    /// search first.
    func models(in content: ModelPickerContent) -> [MenuOption<String>] {
        let query = Self.folded(query.trimmingCharacters(in: .whitespaces))
        guard !query.isEmpty else { return content.models }
        let found = content.models.filter { option in
            [option.title, option.section, option.group].contains { Self.folded($0 ?? "").contains(query) }
        }
        let starting = found.filter { option in
            Self.folded(option.title).split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .contains { $0.hasPrefix(query) }
        }
        return starting + found.filter { !starting.contains($0) }
    }

    /// The model highlighted: the cursor, else the model checked while nothing is searched, else
    /// the first found.
    func highlightedModel(in content: ModelPickerContent) -> String? {
        let found = models(in: content).map(\.id)
        if let modelCursor, found.contains(modelCursor) { return modelCursor }
        if query.isEmpty, let checked = content.model, found.contains(checked) { return checked }
        return found.first
    }

    /// The rows of the right column: the efforts, then the switch at the foot.
    func options(in content: ModelPickerContent) -> [Option] {
        content.efforts.map { .effort($0.id) } + [.follow]
    }

    /// The row of the right column highlighted: the cursor, else the effort checked, else the
    /// first.
    func highlightedOption(in content: ModelPickerContent) -> Option? {
        let rows = options(in: content)
        if let optionCursor, rows.contains(optionCursor) { return optionCursor }
        if let effort = content.effort, rows.contains(.effort(effort)) { return .effort(effort) }
        return rows.first
    }

    /// Types query in the search, which brings the cursor back to the models it finds.
    mutating func search(_ query: String) {
        guard query != self.query else { return }
        self.query = query
        column = .models
        modelCursor = nil
    }

    /// Puts the cursor on a model under the pointer.
    mutating func hover(model id: String) {
        column = .models
        modelCursor = id
    }

    /// Puts the cursor on a row of the right column under the pointer.
    mutating func hover(option: Option) {
        column = .options
        optionCursor = option
    }

    /// Picks the model id: the cursor moves to its efforts, on the one checked.
    mutating func pick(model id: String) -> ModelPickerChoice {
        modelCursor = id
        column = .options
        optionCursor = nil
        return .model(id)
    }

    /// Picks a row of the right column; the switch only when it can be turned.
    mutating func pick(_ option: Option, in content: ModelPickerContent) -> ModelPickerChoice? {
        column = .options
        optionCursor = option
        switch option {
        case .effort(let id): return .effort(id)
        case .follow: return content.canSwitchFollow ? .follow(!content.follows) : nil
        }
    }

    /// What a key does: ↑ and ↓ move in the column, Tab and ⇧Tab go to the other, → at the end of
    /// the search picks the model highlighted and goes to its efforts, ← comes back, Return picks
    /// and Escape closes.
    mutating func press(_ key: PickerKey, in content: ModelPickerContent) -> Outcome {
        switch key {
        case .upArrow, .downArrow:
            move(by: key == .downArrow ? 1 : -1, in: content)
            return .handled
        case .tab, .backtab:
            column = column == .models ? .options : .models
            return .handled
        case .rightArrow:
            return enterOptions(in: content)
        case .leftArrow:
            guard column == .options else { return .ignored }
            column = .models
            return .handled
        case .enter:
            return pickHighlighted(in: content)
        case .escape:
            return .close
        }
    }

    /// → from the models: picks the model highlighted when it is not the one checked, and goes to
    /// the efforts.
    private mutating func enterOptions(in content: ModelPickerContent) -> Outcome {
        guard column == .models else { return .ignored }
        if let id = highlightedModel(in: content), id != content.model { return .choose(pick(model: id)) }
        column = .options
        return .handled
    }

    /// Return: picks the row highlighted in the column, if any.
    private mutating func pickHighlighted(in content: ModelPickerContent) -> Outcome {
        switch column {
        case .models:
            guard let id = highlightedModel(in: content) else { return .handled }
            return .choose(pick(model: id))
        case .options:
            guard let option = highlightedOption(in: content), let choice = pick(option, in: content) else {
                return .handled
            }
            return .choose(choice)
        }
    }

    /// Moves the cursor of the column by offset rows, stopping at either end.
    private mutating func move(by offset: Int, in content: ModelPickerContent) {
        switch column {
        case .models:
            let found = models(in: content).map(\.id)
            guard !found.isEmpty else { return }
            let index = highlightedModel(in: content).flatMap { found.firstIndex(of: $0) } ?? 0
            modelCursor = found[min(max(index + offset, 0), found.count - 1)]
        case .options:
            let rows = options(in: content)
            let index = highlightedOption(in: content).flatMap { rows.firstIndex(of: $0) } ?? 0
            optionCursor = rows[min(max(index + offset, 0), rows.count - 1)]
        }
    }

    /// A text as the search compares it: without case nor accents.
    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

/// PickerKey is a key the search of a picker takes before its text does.
enum PickerKey: Equatable, Sendable {
    case upArrow
    case downArrow
    /// ←, which the search takes for its caret while the cursor stands in the models.
    case leftArrow
    /// →, only with the caret at the end of the search.
    case rightArrow
    case enter
    case tab
    case backtab
    case escape
}
