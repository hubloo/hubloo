import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The form card: its fields mapped onto the form of the design system, the values the user gives
/// kept in the state of its row, and what Send and Cancel send.
extension CardRowsTests {
    /// A card of `ask_form` that settles a release, waiting for the user.
    static let release = Hubloo_V1_Card.with {
        $0.cardID = "crd_15"
        $0.toolName = "ask_form"
        $0.title = "Settings of the release"
        $0.fallbackText = "Version (patch, minor, major): minor"
        $0.symbol = "list.bullet.rectangle"
        $0.state = .waiting
        $0.form = .with {
            $0.fields = [
                field("bump", "Version", required: true) {
                    $0.choice = .with {
                        $0.options = ["patch", "minor", "major"]
                        $0.defaultValue = "minor"
                    }
                },
                field("branch", "Branch", hint: "The branch the release is cut from.", required: true) {
                    $0.text = .with {
                        $0.defaultValue = "main"
                        $0.placeholder = "main"
                    }
                },
                field("draft", "Publish as a draft") { $0.toggle = .with { $0.defaultValue = true } },
                field("reviewers", "Reviewers") {
                    $0.number = .with {
                        $0.defaultValue = 2
                        $0.min = 1
                        $0.max = 5
                        $0.integer = true
                    }
                },
                field("notes", "Release notes") {
                    $0.text = .with {
                        $0.placeholder = "What changed"
                        $0.multiline = true
                    }
                },
            ]
        }
    }

    private static func field(
        _ fieldID: String, _ label: String, hint: String = "", required: Bool = false,
        kind: (inout Hubloo_V1_FormField) -> Void
    ) -> Hubloo_V1_FormField {
        var field = Hubloo_V1_FormField.with {
            $0.fieldID = fieldID
            $0.label = label
            $0.hint = hint
            $0.required = required
        }
        kind(&field)
        return field
    }

    private static func value(_ fieldID: String, _ set: (inout Hubloo_V1_FormValue) -> Void) -> Hubloo_V1_FormValue {
        var value = Hubloo_V1_FormValue.with { $0.fieldID = fieldID }
        set(&value)
        return value
    }

