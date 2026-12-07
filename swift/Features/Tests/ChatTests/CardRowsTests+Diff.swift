import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The diff card: its excerpts mapped onto the diff of the design system, the size of the change in
/// its tag.
extension CardRowsTests {
    /// A line of an excerpt.
    static func diffLine(
        _ kind: Hubloo_V1_DiffLineKind, _ text: String, old: Int32 = 0, new: Int32 = 0
    ) -> Hubloo_V1_DiffExcerptLine {
        .with {
            $0.kind = kind
            $0.text = text
            $0.oldNumber = old
            $0.newNumber = new
        }
    }

    /// A card of `show_diff` showing excerpts of a change of 14 files.
    static func diff(_ excerpts: [Hubloo_V1_DiffExcerpt], truncated: Bool = false) -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_13"
            $0.toolName = "show_diff"
            $0.title = "The changes to review"
            $0.fallbackText = "14 files changed, +186 -41"
            $0.symbol = "plusminus"
            $0.state = .shown
            $0.diff = .with {
                $0.excerpts = excerpts
                $0.changedFiles = 14
                $0.added = 186
                $0.removed = 41
                $0.truncated = truncated
            }
        }
    }

    /// The excerpt of a file changed in two places.
    static let idleExcerpt = Hubloo_V1_DiffExcerpt.with {
        $0.path = "internal/executor/idle.go"
        $0.status = .modified
        $0.added = 9
        $0.removed = 3
        $0.lines = [
            Self.diffLine(.context, "func (w *watcher) arm(s Session) {", old: 40, new: 40),
            Self.diffLine(.removal, "\tdeadline := s.CreatedAt.Add(cacheTTL)", old: 41),
            Self.diffLine(.addition, "\tdeadline := s.LastTurnEndedAt.Add(cacheTTL)", new: 41),
            Self.diffLine(.gap, ""),
            Self.diffLine(.unspecified, "\t}", old: 93, new: 95),
        ]
        $0.note = "The deadline starts at the end of the last turn."
    }

    @Test func aDiffMapsItsExcerptsOntoTheDesignSystem() throws {
        let untracked = Hubloo_V1_DiffExcerpt.with {
            $0.path = "apps/runner/src/compact.ts"
            $0.status = .untracked
            $0.added = 2
            $0.lines = [Self.diffLine(.addition, "send(compactable);", new: 1)]
        }

        let card = Self.diff([Self.idleExcerpt, untracked], truncated: true)

        let content = try #require(CardRows.diffContent(card.diff))

        #expect(content.changedFiles == 14 && content.added == 186 && content.removed == 41 && content.isTruncated)
        #expect(content.excerpts.map(\.path) == ["internal/executor/idle.go", "apps/runner/src/compact.ts"])
        #expect(content.excerpts.map(\.status) == [.modified, .added], "an untracked file is new")
        #expect(content.excerpts.map(\.note) == ["The deadline starts at the end of the last turn.", nil])
        let lines = content.excerpts[0].lines
        #expect(lines.map(\.kind) == [.context, .removal, .addition, .gap, .context], "an unknown kind is unchanged")
        #expect(lines.map(\.oldNumber) == [40, 41, nil, nil, 93], "a zero is no number")
        #expect(lines.map(\.newNumber) == [40, nil, 41, nil, 95])
        #expect(content.excerpts[0].added == 9 && content.excerpts[0].removed == 3)

        #expect(CardRows.diffStatus(.deleted) == .deleted && CardRows.diffStatus(.renamed) == .renamed)
        #expect(CardRows.diffStatus(.UNRECOGNIZED(9)) == .modified, "a status of a newer service")
        #expect(CardRows.diffLine(Self.diffLine(.UNRECOGNIZED(9), "x")).kind == .context)
        #expect(CardRows.diffContent(Self.diff([]).diff) == nil, "nothing to show")
    }

    @Test func aDiffCardDrawsItsExcerptsAndCountsTheChangeInItsTag() {
        let laid = cardLayout(Self.diff([Self.idleExcerpt]))

        #expect(texts(laid).contains("The changes to review"))
        #expect(texts(laid).contains("· 14 files, +186 \u{2212}41"), "the size of the change, grey after the title")
        #expect(texts(laid).contains("internal/executor/idle.go"))
        #expect(texts(laid).contains("The deadline starts at the end of the last turn."))
        #expect(!texts(laid).contains("14 files changed, +186 -41"), "the excerpts, not the fallback")
        #expect(laid.spokenText.contains("line 41, removed, \tdeadline"), "VoiceOver says the kind its row tells")
        #expect(laid.hits.isEmpty, "a diff asks nothing")

        let cut = cardLayout(Self.diff([Self.idleExcerpt], truncated: true))
        #expect(texts(cut).contains("· 14+ files, +186 \u{2212}41"))
        #expect(texts(cut).contains { $0.hasPrefix("The change holds more files than git lists") })

        let empty = cardLayout(Self.diff([]))
        #expect(texts(empty).contains("14 files changed, +186 -41"), "a diff without an excerpt draws its fallback")
    }

    @Test @MainActor func aPathOfThisMacOpensItsFileAndALongExcerptFolds() async {
        let gone = Hubloo_V1_DiffExcerpt.with {
            $0.path = "internal/executor/old.go"
            $0.status = .deleted
            $0.removed = 30
            $0.lines = (1...30).map { number in Self.diffLine(.removal, "line \(number)", old: Int32(number)) }
        }
        let card = Self.diff([Self.idleExcerpt, gone])
        let local = CardContext(folder: "/nowhere/worksite", isLocal: true)
        func laid(_ state: CardRowState, _ context: CardContext) -> RowLayout {
            CardRows.layout(Self.entry(card), state: state, context: context, width: 500, locale: Self.english)
        }

        let here = laid(CardRowState(), local)
        #expect(hit("card/diff/open/0", in: here)?.label == "Open internal/executor/idle.go")
        #expect(hit("card/diff/open/1", in: here) == nil, "a deleted file has nothing to open")
        let remote = laid(CardRowState(), CardContext(folder: "/nowhere/worksite"))
        #expect(remote.hits.count == 1, "on another Mac, the fold alone")
        #expect(hit("card/diff/fold/0", in: here) == nil, "a short excerpt shows whole")
        #expect(hit("card/diff/fold/1", in: here)?.label == "Show all 30 lines")

        var state = CardRowState()
        let entry = Self.entry(card)
        var taken: [Bool] = []
        let commands = ["card/diff/fold/1", "card/diff/open/0", "card/diff/open/7", "card/diff/fold/x", CardKey.return]
        for command in commands {
            taken.append(await CardRows.perform(command, entry: entry, state: &state, context: local))
        }
        #expect(taken == [true, true, false, false, false], "its folds and paths; no key")
        #expect(state.element == ["fold/1": "open"])
        #expect(laid(state, local).spokenText.contains("line 30, removed"))
        let closed = await CardRows.perform("card/diff/fold/1", entry: entry, state: &state, context: local)
        #expect(closed && state.element.isEmpty, "the fold closes again")
    }
}
