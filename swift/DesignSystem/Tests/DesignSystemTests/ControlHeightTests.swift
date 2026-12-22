import SwiftUI
import Testing

@testable import DesignSystem

/// The controls that stand one above the other in a column take the same height, at every zoom.
@MainActor @Suite struct ControlHeightTests {
    private func height(_ view: some View) -> CGFloat {
        NSHostingView(rootView: view.frame(width: Size.sidebar)).fittingSize.height
    }

    @Test(arguments: Zoom.levels)
    func theSwitcherInWordsIsAsTallAsTheOneInSymbols(zoom: Zoom) {
        Zoom.with(zoom) {
            let words = [MenuOption(0, title: "Chats"), MenuOption(1, title: "Tasks")]
            // The hosting view gives a whole number of points.
            let track = (Size.sidebarLine + 2 * (Spacing.xs + Spacing.inset)).rounded(.up)
            #expect(height(TextSwitcher(words, selection: .constant(0))) == track)
            #expect(height(ViewSwitcher(selection: .constant(.inProgress))) == track)
        }
    }

    @Test(arguments: Zoom.levels)
    func theLineBackIsAsTallAsTheLineThatAdds(zoom: Zoom) {
        Zoom.with(zoom) {
            #expect(height(SidebarBackButton("Share a ride") {}) == height(SidebarAddRow("New space") {}))
        }
    }
}