    @Test func aFormMapsEachFieldHoldingTheValueItProposes() {
        var card = Self.release
        card.form.fields.append(Self.field("later", "A kind of a later version") { _ in })

        let content = CardRows.formContent(Self.entry(card), state: CardRowState(), locale: Self.english)

        #expect(
            content.fields == [
                .init(
                    id: "bump", label: "Version", isRequired: true,
                    kind: .choice("minor", options: ["patch", "minor", "major"])),
                .init(
                    id: "branch", label: "Branch", hint: "The branch the release is cut from.", isRequired: true,
                    kind: .text("main", placeholder: "main")),
                .init(id: "draft", label: "Publish as a draft", kind: .toggle(true)),
                .init(id: "reviewers", label: "Reviewers", kind: .number("2", min: 1, max: 5, isWhole: true)),
                .init(
                    id: "notes", label: "Release notes", kind: .text("", placeholder: "What changed", multiline: true)),
            ], "a kind this app does not know is left out")
        #expect(content.canSend)
        var unbounded = Self.release.form.fields[3]
        unbounded.number = .with { $0.integer = false }
        #expect(CardRows.formKind(unbounded, locale: Self.english) == .number("", min: nil, max: nil, isWhole: false))
        var offered = Self.release.form.fields[0]
        offered.choice.defaultValue = "huge"
        #expect(CardRows.formKind(offered, locale: Self.english) == .choice(nil, options: ["patch", "minor", "major"]))
    }

    @Test func aWaitingFormDrawsItsPosterUntilTheReaderActivatesIt() throws {
        let entry = Self.entry(Self.release)
        let poster = cardLayout(Self.release)

        #expect(texts(poster).contains("Release notes") && texts(poster).contains("minor"))
        #expect(!texts(poster).contains(Self.release.fallbackText), "its fields, not its fallback")
        let cancel = try #require(hit(CardCommand.decline, in: poster))
        let send = try #require(hit(CardCommand.answer, in: poster))
        #expect(cancel.label == "Cancel" && send.label == "Send")
        #expect(hit(CardCommand.declineWithReason, in: poster) == nil, "Cancel asks no reason")
        #expect(hit(CardCommand.activate, in: poster)?.label == "Fill in" && poster.slots.isEmpty)

        let active = cardLayout(Self.release, state: CardRowState(isActive: true))
        #expect(active.slots.map(\.key) == [CardCommand.slot(entry.id)])
        #expect(active.height == poster.height, "the view as high as its poster")
        // The slot grows with the reading size of the conversation, as the view does.
        let large = CardRows.layout(
            entry, state: CardRowState(isActive: true), context: CardContext(readingSize: .large), width: 500,
            locale: Self.english)
        #expect(large.slots.first.map { $0.frame.height > active.slots[0].frame.height } == true)
        #expect(CardRows.formView(entry, state: CardRowState(isActive: true), context: CardContext()) != nil)
        var sent = Self.release
        sent.state = .answered
        #expect(CardRows.formView(Self.entry(sent), state: CardRowState(), context: CardContext()) == nil)
    }

    @Test func sendSendsTheValuesTheFormProposes() async {
        let (model, _) = model()

        await model.perform(card: CardCommand.answer, on: Self.entry(Self.release))

        let values = [
            Self.value("bump") { $0.choice = "minor" }, Self.value("branch") { $0.text = "main" },
            Self.value("draft") { $0.toggle = true }, Self.value("reviewers") { $0.number = 2 },
        ]
        #expect(commands.cards == [.answer(cardID: "crd_15", answer: .with { $0.form = .with { $0.values = values } })])
    }

    @Test func aValueTheUserGivesIsKeptThenSent() async {
        let (model, _) = model()
        let entry = Self.entry(Self.release)

        await model.perform(card: "card/form/value/notes/Fix the crash / on launch", on: entry)
        // The hosted view hands its values to the context of the card, which runs them as a click would.
        await model.cardContext(for: entry).perform("card/form/value/bump/major")
        await model.perform(card: "card/form/value/draft/0", on: entry)
        await model.perform(card: "card/form/value/unknown/1", on: entry)
        await model.perform(card: "card/form/value/notes", on: entry)

        #expect(
            model.cardState(entry.id).element == [
                CardRows.formKey("notes"): "Fix the crash / on launch", CardRows.formKey("bump"): "major",
                CardRows.formKey("draft"): "0",
            ], "a field the form does not have, or no value, changes nothing")
        await model.perform(card: CardCommand.answer, on: entry)
        guard case .answer(_, let answer) = commands.cards.first else {
            Issue.record("nothing sent")
            return
        }
        let values = answer.form.values
        #expect(values.first { $0.fieldID == "bump" }?.choice == "major")
        #expect(values.first { $0.fieldID == "draft" }?.toggle == false)
        #expect(values.first { $0.fieldID == "notes" }?.text == "Fix the crash / on launch")
    }

    @Test func aValueThatCannotBeSentSaysWhyAndSendsNothing() async {
        let (model, _) = model()
        let entry = Self.entry(Self.release)

        await model.perform(card: "card/form/value/reviewers/9", on: entry)
        await model.perform(card: "card/form/value/branch/ ", on: entry)
        await model.perform(card: CardCommand.answer, on: entry)

        #expect(commands.cards.isEmpty, "nothing sent while a value cannot be")
        let laid = cardLayout(Self.release, state: model.cardState(entry.id))
        #expect(texts(laid).contains("Enter 5 or less.") && texts(laid).contains("Fill this in."))
        #expect(!texts(laid).contains("The branch the release is cut from."), "the problem in place of the hint")
        #expect(hit(CardCommand.answer, in: laid) == nil && texts(laid).contains("Send"), "Send drawn disabled")
        #expect(hit(CardCommand.decline, in: laid) != nil, "Cancel still declines")
        let content = CardRows.formContent(entry, state: model.cardState(entry.id), locale: Self.english)
        #expect(!content.canSend)
    }

    @Test func returnSendsTheFormAsSendDoesOnceSendIsEnabled() async {
        let (model, _) = model()
        let entry = Self.entry(Self.release)

        await model.perform(card: "card/form/value/branch/ ", on: entry)
        await model.perform(card: CardKey.return, on: entry)
        #expect(commands.cards.isEmpty, "Return sends nothing while Send is disabled")

        await model.perform(card: "card/form/value/branch/release", on: entry)
        // The view hosted over the poster sends Return from a field of one line through the context.
        await model.cardContext(for: entry).perform(CardKey.return)

        guard case .answer(let cardID, let answer) = commands.cards.first else {
            Issue.record("nothing sent")
            return
        }
        #expect(cardID == "crd_15" && commands.cards.count == 1)
        #expect(answer.form.values.first { $0.fieldID == "branch" }?.text == "release")
        var sent = Self.release
        sent.state = .answered
        var state = CardRowState()
        let performed = await CardRows.performForm(
            CardKey.return, entry: Self.entry(sent), state: &state, context: CardContext())
        #expect(!performed && commands.cards.count == 1, "a sent form takes no Return")
    }

    @Test func aRequiredFieldLeftEmptySaysWhySendIsDisabledBeforeAnyEdit() {
        var form = Self.release
        form.form.fields[4].required = true

        let laid = cardLayout(form)

        #expect(hit(CardCommand.answer, in: laid) == nil, "Send disabled: the notes are empty")
        #expect(texts(laid).contains("Required"), "the empty field says it is required, in grey")
        #expect(texts(laid).contains("Required · The branch the release is cut from."))
        #expect(!texts(laid).contains("Fill this in."), "the red line waits for an edit")
    }

    @Test func cancelDeclinesAtOnce() async {
        let (model, _) = model()

        await model.perform(card: CardCommand.decline, on: Self.entry(Self.release))

        #expect(commands.cards == [.decline(cardID: "crd_15", comment: "")])
        #expect(model.pendingDecline == nil, "no reason asked")
    }

    @Test func aSentFormSaysSentAndShowsTheValuesSent() async {
        var sent = Self.release
        sent.state = .answered
        sent.answer = .with {
            $0.form = .with {
                $0.values = [
                    Self.value("bump") { $0.choice = "major" }, Self.value("draft") { $0.toggle = false },
                    Self.value("reviewers") { $0.number = 3 }, Self.value("notes") { $0.text = "Fix the crash" },
                ]
            }
        }

        let line = cardLayout(sent)
        let opened = cardLayout(sent, state: CardRowState(isOpen: true, element: [CardRows.formKey("bump"): "patch"]))

        #expect(line.height == ConversationLayouts.cardHeaderHeight, "folded into its line")
        #expect(texts(line).contains("· Sent"))
        #expect(hit(CardCommand.answer, in: line) == nil && hit(CardCommand.decline, in: line) == nil)
        let shown = texts(opened)
        #expect(shown.contains("major") && shown.contains("Off") && shown.contains("3"))
        #expect(shown.contains("Fix the crash") && !shown.contains("patch"), "the values sent, not those kept")
        #expect(!shown.contains("Branch"), "a field sent empty shows nothing")
        var state = CardRowState()
        let performed = await CardRows.performForm(
            "card/form/value/bump/minor", entry: Self.entry(sent), state: &state, context: CardContext())
        #expect(!performed && state.element.isEmpty, "a sent form keeps nothing more")
    }
}
