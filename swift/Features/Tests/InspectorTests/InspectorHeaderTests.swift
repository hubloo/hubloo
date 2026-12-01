import AppKit
import DesignSystem
import FeatureCore
import SwiftUI
import Testing

@testable import Inspector

/// InspectorHeaderTests lay the inspector of a session out off screen, as the window lays it from its
/// top.
@MainActor @Suite struct InspectorHeaderTests {
    @Test func sessionIsAStepUnderTheNameOfTheAppAndCentredInTheHeaderRow() throws {
        let title = try #require(Self.marks()[.inspectorTitle])
        #expect(abs(title.midY - Size.titleBar / 2) <= 0.5, "Session \(title)")
        #expect(title.height >= TextStyle.sectionTitle.size, "Session \(title)")
        #expect(title.height < TextStyle.title.size, "Session \(title)")
    }

    @Test func sessionStandsOnTheEdgeOfTheBlocks() throws {
        let title = try #require(Self.marks()[.inspectorTitle])
        #expect(title.minX == Spacing.m)
    }

    /// marks lays the inspector of the first session of the fixtures out at the width of the
    /// inspector and returns the frames of its marks.
    private static func marks() throws -> [LayoutMark: CGRect] {
        let store = PreviewFixtures.store()
        let id = "s1"
        let probe = MarkProbe()
        let root = InspectorScreen(sessionID: id, store: store)
            .frame(width: Size.inspector, height: Size.windowHeight)
            .overlayPreferenceValue(LayoutMarks.self) { anchors in
                Color.clear.onGeometryChange(for: [LayoutMark: CGRect].self) { proxy in
                    anchors.mapValues { proxy[$0] }
                } action: {
                    probe.marks = $0
                }
            }
            .previewEnvironment(.light, store: store)
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(x: 0, y: 0, width: Size.inspector, height: Size.windowHeight)
        for _ in 0..<50 where probe.marks.isEmpty {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now.addingTimeInterval(0.01))
        }
        return probe.marks
    }
}

@MainActor private final class MarkProbe {
    var marks: [LayoutMark: CGRect] = [:]
}
