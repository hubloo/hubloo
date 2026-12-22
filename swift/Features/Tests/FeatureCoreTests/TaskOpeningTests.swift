import FeatureCore
import Foundation
import Testing

/// What the app says at the top of a chat of a task.
@Suite struct TaskOpeningTests {
    private let english = Locale(identifier: "en")

    private func words(_ opening: TaskOpening) -> String { String(opening.text(in: english).characters) }

    private func bold(_ opening: TaskOpening) -> [String] {
        let text = opening.text(in: english)
        return text.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
            .map { String(text[$0.range].characters) }
    }

    @Test func namesTheTaskThenItsFolders() {
        let two = TaskOpening(title: "Share a ride", folders: ["api", "mobile-app"])
        #expect(words(two) == "We are on the task Share a ride, in api and mobile-app.\nWhat do you want to do?")
        #expect(bold(two) == ["Share a ride", "api", "mobile-app"])
        let three = TaskOpening(title: "Share a ride", folders: ["api", "mobile-app", "docs"])
        #expect(words(three).hasPrefix("We are on the task Share a ride, in api, mobile-app, and docs."))
        #expect(words(TaskOpening(title: "Share", folders: ["api"])).hasPrefix("We are on the task Share, in api."))
    }

    @Test func aTaskThatLostItsFoldersNamesNone() {
        #expect(words(TaskOpening(title: "Share")) == "We are on the task Share.\nWhat do you want to do?")
    }

    @Test func whereTheAgentSpeaksFirstItAsksNothing() {
        let brief = TaskOpening(title: "Share a ride", folders: ["api", "mobile-app"], asks: false)
        #expect(words(brief) == "We are on the task Share a ride, in api and mobile-app.")
    }

    @Test func theNamesAreWrittenAsTheyAre() {
        let odd = TaskOpening(title: "Drop **all** `rm -rf` %@ [x](y)", folders: ["_api_"])
        #expect(words(odd).hasPrefix("We are on the task Drop **all** `rm -rf` %@ [x](y), in _api_."))
        #expect(bold(odd) == ["Drop **all** `rm -rf` %@ [x](y)", "_api_"])
    }
}
