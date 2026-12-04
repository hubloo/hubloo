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
        #expect(NoticeText.line(of: notice(.resumedAfterRestart)).contains("cut short"))
        #expect(NoticeText.line(of: notice(.resumedAfterCrash)).contains("cut short"))
        #expect(NoticeText.line(of: notice(.questionLost)).contains("question is lost"))
    }

    @Test func aTurnGoneOnWith() {
        #expect(NoticeText.line(of: notice(.continuedAfterRestart)).contains("picks up its turn"))
        #expect(NoticeText.line(of: notice(.continuedAfterCrash)).contains("picks up its turn"))
        #expect(NoticeText.line(of: notice(.continuedAfterRestart, text: "Newer")) != "Newer")
    }

    @Test func aMissingConversationOrFolderSaysSo() {
        #expect(NoticeText.line(of: notice(.conversationNotFound)).hasPrefix("Conversation not found"))
        #expect(NoticeText.line(of: notice(.folderMissing)).contains("no longer exists"))
    }

    @Test func aFailureOfTheAPISaysWhatFailedAndNeverTheTextOfTheService() {
        let kinds = Hubloo_V1_ApiErrorKind.allCases
        let lines = kinds.map { kind in
            var failure = notice(.apiError, text: "API Error: Connection refused")
            failure.apiError = kind
            return NoticeText.line(of: failure)
        }
        #expect(Set(lines).count == kinds.count)
        #expect(lines.allSatisfy { !$0.isEmpty && !$0.contains("Connection refused") })
        func line(_ kind: Hubloo_V1_ApiErrorKind) -> String {
            var failure = notice(.apiError)
            failure.apiError = kind
            return NoticeText.line(of: failure)
        }
        #expect(line(.network).contains("can’t be reached"))
        #expect(line(.promptTooLong) == "The conversation is too long: run /compact, then send your message again.")
        #expect(line(.billing).hasPrefix("Not enough credit"))
        #expect(line(.modelNotFound).contains("model"))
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
