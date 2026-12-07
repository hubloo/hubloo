import AppKit
import Testing

@testable import DesignSystem

/// The form card: its rows of fields, the line under a field, its footer, the values it shows once
/// sent, and what VoiceOver reads of it.
@Suite struct CardFormTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    private let header = CardHeader(symbol: .form, title: "Settings of the release")
    private let content = FormCardContent(fields: [
        .init(id: "bump", label: "Version", kind: .choice("minor", options: ["patch", "minor", "major"])),
        .init(
            id: "branch", label: "Branch", hint: "The branch the release is cut from.", isRequired: true,
            kind: .text("main", placeholder: "main")),
        .init(id: "draft", label: "Publish as a draft", kind: .toggle(true)),
        .init(id: "reviewers", label: "Reviewers", kind: .number("2", min: 1, max: 5, isWhole: true)),
        .init(id: "notes", label: "Notes", kind: .text("", placeholder: "What changed", multiline: true)),
    ])

    private func card(_ content: FormCardContent, state: CardDisplayState? = nil) -> RowLayout {
        ConversationLayouts.card(
            header: header, state: state ?? .waiting(decline: .cancel(locale: english)), isOpen: false,
            isSending: false, buttons: ConversationLayouts.formButtons(canSend: content.canSend, locale: english),
            actions: [], width: 512, locale: english
        ) { ConversationLayouts.formBody(content, width: $0, readingSize: .medium, locale: english) }
    }

    private func fills(_ layout: RowLayout) -> [(CGRect, NativeColor)] {
        layout.items.compactMap { item in
            if case .fill(let frame, _, let color) = item { (frame, color) } else { nil }
        }
    }

    @Test func aFormHasCancelThenSend() throws {
        let buttons = ConversationLayouts.formButtons(canSend: true, locale: english)

        // The app's "Send", whatever the agent wrote, after the chrome's "Cancel", which declines at once.
        #expect(buttons == [CardFooterButton(title: "Send", command: CardCommand.answer, style: .primary)])
        #expect(CardDecline.cancel(locale: english).asksReason == false)
        let layout = card(content)
        let cancel = try #require(layout.hits.first { $0.action == .command(CardCommand.decline) })
        let send = try #require(layout.hits.first { $0.action == .command(CardCommand.answer) })
        #expect(cancel.frame.maxX < send.frame.minX, "the decline on the left")
        #expect(cancel.label == "Cancel" && send.label == "Send")
        #expect(ConversationLayouts.formButtons(canSend: true, locale: french).map(\.title) == ["Envoyer"])
        #expect(ConversationLayouts.formActivateLabel(locale: english) == "Fill in")
        #expect(ConversationLayouts.formActivateLabel(locale: french) == "Remplir")

        // A value that cannot be sent disables Send: it draws, and takes no click.
        var broken = content
        broken.canSend = false
        #expect(ConversationLayouts.formButtons(canSend: false, locale: english).map(\.isEnabled) == [false])
        let disabled = card(broken)
        #expect(!disabled.hits.contains { $0.action == .command(CardCommand.answer) })
        #expect(disabled.texts.contains { $0.block.text.string == "Send" })
        #expect(disabled.hits.contains { $0.action == .command(CardCommand.decline) }, "Cancel still declines")
    }

    @Test func eachFieldIsARowItsLabelInAColumnItsControlAfter() {
        let geometry = FormGeometry(content, width: width, readingSize: .medium, locale: english)
        let rows = geometry.rows

        #expect(rows.map(\.field.id) == ["bump", "branch", "draft", "reviewers", "notes"])
        // The labels share a column as wide as the widest, and every control starts after it.
        #expect(Set(rows.map(\.labelOrigin.x)) == [0])
        #expect(Set(rows.map(\.control.minX)).count == 1)
        #expect(rows.allSatisfy { $0.control.minX >= $0.labelWidth + Spacing.m })
        #expect(rows.allSatisfy { $0.control.maxX <= width })
        // Each row under the one before, and the body as high as they are.
        for (above, below) in zip(rows, rows.dropFirst()) {
            #expect(below.control.minY >= above.bottom + Spacing.s, "\(below.field.id)")
        }
        #expect(geometry.height == rows.last?.bottom)
        // Three short options are segments, a text takes the room, a number a short field, the
        // notes three lines.
        #expect(rows[0].segments(count: 3).count == 3)
        #expect(rows[1].control.width == width - rows[1].control.minX)
        #expect(rows[2].style == .toggle)
        #expect(rows[3].control.width <= Size.shortField)
        #expect(rows[4].style == .field(lines: FormGeometry.textLines))
        #expect(rows[4].control.height > rows[1].control.height)
        // The hint under its control, after "Required" for a required field.
        #expect(rows[1].note?.text.string == "Required · The branch the release is cut from.")
        #expect(rows[1].noteOrigin.y > rows[1].control.maxY)
    }

    @Test func manyOptionsOpenAPopup() {
        let options = ["one", "two", "three", "four", "five"]
        let many = FormCardContent(fields: [.init(id: "pick", label: "Pick", kind: .choice(nil, options: options))])

        let row = FormGeometry(many, width: width, readingSize: .medium, locale: english).rows[0]

        #expect(row.style == .menu)
        #expect(row.segments(count: options.count).isEmpty)
        let poster = ConversationLayouts.formBody(many, width: width, readingSize: .medium, locale: english)
        #expect(poster.texts.map(\.block.text.string) == ["Pick", "Choose…"])
        let translated = ConversationLayouts.formBody(many, width: width, readingSize: .medium, locale: french)
        #expect(translated.texts.map(\.block.text.string) == ["Pick", "Choisir…"])
    }

    @Test func thePosterShowsEveryValueWhereTheViewStands() {
        let poster = ConversationLayouts.formBody(content, width: width, readingSize: .medium, locale: english)
        let geometry = FormGeometry(content, width: width, readingSize: .medium, locale: english)

        let strings = poster.texts.map(\.block.text.string)
        #expect(
            strings == [
                "Version", "patch", "minor", "major", "Branch", "main",
                "Required · The branch the release is cut from.",
                "Publish as a draft", "Reviewers", "2", "Notes", "What changed",
            ])
        #expect(poster.height == geometry.height)
        #expect(poster.hits.isEmpty, "the view hosted over it takes the clicks")
        // The chosen segment raised, the toggle on in green.
        let colors = fills(poster).map(\.1)
        #expect(colors.contains(.surfaceSecondary) && colors.contains(.success))
        var off = content
        off.fields[2].kind = .toggle(false)
        let offColors = fills(ConversationLayouts.formBody(off, width: width, readingSize: .medium, locale: english))
        #expect(!offColors.map(\.1).contains(.success) && offColors.map(\.1).contains(.strongFill))
    }

    @Test func theFormFollowsTheReadingSize() {
        let small = FormGeometry(content, width: width, readingSize: .small, locale: english)
        let large = FormGeometry(content, width: width, readingSize: .large, locale: english)

        #expect(large.height > small.height)
        #expect(large.rows[1].control.height > small.rows[1].control.height)
    }

    @Test func aProblemTakesThePlaceOfTheHintInRed() throws {
        var broken = content
        broken.fields[1].kind = .text("", placeholder: "main")
        broken.fields[1].problem = .required
        broken.canSend = false

        let row = FormGeometry(broken, width: width, readingSize: .medium, locale: english).rows[1]

        let note = try #require(row.note)
        #expect(note.text.string == "Fill this in.")
        let color = note.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(color == NativeColor(TextTone.danger).nsColor)
        let layout = card(broken)
        #expect(layout.texts.contains { $0.block.text.string == "main" }, "the grey placeholder")
    }

    @Test func aRequiredFieldSaysSoInGreyFromTheStart() throws {
        let fields: [FormCardContent.Field] = [
            .init(id: "name", label: "Name", isRequired: true, kind: .text("")),
            .init(id: "branch", label: "Branch", hint: "Cut from it.", isRequired: true, kind: .text("main")),
            .init(id: "bump", label: "Version", isRequired: true, kind: .choice(nil, options: ["patch", "minor"])),
            .init(id: "draft", label: "Draft", isRequired: true, kind: .toggle(false)),
            .init(id: "notes", label: "Notes", kind: .text("")),
        ]
        let content = FormCardContent(fields: fields, canSend: false)

        let rows = FormGeometry(content, width: width, readingSize: .medium, locale: english).rows
        let notes = rows.map { $0.note?.text.string }
        #expect(notes == ["Required", "Required · Cut from it.", "Required", nil, nil], "a toggle always holds one")
        for note in rows.compactMap(\.note) {
            let color = note.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            #expect(color == NativeColor.textSecondary.nsColor, "grey, not red, before the user edits it")
        }
        let translated = FormGeometry(content, width: width, readingSize: .medium, locale: french).rows
        #expect(translated.map { $0.note?.text.string }.prefix(2) == ["Obligatoire", "Obligatoire · Cut from it."])

        // The poster draws the line where the view hosted over it draws it, from the same rows.
        let poster = ConversationLayouts.formBody(content, width: width, readingSize: .medium, locale: english)
        let drawn = try #require(poster.texts.first { $0.block.text.string == "Required" })
        #expect(drawn.origin == rows[0].noteOrigin)
        let spoken = (poster.accessibilityLabel ?? "").split(separator: "\n").map(String.init)
        #expect(spoken[0] == "Name, Required" && spoken[1] == "Branch, main, Required, Cut from it.")

        // Once the user empties it, the red line takes its place.
        var edited = content
        edited.fields[0].problem = .required
        let note = try #require(FormGeometry(edited, width: width, readingSize: .medium, locale: english).rows[0].note)
        #expect(note.text.string == "Fill this in.")
        let color = note.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(color == NativeColor(TextTone.danger).nsColor)
    }

    @Test func eachProblemSaysWhatToDoInEnglishAndFrench() {
        let expected: [FormProblem: (english: String, french: String)] = [
            .required: ("Fill this in.", "Remplis ce champ."), .notANumber: ("Enter a number.", "Saisis un nombre."),
            .notWhole: ("Enter a whole number.", "Saisis un nombre entier."),
            .below(1): ("Enter 1 or more.", "Saisis 1 ou plus."), .above(5): ("Enter 5 or less.", "Saisis 5 ou moins."),
            .above(2.5): ("Enter 2.5 or less.", "Saisis 2,5 ou moins."),
        ]

        for (problem, text) in expected {
            #expect(problem.message(locale: english) == text.english, "\(problem)")
            #expect(problem.message(locale: french) == text.french, "\(problem)")
        }
        #expect(FormProblem.tooLong.message(locale: english) == "Shorten it to 2,000 characters.")
        let frenchLong = FormProblem.tooLong.message(locale: french)
        #expect(frenchLong.hasPrefix("Raccourcis-le à 2") && frenchLong.hasSuffix("000 caractères."))
    }

    @Test func aValueIsCheckedAsTheServiceChecksIt() {
        let text = FormFieldKind.text("  ")
        #expect(text.problem(isRequired: true, locale: english) == .required)
        #expect(text.problem(isRequired: false, locale: english) == nil)
        let long = FormFieldKind.text(String(repeating: "a", count: FormCardContent.maximumTextLength + 1))
        #expect(long.problem(isRequired: false, locale: english) == .tooLong)
        #expect(FormFieldKind.choice(nil, options: ["a", "b"]).problem(isRequired: true, locale: english) == .required)
        #expect(FormFieldKind.toggle(false).problem(isRequired: true, locale: english) == nil)

        let reviewers = { (text: String) in FormFieldKind.number(text, min: 1, max: 5, isWhole: true) }
        #expect(reviewers("").problem(isRequired: true, locale: english) == .required)
        #expect(reviewers("two").problem(isRequired: false, locale: english) == .notANumber)
        #expect(reviewers("2.5").problem(isRequired: false, locale: english) == .notWhole)
        #expect(reviewers("0").problem(isRequired: false, locale: english) == .below(1))
        #expect(reviewers("9").problem(isRequired: false, locale: english) == .above(5))
        #expect(reviewers("3").problem(isRequired: true, locale: english) == nil)
        let unbounded = FormFieldKind.number("9999999999999999")
        #expect(unbounded.problem(isRequired: false, locale: english) == .above(FormCardContent.largestNumber))

        // A number in the language of the reader, or with a point.
        #expect(FormFieldKind.numberValue("1,5", locale: french) == 1.5)
        #expect(FormFieldKind.numberValue("1.5", locale: french) == 1.5)
        #expect(FormFieldKind.numberValue(" 12 ", locale: english) == 12)
        #expect(FormFieldKind.numberValue("inf", locale: english) == nil)
        #expect(FormFieldKind.numberValue("1 000,5", locale: french) == 1000.5, "thousands grouped by a space")
        #expect(FormFieldKind.numberValue("12,000", locale: english) == 12000)
        #expect(FormFieldKind.numberValue("-0,25", locale: french) == -0.25)
        #expect(FormFieldKind.numberValue("1,5", locale: Locale(identifier: "de")) == 1.5)
        #expect(
            FormFieldKind.numberValue("1.5x", locale: french) == nil, "the whole text, never the number it starts with")
        #expect(FormFieldKind.numberValue("1.5.2", locale: english) == nil)
        #expect(FormFieldKind.numberValue("", locale: english) == nil)
        #expect(FormFieldKind.numberText(1.5, locale: french) == "1,5")
        #expect(FormFieldKind.numberText(12000, locale: english) == "12000")
    }

    @Test func aSentFormSaysSentAndShowsItsValues() {
        #expect(ConversationLayouts.formSummary(locale: english) == "Sent")
        #expect(ConversationLayouts.formSummary(locale: french) == "Envoyé")

        let summary = ConversationLayouts.formSummary(locale: english)
        let answered = card(content, state: .answered(summary: summary, time: "14:02"))
        #expect(answered.height == ConversationLayouts.cardHeaderHeight, "folded into one line")
        #expect(answered.texts.map(\.block.text.string) == ["Settings of the release", "· Sent", "14:02"])

        // Opened, the values as labels and values; a field left empty shows nothing.
        let values = ConversationLayouts.formValues(content, width: width, locale: english)
        #expect(
            values.texts.map(\.block.text.string) == [
                "Version", "minor", "Branch", "main", "Publish as a draft", "On", "Reviewers", "2",
            ])
        let translated = ConversationLayouts.formValues(content, width: width, locale: french)
        #expect(translated.texts.map(\.block.text.string).contains("Oui"))
        let empty = FormCardContent(fields: [.init(id: "notes", label: "Notes", kind: .text(""))])
        #expect(ConversationLayouts.formValues(empty, width: width, locale: english).height == 0)
    }

    @Test func voiceOverReadsEachFieldItsValueAndItsLine() {
        let spoken = ConversationLayouts.formBody(content, width: width, readingSize: .medium, locale: english)
        #expect(
            spoken.accessibilityLabel == """
                Version, minor
                Branch, main, Required, The branch the release is cut from.
                Publish as a draft, On
                Reviewers, 2
                Notes
                """)

        var broken = content
        broken.fields[3].kind = .number("9", min: 1, max: 5, isWhole: true)
        broken.fields[3].problem = .above(5)
        let translated = ConversationLayouts.formBody(broken, width: width, readingSize: .medium, locale: french)
        let lines = (translated.accessibilityLabel ?? "").split(separator: "\n").map(String.init)
        #expect(lines[2] == "Publish as a draft, Oui")
        #expect(lines[3] == "Reviewers, 9, Saisis 5 ou moins.")
    }
}
