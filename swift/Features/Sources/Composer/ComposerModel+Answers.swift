import Kit

/// The answers of the composer to the questions of the agent: the dock that replaces it while a
/// tool, a plan or questions wait for the user.
extension ComposerModel {
    /// The options chosen in the question dock of prompt.
    public func choices(for prompt: PermissionPrompt) -> [Int: Set<Int>] {
        draft.requestID == prompt.requestID ? draft.choices : [:]
    }

    /// The texts written in the question dock of prompt.
    public func texts(for prompt: PermissionPrompt) -> [Int: String] {
        draft.requestID == prompt.requestID ? draft.texts : [:]
    }

    /// Keeps the options chosen in the question dock of prompt.
    public func setChoices(_ choices: [Int: Set<Int>], for prompt: PermissionPrompt) {
        draft = QuestionDraft(requestID: prompt.requestID, choices: choices, texts: texts(for: prompt))
    }

    /// Keeps the texts written in the question dock of prompt.
    public func setTexts(_ texts: [Int: String], for prompt: PermissionPrompt) {
        draft = QuestionDraft(requestID: prompt.requestID, choices: choices(for: prompt), texts: texts)
    }

    /// Whether every question of prompt has an answer, so the dock may send them.
    public func canAnswer(_ prompt: PermissionPrompt) -> Bool {
        guard case .questions(let questions) = prompt.kind else { return true }
        return QuestionAnswers.isComplete(questions, choices: choices(for: prompt), texts: texts(for: prompt))
    }

    /// Answers the prompt of the dock: the questions with what the user chose and wrote.
    public func answer(_ prompt: PermissionPrompt, with answer: PromptAnswer) async {
        switch answer {
        case .allow:
            if case .questions(let questions) = prompt.kind {
                guard canAnswer(prompt) else { return }
                let answers = QuestionAnswers.answers(
                    to: questions, choices: choices(for: prompt), texts: texts(for: prompt))
                await send(for: prompt.requestID) {
                    try await $0.answerQuestions(self.sessionID, requestID: prompt.requestID, answers: answers)
                }
            } else {
                await self.answer(requestID: prompt.requestID, allow: true)
            }
        case .always: await self.answer(requestID: prompt.requestID, allow: true, always: true)
        case .refuse: await self.answer(requestID: prompt.requestID, allow: false)
        case .revise: isRevisingPlan = true
        }
    }

    /// Whether the last answer to prompt did not go through.
    public func isFailed(_ prompt: PermissionPrompt) -> Bool {
        failedRequestID == prompt.requestID
    }

    private func answer(requestID: String, allow: Bool, always: Bool = false) async {
        await send(for: requestID) {
            try await $0.answerPermission(
                self.sessionID, requestID: requestID, allow: allow, always: always, message: "")
        }
    }
}

/// QuestionDraft is what the user chose and wrote in the question dock of one request.
struct QuestionDraft {
    var requestID = ""
    var choices: [Int: Set<Int>] = [:]
    var texts: [Int: String] = [:]
}
