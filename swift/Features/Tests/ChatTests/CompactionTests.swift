import Kit
import Testing

@testable import Chat

@Suite struct CompactionTests {
    /// shape names each row by its kind, a compaction with its summary.
    private func shape(_ rows: [TranscriptRow]) -> [String] {
        rows.compactMap { row in
            switch row {
            case .user(let user): "user:\(user.text)"
            case .agentText(_, let text, _): "text:\(text)"
            case .compaction(_, let summary, let idle): idle ? "idle compaction:\(summary)" : "compaction:\(summary)"
            case .card(let entry): "card:\(entry.card.title)"
            case .streaming: nil
            default: "other"
            }
        }
    }

    @Test func aCardShownAfterACompactionStandsAfterItsMark() {
        var builder = ItemBuilder()
        builder.text("C'est fait.")
        builder.compaction(summary: "1. L'auth est en middleware.")
        builder.card(
            .with {
                $0.title = "Déploiements"
                $0.timeline = .init()
            })
        #expect(
            shape(TranscriptBuilder().rows(for: builder.items)) == [
                "text:C'est fait.", "compaction:1. L'auth est en middleware.", "card:Déploiements",
            ])
    }

    @Test func aCompactionIsAMarkAfterTheRowsItSummarizes() {
        var builder = ItemBuilder()
        builder.user("Passe l'auth en middleware")
        builder.text("C'est fait.")
        builder.user("/compact")
        builder.compaction(summary: "1. L'auth est en middleware.")
        builder.user("Et la déconnexion ?")
        let rows = TranscriptBuilder().rows(for: builder.items)
        #expect(
            shape(rows) == [
                "user:Passe l'auth en middleware", "text:C'est fait.", "user:/compact",
                "compaction:1. L'auth est en middleware.", "user:Et la déconnexion ?",
            ])
    }

    @Test func aCompactionWithoutItsSummaryYetIsAMarkAllTheSame() {
        var builder = ItemBuilder()
        builder.text("C'est fait.")
        builder.compaction(summary: "")
        #expect(shape(TranscriptBuilder().rows(for: builder.items)) == ["text:C'est fait.", "compaction:"])
    }

    @Test func theMarkOfACompactionSaysSo() {
        var notice = Hubloo_V1_Notice()
        notice.kind = .compacted
        #expect(NoticeText.line(of: notice) == "Conversation compacted")
    }

    @Test func aCompactionMadeWhileTheAgentWasIdleIsAMarkOfItsOwn() {
        var builder = ItemBuilder()
        builder.text("C'est fait.")
        builder.compaction(summary: "1. L'auth est en middleware.", idle: true)
        #expect(
            shape(TranscriptBuilder().rows(for: builder.items)) == [
                "text:C'est fait.", "idle compaction:1. L'auth est en middleware.",
            ])
        var notice = Hubloo_V1_Notice()
        notice.kind = .compacted
        notice.idle = true
        #expect(NoticeText.line(of: notice) == "Compacted while idle, before the cache expired")
    }
}
