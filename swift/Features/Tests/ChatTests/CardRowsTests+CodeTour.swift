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
    func perform(_ command: String, on card: Hubloo_V1_Card = tour, state: inout CardRowState) async -> Bool {
        await CardRows.perform(command, entry: Self.entry(card), state: &state, context: CardContext())
    }

    @Test func aCodeTourMapsItsStepsOntoTheDesignSystem() throws {
        var step = Self.tourStep("Find", path: "a.go", line: 12)
        step.endLine = 0
        step.firstLine = 0
        let card = Self.codeTour([Self.tourStep("Declare", path: "s.ts", line: 40), step])

        let content = try #require(
            CardRows.codeTourContent(card.codeTour, state: CardRowState(element: ["step": "1", "steps": "shown"])))

        #expect(content.steps.map(\.title) == ["Declare", "Find"])
        #expect(content.steps[0].path == "s.ts" && content.steps[0].note == "What Declare does.")
        #expect(content.steps[0].startLine == 40 && content.steps[0].endLine == 40)
        #expect(content.steps[0].lines == ["before", "line 40", "after"] && content.steps[0].firstLine == 39)
        #expect(content.steps[1].endLine == 12, "an end before the start points at the start")
        #expect(content.steps[1].firstLine == 1, "the lines count from 1")
        #expect(content.current == 1 && content.showsSteps)

        let start = try #require(CardRows.codeTourContent(card.codeTour, state: CardRowState()))
        #expect(start.current == 0 && !start.showsSteps, "the first step, the list hidden")
        let far = try #require(CardRows.codeTourContent(card.codeTour, state: CardRowState(element: ["step": "9"])))
        #expect(far.current == 1, "a step past the end is the last")
        #expect(CardRows.codeTourContent(Self.codeTour([]).codeTour, state: CardRowState()) == nil)
    }

    @Test func aCodeTourCardDrawsTheStepTheReaderIsOn() {
        let first = cardLayout(Self.tour)

        let fallback = "1. The registry finds the tool (agenttools.go:12)"
        #expect(texts(first).contains("Find") == false && texts(first).contains("Declare"))
        #expect(texts(first).contains("What Declare does."))
        #expect(!texts(first).contains(fallback), "the steps, not the fallback")
        #expect(first.spokenText.hasPrefix("How a tool is called, Step 1 of 3\nDeclare, apps/runner/src/session.ts"))
        let buttons = [CodeTourCommand.toggleSteps, CodeTourCommand.previous, CodeTourCommand.next]
        #expect(buttons.allSatisfy { hit($0, in: first) != nil }, "the header moves through the tour")

        let second = cardLayout(Self.tour, state: CardRowState(element: ["step": "1"]))
        #expect(texts(second).contains("Find") && !texts(second).contains("Declare"))

        let list = cardLayout(Self.tour, state: CardRowState(element: ["step": "1", "steps": "shown"]))
        #expect(texts(list).contains("Declare") && texts(list).contains("Find") && texts(list).contains("Answer"))
        #expect((0..<3).allSatisfy { hit(CodeTourCommand.step($0), in: list) != nil })

        let empty = cardLayout(Self.codeTour([]))
        #expect(texts(empty).contains(fallback), "no step draws the fallback")
    }

    @Test func theArrowsOfACodeTourGoRoundItsSteps() async {
        var state = CardRowState()

        #expect(await perform(CodeTourCommand.next, state: &state))
        #expect(CardRows.codeTourStep(state) == 1)
        #expect(await perform(CodeTourCommand.next, state: &state))
        #expect(await perform(CodeTourCommand.next, state: &state))
        #expect(CardRows.codeTourStep(state) == 0, "past the last step comes the first")
        #expect(await perform(CodeTourCommand.previous, state: &state))
        #expect(CardRows.codeTourStep(state) == 2, "before the first comes the last")

        var far = CardRowState(element: ["step": "7"])
        #expect(await perform(CodeTourCommand.previous, state: &far))
        #expect(CardRows.codeTourStep(far) == 1, "a step past the end counts as the last")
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
        #expect(state == before)
        var empty = CardRowState()
        #expect(await perform(CodeTourCommand.next, on: Self.codeTour([]), state: &empty) == false)
        #expect(CardRows.codeTourView(Self.entry(Self.tour), state: state, context: CardContext()) == nil)
        #expect(CardRows.codeTourAnswer(for: Self.entry(Self.tour), state: state, context: CardContext()) == nil)
    }
}
