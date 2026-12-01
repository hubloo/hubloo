#if canImport(AppKit)
    import AppKit
    import SwiftUI
    import Testing

    @testable import DesignSystem

    /// The text of the composer while SwiftUI disables it: it takes no edits, as the field of a new
    /// session while its message is on its way.
    @MainActor
    @Suite struct ComposerInputDisabledTests {
        @Test func aDisabledFieldRefusesTypedAndPastedText() throws {
            let hosted = HostedInput()
            defer { hosted.pasteboard.releaseGlobally() }
            let textView = try #require(hosted.textView)
            #expect(!textView.isEditable)

            textView.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
            textView.paste(nil)
            textView.pasteAsPlainText(nil)
            textView.pasteAsRichText(nil)
            #expect(textView.string.isEmpty)
            #expect(hosted.text.isEmpty)
            #expect(hosted.offers == 0, "the owner is offered neither a text nor an image")

            hosted.isDisabled = false
            #expect(textView.isEditable)
            textView.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(hosted.text == "typed", "enabled again, the field takes the keys")
        }

        /// A field disabled by SwiftUI, hosted in a window off every screen, never ordered in, with
        /// an owner that would take every paste and a pasteboard holding a text and an image.
        @MainActor
        final class HostedInput {
            let window = NSWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 100), styleMask: [.borderless],
                backing: .buffered, defer: false)
            let host = NSHostingView(rootView: AnyView(EmptyView()))
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.hubloo.tests.\(UUID().uuidString)"))
            /// The text of the binding.
            var text = ""
            /// The texts and images the owner was offered.
            var offers = 0
            var isDisabled = true {
                didSet { show() }
            }

            init() {
                window.isReleasedWhenClosed = false
                window.contentView = host
                pasteboard.clearContents()
                pasteboard.setString("un long texte", forType: .string)
                pasteboard.setData(Data([0x89, 0x50]), forType: .png)
                show()
                textView?.pasteboard = pasteboard
            }

            /// The text view of the field.
            var textView: InputTextView? {
                func find(_ view: NSView) -> InputTextView? {
                    view as? InputTextView ?? view.subviews.lazy.compactMap(find).first
                }
                return find(host)
            }

            /// Hosts the field, disabled or not, and lets the host apply it.
            private func show() {
                let take: @MainActor (NSPasteboard) -> Bool = { [unowned self] _ in
                    offers += 1
                    return true
                }
                host.rootView = AnyView(
                    ComposerInput(
                        "", text: Binding(get: { [unowned self] in text }, set: { [unowned self] in text = $0 }),
                        isFocused: .constant(false),
                        onPaste: { [unowned self] _ in
                            offers += 1
                            return true
                        }, images: ComposerImages(holds: { _ in true }, paste: take, drop: take)
                    )
                    .frame(width: 300)
                    .disabled(isDisabled))
                for _ in 0..<5 {
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: .now.addingTimeInterval(0.01))
                }
            }
        }
    }
#endif
