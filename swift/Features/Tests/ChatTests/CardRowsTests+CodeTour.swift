import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The code tour card: its steps mapped onto the design system, and the step and the list of the
/// steps kept as the state of the chat.
extension CardRowsTests {
    /// A step of a code tour pointing at its middle line.
    static func tourStep(_ title: String, path: String, line: Int32) -> Hubloo_V1_CodeTourStep {
        .with {
            $0.title = title
            $0.path = path
            $0.startLine = line
            $0.endLine = line
            $0.note = "What \(title) does."
            $0.lines = ["before", "line \(line)", "after"]
            $0.firstLine = line - 1
        }
    }

    /// A card of `code_tour` walking through steps.
    static func codeTour(_ steps: [Hubloo_V1_CodeTourStep]) -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_4"
            $0.toolName = "code_tour"
            $0.title = "How a tool is called"
            $0.fallbackText = "1. The registry finds the tool (agenttools.go:12)"
            $0.symbol = "map"
            $0.state = .shown
            $0.codeTour = .with { $0.steps = steps }
        }
    }

    static let tour = codeTour([
        tourStep("Declare", path: "apps/runner/src/session.ts", line: 40),
        tourStep("Find", path: "internal/agenttools/agenttools.go", line: 12),
        tourStep("Answer", path: "internal/agenttools/agenttools.go", line: 30),
    ])

    /// Runs a command of the code tour card on state, returning whether it changed.
    func perform(
        _ command: String, on card: Hubloo_V1_Card = tour, state: inout CardRowState,
        context: CardContext = CardContext()
    ) async -> Bool {
        await CardRows.perform(command, entry: Self.entry(card), state: &state, context: context)
    }

    @Test func aCodeTourMapsItsStepsOntoTheDesignSystem() throws {
        var step = Self.tourStep("Find", path: "a.go", line: 12)
        step.endLine = 0
        step.firstLine = 0
        let card = Self.codeTour([Self.tourStep("Declare", path: "s.ts", line: 40), step])
        let state = CardRowState(element: ["step": "1", "steps": "shown", "lines": "shown"])

        let content = try #require(CardRows.codeTourContent(card.codeTour, state: state, context: CardContext()))

        #expect(content.steps.map(\.title) == ["Declare", "Find"])
        #expect(content.steps[0].path == "s.ts" && content.steps[0].note == "What Declare does.")
        #expect(content.steps[0].startLine == 40 && content.steps[0].endLine == 40)
        #expect(content.steps[0].lines == ["before", "line 40", "after"] && content.steps[0].firstLine == 39)
        #expect(content.steps[1].endLine == 12, "an end before the start points at the start")
        #expect(content.steps[1].firstLine == 1, "the lines count from 1")
        #expect(content.current == 1 && content.showsSteps && content.showsAllLines)
        #expect(content.steps.allSatisfy { !$0.opensFile }, "no worksite on this Mac")

        let local = CardContext(folder: "/sites/cards", isLocal: true)
        let outside = Self.tourStep("Leave", path: "../other/a.go", line: 3)
        let paths = Self.codeTour([step, outside, Self.tourStep("Root", path: "/etc/hosts", line: 1)])
        let opens = try #require(CardRows.codeTourContent(paths.codeTour, state: CardRowState(), context: local))
        #expect(opens.steps.map(\.opensFile) == [true, false, false], "a file of the worksite alone")

        let start = try #require(CardRows.codeTourContent(card.codeTour, state: CardRowState(), context: CardContext()))
        #expect(start.current == 0 && !start.showsSteps && !start.showsAllLines, "the first step, the list hidden")
        let past = CardRowState(element: ["step": "9"])
        let far = try #require(CardRows.codeTourContent(card.codeTour, state: past, context: CardContext()))
        #expect(far.current == 1, "a step past the end is the last")
        let none = CardRows.codeTourContent(Self.codeTour([]).codeTour, state: CardRowState(), context: CardContext())
        #expect(none == nil)
    }

    @Test func aCodeTourCardDrawsTheStepTheReaderIsOn() {
        let first = cardLayout(Self.tour)

        let fallback = "1. The registry finds the tool (agenttools.go:12)"
        #expect(texts(first).contains("Find") == false && texts(first).contains("Declare"))
        #expect(texts(first).contains("What Declare does."))
        #expect(!texts(first).contains(fallback), "the steps, not the fallback")
        #expect(first.spokenText.hasPrefix("How a tool is called, Step 1 of 3\nDeclare, apps/runner/src/session.ts"))
        #expect(hit(CodeTourCommand.toggleSteps, in: first) != nil && hit(CodeTourCommand.next, in: first) != nil)
        #expect(hit(CodeTourCommand.previous, in: first) == nil, "nothing before the first step")
        #expect(hit(CodeTourCommand.open(0), in: first) == nil, "no file to open off the worksite")

        let local = CardRows.layout(
            Self.entry(Self.tour), state: CardRowState(), context: CardContext(folder: "/sites/cards", isLocal: true),
            width: 500, locale: Self.english)
        #expect(hit(CodeTourCommand.open(0), in: local) != nil, "the path opens its file")

        let second = cardLayout(Self.tour, state: CardRowState(element: ["step": "1"]))
        #expect(texts(second).contains("Find") && !texts(second).contains("Declare"))
        #expect(hit(CodeTourCommand.previous, in: second) != nil && hit(CodeTourCommand.next, in: second) != nil)
        let last = cardLayout(Self.tour, state: CardRowState(element: ["step": "2"]))
        #expect(hit(CodeTourCommand.previous, in: last) != nil && hit(CodeTourCommand.next, in: last) == nil)

        let list = cardLayout(Self.tour, state: CardRowState(element: ["step": "1", "steps": "shown"]))
        #expect(texts(list).contains("Declare") && texts(list).contains("Find") && texts(list).contains("Answer"))
        #expect((0..<3).allSatisfy { hit(CodeTourCommand.step($0), in: list) != nil })

        var long = Self.tourStep("Long", path: "a.go", line: 10)
        long.lines = (1...30).map { "line \($0)" }
        let folded = cardLayout(Self.codeTour([long]))
        #expect(hit(CodeTourCommand.fold, in: folded)?.label == "Show all 30 lines")

        let empty = cardLayout(Self.codeTour([]))
        #expect(texts(empty).contains(fallback), "no step draws the fallback")
    }

    @Test func theArrowsOfACodeTourStopAtItsEnds() async {
        var state = CardRowState()

        #expect(await perform(CodeTourCommand.previous, state: &state) == false, "nothing before the first")
        #expect(await perform(CodeTourCommand.next, state: &state))
        #expect(CardRows.codeTourStep(state) == 1)
        #expect(await perform(CodeTourCommand.next, state: &state))
        #expect(CardRows.codeTourStep(state) == 2)
        #expect(await perform(CodeTourCommand.next, state: &state) == false, "nothing after the last")
        #expect(CardRows.codeTourStep(state) == 2)
        #expect(await perform(CodeTourCommand.previous, state: &state))
        #expect(CardRows.codeTourStep(state) == 1)

        var far = CardRowState(element: ["step": "7"])
        #expect(await perform(CodeTourCommand.next, state: &far) == false, "a step past the end counts as the last")
        #expect(await perform(CodeTourCommand.previous, state: &far))
        #expect(CardRows.codeTourStep(far) == 1)
    }

    @Test func theKeysOfACodeTourGoToAStep() async {
        var state = CardRowState(element: ["steps": "shown"])

        #expect(await perform(CardKey.digit(3), state: &state))
        #expect(CardRows.codeTourStep(state) == 2 && state.element["steps"] == nil, "3 goes to the third step")
        #expect(await perform(CardKey.digit(4), state: &state) == false, "the tour has three")
        #expect(await perform(CardKey.digit(0), state: &state) == false)
        #expect(await perform(CardKey.return, state: &state) == false, "Return stops at the last step")
        #expect(await perform(CardKey.digit(1), state: &state))
        #expect(await perform(CardKey.return, state: &state))
        #expect(CardRows.codeTourStep(state) == 1, "Return goes to the next step")
        #expect(await perform(CardKey.digit(2), state: &state) == false, "already there")
    }

    @Test func aLongStepOfACodeTourUnfoldsUntilTheReaderMoves() async {
        var state = CardRowState()

        #expect(await perform(CodeTourCommand.fold, state: &state))
        #expect(state.element["lines"] != nil)
        #expect(await perform(CodeTourCommand.fold, state: &state))
        #expect(state.element["lines"] == nil)
        #expect(await perform(CodeTourCommand.fold, state: &state))
        #expect(await perform(CodeTourCommand.next, state: &state))
        #expect(state.element["lines"] == nil, "the next step starts folded")
    }

    @Test func theListOfACodeTourOpensAndGoesToAStep() async {
        var state = CardRowState(element: ["step": "2"])

        #expect(await perform(CodeTourCommand.toggleSteps, state: &state))
        #expect(state.element["steps"] == "shown")
        #expect(await perform(CodeTourCommand.step(1), state: &state))
        #expect(CardRows.codeTourStep(state) == 1)
        #expect(state.element["steps"] == nil, "going to a step closes the list")
        #expect(await perform(CodeTourCommand.toggleSteps, state: &state))
        #expect(await perform(CodeTourCommand.toggleSteps, state: &state))
        #expect(state.element["steps"] == nil)

        let before = state
        #expect(await perform(CodeTourCommand.step(3), state: &state) == false, "no such step")
        #expect(await perform("card/code-tour/unknown", state: &state) == false)
        #expect(await perform(CodeTourCommand.open(0), state: &state) == false, "opening a file keeps the state")
        #expect(await perform(CodeTourCommand.open(5), state: &state) == false)
        #expect(state == before)
        var empty = CardRowState()
        #expect(await perform(CodeTourCommand.next, on: Self.codeTour([]), state: &empty) == false)
        #expect(CardRows.codeTourView(Self.entry(Self.tour), state: state, context: CardContext()) == nil)
        #expect(CardRows.codeTourAnswer(for: Self.entry(Self.tour), state: state, context: CardContext()) == nil)
    }
}
