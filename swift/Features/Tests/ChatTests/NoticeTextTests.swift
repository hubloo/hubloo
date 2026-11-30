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

    @Test func aMissingConversationOrFolderSaysSo() {
        #expect(NoticeText.line(of: notice(.conversationNotFound)).hasPrefix("Conversation introuvable"))
        #expect(NoticeText.line(of: notice(.folderMissing)).contains("n’existe plus"))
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
        #expect(line(.network).contains("injoignable"))
        #expect(line(.promptTooLong) == "La conversation est trop longue : lance /compact puis renvoie ton message.")
        #expect(line(.billing).hasPrefix("Crédit insuffisant"))
        #expect(line(.modelNotFound).contains("modèle"))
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
