import AppKit
import SwiftUI
import Testing

@testable import DesignSystem

/// A picker of four models, Opus checked, and its efforts.
private func content(
    efforts: [String] = ["low", "medium", "high", "xhigh", "max"], follows: Bool = false,
    canSwitchFollow: Bool = true, models: [String] = ["Fable 5.2", "Opus 5.5", "Sonnet 5.5", "Haiku 5.5"]
) -> ModelPickerContent {
    ModelPickerContent(
        summary: .known(["Opus 5.5", "1M", "High"].joined(separator: ModelPickerContent.separator)),
        models: models.map { name in
            MenuOption(name.split(separator: " ")[0].lowercased(), title: name, section: "Anthropic")
        },
        model: "opus", heading: "Opus 5.5",
        efforts: efforts.map { MenuOption($0, title: $0.capitalized, subtitle: $0 == "medium" ? "config" : nil) },
        effort: "high", follows: follows, canSwitchFollow: canSwitchFollow,
        titles: .init(
            search: "Search", models: "Models", options: "Options of the model", efforts: "Effort",
            follow: "Follow the config"))
}

@Suite struct ModelPickerNavigationTests {
    @Test func theKeysStartOnTheModelChecked() {
        let navigation = ModelPickerNavigation()
        #expect(navigation.column == .models)
        #expect(navigation.highlightedModel(in: content()) == "opus")
        #expect(navigation.highlightedOption(in: content()) == .effort("high"), "the effort checked")
    }

    @Test func theArrowsMoveInTheColumnAndStopAtItsEnds() {
        var navigation = ModelPickerNavigation()
        #expect(navigation.press(.downArrow, in: content()) == .handled)
        #expect(navigation.highlightedModel(in: content()) == "sonnet")
        _ = navigation.press(.downArrow, in: content())
        _ = navigation.press(.downArrow, in: content())
        #expect(navigation.highlightedModel(in: content()) == "haiku")
        for _ in 0..<5 { _ = navigation.press(.upArrow, in: content()) }
        #expect(navigation.highlightedModel(in: content()) == "fable")
    }

