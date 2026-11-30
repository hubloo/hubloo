import AppKit
import SwiftUI
import Testing

@testable import FeatureCore

@MainActor
@Suite struct WindowFrameTests {
    private func host(content width: CGFloat) -> NSHostingView<some View> {
        NSHostingView(
            rootView: WindowFrame(minWidth: 900, minHeight: 520) {
                Text("contenu").frame(minWidth: width)
            })
    }

    @Test func givesTheWindowItsMinimumWhateverTheContent() {
        #expect(host(content: 10).fittingSize == CGSize(width: 900, height: 520))
        #expect(host(content: 2_000).fittingSize == CGSize(width: 900, height: 520))
    }
}
