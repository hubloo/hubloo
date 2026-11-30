import Kit
import Testing

@testable import Chat

@Suite struct NoticeTextTests {
    private func notice(_ kind: Hubloo_V1_NoticeKind, text: String = "") -> Hubloo_V1_Notice {
        var notice = Hubloo_V1_Notice()
        notice.kind = kind
        notice.text = text
        return notice
    }

    @Test func everyKindHasALineOfItsOwn() {
        let kinds = Hubloo_V1_NoticeKind.allCases.filter { $0 != .unspecified }
        let lines = kinds.map { NoticeText.line(of: notice($0)) }
        #expect(lines.allSatisfy { !$0.isEmpty })
        #expect(Set(lines).count == kinds.count)
    }

    @Test func aTurnCutShort() {
        #expect(NoticeText.line(of: notice(.resumedAfterRestart)).contains("interrompu"))
        #expect(NoticeText.line(of: notice(.resumedAfterCrash)).contains("interrompu"))
        #expect(NoticeText.line(of: notice(.questionLost)).contains("question est perdue"))
    }

    @Test func aNoticeWithoutAKindSaysItsOwnText() {
        #expect(NoticeText.line(of: notice(.unspecified, text: "Bonjour")) == "Bonjour")
        #expect(NoticeText.line(of: notice(.UNRECOGNIZED(99), text: "Plus tard")) == "Plus tard")
    }

    @Test func theTranscriptWritesTheLineOfTheKind() {
        var item = Hubloo_V1_Item()
        item.id = "itm_1"
        item.notice = notice(.questionLost)
        let rows = TranscriptBuilder().rows(for: [item])
        guard case .notice(_, let text) = rows.first else {
            Issue.record("no notice row")
            return
        }
        #expect(text == NoticeText.line(of: notice(.questionLost)))
    }
}