    @Test func typingSearchesTheModelsAndReturnPicksTheFirstFound() {
        var navigation = ModelPickerNavigation()
        navigation.search("SÓN")
        #expect(navigation.models(in: content()).map(\.id) == ["sonnet"], "without case nor accents")
        #expect(navigation.press(.enter, in: content()) == .choose(.model("sonnet")))
        #expect(navigation.column == .options, "picking a model moves the keys to its efforts")
        #expect(navigation.highlightedOption(in: content()) == .effort("high"))

        navigation.search("5")
        #expect(navigation.column == .models, "typing comes back to the models")
        #expect(navigation.highlightedModel(in: content()) == "fable", "the first found, not the one checked")
        navigation.search("s")
        #expect(
            navigation.models(in: content()).map(\.id) == ["sonnet", "opus"],
            "a word starting with the search comes first")
        navigation.search("anthropic")
        #expect(navigation.models(in: content()).count == 4, "the provider is searched too")
        navigation.search("gpt")
        #expect(navigation.models(in: content()).isEmpty)
        #expect(navigation.press(.enter, in: content()) == .handled, "nothing to pick")
        #expect(navigation.press(.downArrow, in: content()) == .handled)
    }

    @Test func tabGoesFromOneColumnToTheOther() {
        var navigation = ModelPickerNavigation()
        #expect(navigation.press(.tab, in: content()) == .handled)
        #expect(navigation.column == .options)
        #expect(navigation.press(.backtab, in: content()) == .handled)
        #expect(navigation.column == .models)
    }

    @Test func rightPicksTheModelHighlightedAndLeftComesBack() {
        var navigation = ModelPickerNavigation()
        #expect(navigation.press(.rightArrow, in: content()) == .handled, "the model checked: only the column changes")
        #expect(navigation.column == .options)
        #expect(navigation.press(.rightArrow, in: content()) == .ignored)
        #expect(navigation.press(.leftArrow, in: content()) == .handled)
        #expect(navigation.column == .models)
        #expect(navigation.press(.leftArrow, in: content()) == .ignored, "the caret of the search moves")
        _ = navigation.press(.downArrow, in: content())
        #expect(navigation.press(.rightArrow, in: content()) == .choose(.model("sonnet")))
        #expect(navigation.column == .options)
    }

    @Test func returnPicksTheEffortOrTheSwitch() {
        var navigation = ModelPickerNavigation()
        _ = navigation.press(.tab, in: content())
        _ = navigation.press(.upArrow, in: content())
        #expect(navigation.press(.enter, in: content()) == .choose(.effort("medium")))
        for _ in 0..<6 { _ = navigation.press(.downArrow, in: content()) }
        #expect(navigation.highlightedOption(in: content()) == .follow, "the switch comes last")
        #expect(navigation.press(.enter, in: content()) == .choose(.follow(true)))
        #expect(navigation.press(.enter, in: content(follows: true)) == .choose(.follow(false)))
        #expect(
            navigation.press(.enter, in: content(follows: true, canSwitchFollow: false)) == .handled,
            "a switch that cannot be turned does nothing")
    }

    @Test func aModelOfOneEffortGoesFromItToTheSwitch() {
        let options = ModelPickerNavigation().options(in: content(efforts: ["low"]))
        #expect(options == [.effort("low"), .follow])
        #expect(ModelPickerNavigation().highlightedOption(in: content(efforts: ["low"])) == .effort("low"))
    }

    @Test func escapeCloses() {
        var navigation = ModelPickerNavigation()
        #expect(navigation.press(.escape, in: content()) == .close)
    }

    @Test func thePointerMovesTheKeysToo() {
        var navigation = ModelPickerNavigation()
        navigation.hover(option: .effort("max"))
        #expect(navigation.column == .options)
        #expect(navigation.press(.enter, in: content()) == .choose(.effort("max")))
        navigation.hover(model: "haiku")
        #expect(navigation.column == .models)
        #expect(navigation.press(.enter, in: content()) == .choose(.model("haiku")))
    }

    @Test func voiceOverReadsTheSummaryAsAList() {
        #expect(content().spokenSummary == "Opus 5.5, 1M, High")
        var unknown = content()
        unknown.summary = .known(nil)
        #expect(unknown.spokenSummary == "not known yet")
        unknown.summary = .tentative("Opus 5.5 · High")
        #expect(unknown.spokenSummary == "Opus 5.5, High, not confirmed")
    }
}

/// The panel of the model picker hosted in a borderless window off every screen, never ordered in.
@MainActor private final class HostedPanel {
    let window: NSWindow
    let host: NSHostingView<AnyView>
    private(set) var choices: [ModelPickerChoice] = []
    private(set) var closed = 0

    init(_ content: ModelPickerContent) {
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: CGSize(width: 600, height: 500)),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(
            ModelPickerPanel(
                content: content, onChoose: { [unowned self] in choices.append($0) },
                onClose: { [unowned self] in closed += 1 }))
        window.contentView = host
        settle()
    }

    /// Lets the host lay out and apply what changed.
    func settle() {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now.addingTimeInterval(0.01))
        }
    }

    /// The field of the search.
    var field: SearchTextField? {
        func find(_ view: NSView) -> SearchTextField? {
            if let field = view as? SearchTextField { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(host)
    }

    /// Sends the command of a key to the search, as the field editor does; returns whether the
    /// picker took it.
    @discardableResult
    func press(_ command: Selector) throws -> Bool {
        let field = try #require(field)
        let editor = try #require(
            field.currentEditor() as? NSTextView ?? window.fieldEditor(true, for: field) as? NSTextView)
        let taken = field.delegate?.control?(field, textView: editor, doCommandBy: command) ?? false
        settle()
        return taken
    }

    /// Types text in the search.
    func type(_ text: String) throws {
        let field = try #require(field)
        field.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        settle()
    }

    /// Sends the window the event of a key, as the keyboard would: the window hands it to the
    /// field that has the focus.
    func key(_ characters: String, code: UInt16) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        window.sendEvent(event)
        settle()
    }
}

