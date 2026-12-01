import SwiftUI
import Testing

@testable import DesignSystem

@Suite struct ConfirmationTests {
    @Test func returnRunsADestructiveActionAndEscapeCancels() {
        let delete = Confirmation("Delete this session?", action: "Delete", isDestructive: true)
        #expect(delete.confirm.title == "Delete")
        #expect(delete.confirm.style == .prominentDestructive, "filled in red: Return presses it")
        #expect(delete.confirm.shortcut == .defaultAction, "Return confirms, though the action cannot be undone")
        #expect(delete.cancel?.style == .secondary)
        #expect(delete.cancel?.shortcut == .cancelAction)
    }

    @Test func returnRunsAnActionThatCanBeUndone() {
        let push = Confirmation("Push the branch?", action: "Push")
        #expect(push.confirm.style == .prominent, "filled with the accent: Return presses it")
        #expect(push.confirm.shortcut == .defaultAction)
        #expect(push.cancel?.shortcut == .cancelAction)
    }

    @Test func anAlertHasItsActionAlone() {
        let alert = Confirmation.alert("The service refused the action")
        #expect(alert.title == "The service refused the action")
        #expect(alert.message == nil)
        #expect(alert.confirm.style == .prominent)
        #expect(alert.confirm.shortcut == .defaultAction)
        #expect(alert.cancel == nil, "nothing to decline: Escape dismisses it")
    }
}
