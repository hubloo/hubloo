import Foundation
import SwiftProtobuf
import Testing

@testable import Kit

extension StoreTests {
    @Test func answersTheQuestionsAndThePlansOfTheAgent() async throws {
        let store = await storeWithSession()
        http.on("POST", "/v1/sessions/ses_1/permissions/req_1", answer: Hubloo_V1_AnswerPermissionResponse())
        http.on("POST", "/v1/sessions/ses_1/permissions/req_2", answer: Hubloo_V1_AnswerPermissionResponse())
        let answer = Hubloo_V1_QuestionAnswer.with {
            $0.question = "Which features?"
            $0.labels = ["Dark mode", "Offline"]
        }

        try await store.answerQuestions("ses_1", requestID: "req_1", answers: [answer])
        try await store.sendPlanBack("ses_1", requestID: "req_2", feedback: "Test it first.")

        let answered = try Hubloo_V1_AnswerPermissionRequest(serializedBytes: try #require(http.requests.first).body)
        #expect(answered.requestID == "req_1")
        #expect(answered.allow)
        #expect(!answered.always)
        #expect(answered.answers == [answer])
        let sentBack = try Hubloo_V1_AnswerPermissionRequest(serializedBytes: try #require(http.requests.last).body)
        #expect(sentBack.requestID == "req_2")
        #expect(!sentBack.allow)
        #expect(sentBack.feedback == "Test it first.")
        await store.disconnect(machine: "m1")
    }
}
