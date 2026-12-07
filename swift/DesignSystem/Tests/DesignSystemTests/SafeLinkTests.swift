import AppKit
import Testing

@testable import DesignSystem

/// The links a row opens: whatever drew the text, a click, the pointer and VoiceOver open only the
/// addresses a link of the agent may open.
@Suite struct SafeLinkTests {
    private let width: CGFloat = 600

    @MainActor
    @Test func aDrawnTextOpensOnlyTheLinksAMessageWouldOpen() throws {
        let page = try #require(URL(string: "https://example.com"))
        let mail = try #require(URL(string: "mailto:team@example.com"))
        let links: [(label: String, value: Any)] = [
            ("shell", try #require(URL(string: "javascript:alert(1)"))),
            ("written", "javascript:alert(2)"),
            ("file", try #require(URL(string: "file:///etc/passwd"))),
            ("page", page),
            ("mail", mail),
        ]
        let text = NSMutableAttributedString()
        for (index, link) in links.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: " ")) }
            text.append(NSAttributedString(string: link.label, attributes: [.link: link.value]))
        }
        let block = TextBlock(text, width: width)
        let layout = RowLayout(
            width: width, height: block.size.height, items: [.text(block, origin: .zero, clip: nil)])
        let canvas = RowCanvas(frame: CGRect(x: 0, y: 0, width: width, height: layout.height))
        canvas.rowLayout = layout

        var opened: [String: URL] = [:]
        for link in links {
            let range = (text.string as NSString).range(of: link.label)
            let frame = try #require(block.rects(for: range).first)
            let point = CGPoint(x: frame.midX, y: frame.midY)
            #expect(canvas.link(at: point) == block.link(at: point), "\(link.label)")
            opened[link.label] = block.link(at: point)
        }

        #expect(opened == ["page": page, "mail": mail], "javascript: and file: open nothing")
        let spoken = canvas.accessibilityChildren()?.compactMap { $0 as? RowAccessibilityLink } ?? []
        #expect(spoken.map(\.url) == [page, mail], "VoiceOver offers no link that opens nothing")
    }
}