@MainActor @Suite struct ModelPickerPanelTests {
    @Test func thePanelKeepsItsSizeWhateverTheModelTakes() {
        let full = NSHostingView(rootView: ModelPickerPanel(content: content(), onChoose: { _ in }, onClose: {}))
        let bare = NSHostingView(
            rootView: ModelPickerPanel(content: content(efforts: []), onChoose: { _ in }, onClose: {}))
        let crowded = NSHostingView(
            rootView: ModelPickerPanel(
                content: content(models: (1...30).map { "Model \($0)" }), onChoose: { _ in }, onClose: {}))
        #expect(full.fittingSize == bare.fittingSize, "picking a model never moves the popover")
        #expect(full.fittingSize == crowded.fittingSize, "a long list scrolls inside the panel")
        #expect(full.fittingSize.width == Size.modelList + Size.modelOptions + 3 * Spacing.xxs)
    }

    @Test func everyEffortFitsTheColumn() {
        let column = NSHostingView(
            rootView: PickerOptionColumn(
                content: content(), highlighted: nil, onPick: { _ in }, onHover: { _ in }
            ).frame(width: Size.modelOptions))
        #expect(column.fittingSize.height <= Size.modelPicker, "the column is \(column.fittingSize.height) high")
    }

    @Test func theSearchTakesTheFocusAsThePanelOpens() throws {
        let panel = HostedPanel(content())
        let field = try #require(panel.field)
        let responder = panel.window.firstResponder
        #expect(responder === field || (responder as? NSTextView)?.delegate === field)
        #expect(field.accessibilityLabel() == "Search")
    }

    @Test func theCommandsOfTheSearchPickInBothColumns() throws {
        let panel = HostedPanel(content())

        #expect(try panel.press(#selector(NSResponder.moveDown(_:))))
        #expect(try panel.press(#selector(NSResponder.insertNewline(_:))))
        #expect(panel.choices == [.model("sonnet")])

        try panel.press(#selector(NSResponder.moveDown(_:)))
        try panel.press(#selector(NSResponder.insertNewline(_:)))
        #expect(panel.choices.last == .effort("xhigh"), "the keys went to the efforts, from the one checked")

        try panel.press(#selector(NSResponder.insertTab(_:)))
        try panel.type("hai")
        try panel.press(#selector(NSResponder.insertNewline(_:)))
        #expect(panel.choices.last == .model("haiku"))

        #expect(try panel.press(#selector(NSResponder.cancelOperation(_:))))
        #expect(panel.closed == 1)
        #expect(
            try !panel.press(#selector(NSResponder.deleteBackward(_:))), "the text keeps the keys that edit it")
    }

    @Test func theKeysOfTheKeyboardReachThePickerThroughItsWindow() throws {
        let panel = HostedPanel(content())

        try panel.key("\u{F701}", code: 125)
        try panel.key("\r", code: 36)
        #expect(panel.choices == [.model("sonnet")], "↓ then Return")

        try panel.key("\t", code: 48)
        try panel.key("h", code: 4)
        try panel.key("a", code: 0)
        #expect(panel.field?.stringValue == "ha", "the letters type in the search")
        try panel.key("\r", code: 36)
        #expect(panel.choices.last == .model("haiku"))

        try panel.key("\u{F701}", code: 125)
        try panel.key("\r", code: 36)
        #expect(panel.choices.last == .effort("xhigh"), "the keys went to the efforts of the model picked")

        try panel.key("\u{1B}", code: 53)
        #expect(panel.closed == 1, "Escape")
    }
}
