import AppKit
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `present` (`DeckCard`), mapped onto the design system: the slide the reader is on,
/// the buttons of its header stepping to the slide before or after and presenting the deck full
/// screen, in a window of its own. The slide shown is state of the chat. It hosts no view and sends
/// no answer.
extension CardRows {
    /// The key of the slide shown in the state of the element.
    static let deckSlideKey = "slide"

    /// The longest side the images of a presented deck are decoded at: the most an image of a card
    /// is decoded at, for a slide as large as a large display.
    static let deckPresentedPixels = RowImage.maximumPixelSize

    /// The deck card laid out at width, in the state the reader left it in.
    static func deck(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        // An image is drawn no wider than the card, at twice its points on a Retina screen.
        let pixels = Int(width * 2)
        guard let content = deckContent(entry.card, state: state, assets: context.assets, pixels: pixels) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        return ConversationLayouts.card(
            header: header(
                entry, default: .deck, tag: ConversationLayouts.deckTag(content, locale: locale),
                trailing: ConversationLayouts.deckButtons(content, locale: locale)),
            state: displayState(entry, locale: locale), isOpen: state.isOpen, isSending: state.isSending, buttons: [],
            actions: actionButtons(entry), width: width, locale: locale
        ) {
            ConversationLayouts.deckBody(content, width: $0, locale: locale, readingSize: context.readingSize)
        }
    }

    /// The slides of a deck as the design system draws them, on the slide the reader is on, their
    /// images decoded at most pixels on their long side; nil for a deck without slides, which draws
    /// its fallback.
    static func deckContent(
        _ card: Hubloo_V1_Card, state: CardRowState, assets: CardAssets, pixels: Int
    ) -> DeckCardContent? {
        let deck = card.deck
        guard !deck.slides.isEmpty else { return nil }
        let listed = Dictionary(card.assets.map { ($0.assetID, $0) }, uniquingKeysWith: { first, _ in first })
        let slides = deck.slides.map { slide in
            DeckCardContent.Slide(
                layout: deckLayout(slide.layout), markdown: slide.markdown,
                aside: slide.aside.isEmpty ? nil : slide.aside,
                figures: slide.figures.map { DeckCardContent.Figure(value: $0.value, label: $0.label) },
                picture: deckPicture(slide.imageAssetID, listed: listed, assets: assets, pixels: pixels),
                notes: slide.notes.isEmpty ? nil : slide.notes)
        }
        return DeckCardContent(slides: slides, shown: deckSlide(state))
    }

    /// The layout of a slide; a slide of content for none, or for a layout this app does not know,
    /// as a newer service may send.
    static func deckLayout(_ layout: Hubloo_V1_DeckLayout) -> DeckSlideLayout {
        switch layout {
        case .title: .title
        case .twoColumns: .twoColumns
        case .figures: .figures
        case .image: .image
        case .content, .unspecified, .UNRECOGNIZED: .content
        }
    }

    /// The image of a slide, the asset assetID of its card: its pixels once decoded, its shape from
    /// what the card says of it meanwhile, missing once it could not be fetched; nil for a slide
    /// without one.
    static func deckPicture(
        _ assetID: String, listed: [String: Hubloo_V1_CardAsset], assets: CardAssets, pixels: Int
    ) -> DeckCardContent.Picture? {
        guard !assetID.isEmpty else { return nil }
        let asset = listed[assetID]
        let aspect = asset.flatMap { $0.width > 0 && $0.height > 0 ? CGFloat($0.width) / CGFloat($0.height) : nil }
        return DeckCardContent.Picture(
            id: assetID, name: asset?.name ?? "", image: assets.image(assetID, maxPixelSize: pixels), aspect: aspect,
            isMissing: assets.failed.contains(assetID))
    }

    /// The slide the reader is on, the first until they step.
    static func deckSlide(_ state: CardRowState) -> Int {
        state.element[deckSlideKey].flatMap(Int.init) ?? 0
    }

    /// The view the deck card hosts in its slot: none.
    @MainActor
    static func deckView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the deck card sends: none.
    static func deckAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the deck card: steps to the slide before or after, which stops at either
    /// end, or to the slide the window presenting the deck shows, or presents the deck full screen
    /// from the slide shown.
    @MainActor
    static func performDeck(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        let last = max(entry.card.deck.slides.count - 1, 0)
        let shown = min(max(deckSlide(state), 0), last)
        let target: Int
        switch command {
        case DeckCommand.previous: target = shown - 1
        case DeckCommand.next: target = shown + 1
        case DeckCommand.present:
            await present(entry, from: shown, context: context)
            return false
        default:
            guard let index = DeckCommand.shown(by: command) else { return false }
            target = index
        }
        let next = min(max(target, 0), last)
        guard next != deckSlide(state) else { return false }
        state.element[deckSlideKey] = String(next)
        return true
    }

    /// Presents the deck of entry full screen from the slide shown, its images decoded for a large
    /// display off the main thread first; the window runs each slide it steps to on the card, through
    /// its context, so the card in the conversation shows the slide the window shows.
    @MainActor
    private static func present(_ entry: CardEntry, from shown: Int, context: CardContext) async {
        let card = entry.card
        let key = "\(entry.sessionID)/\(card.cardID)"
        // A deck presented already is brought forward, its images not decoded again.
        guard !DeckWindows.bringForward(key) else { return }
        let state = CardRowState(element: [deckSlideKey: String(shown)])
        let assets = context.assets
        let decoded = await Task.detached(priority: .userInitiated) {
            deckContent(card, state: state, assets: assets, pixels: deckPresentedPixels)
        }.value
        guard let content = decoded else { return }
        DeckWindows.present(
            content, title: card.title, key: key,
            show: { index in Task { await context.perform(DeckCommand.show(index)) } })
    }
}

/// DeckWindows holds the windows that present a deck, one per card: presenting a deck again brings
/// its window forward.
@MainActor
enum DeckWindows {
    private static var windows: [String: NSWindow] = [:]
    /// What lets go of each window as it closes.
    private static var observers: [String: NSObjectProtocol] = [:]

    /// Presents content full screen, in a window titled title, kept under key; show is told each
    /// slide the window steps to.
    static func present(
        _ content: DeckCardContent, title: String, key: String, show: @escaping (Int) -> Void
    ) {
        guard !bringForward(key) else { return }
        // The window takes the appearance of the window it is presented from, which follows the
        // theme of the settings.
        let appearance = NSApp.keyWindow?.effectiveAppearance ?? NSApp.effectiveAppearance
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Size.windowWidth, height: Size.windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window.title = title
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentView = NSHostingView(
            rootView: DeckPresenter(content, show: show, close: { [weak window] in window?.close() }).followingZoom())
        windows[key] = window
        let closing = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                windows[key] = nil
                observers.removeValue(forKey: key).map(NotificationCenter.default.removeObserver)
            }
        }
        observers[key] = closing
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
    }

    /// Brings forward the window kept under key, and returns whether there is one.
    static func bringForward(_ key: String) -> Bool {
        guard let window = windows[key] else { return false }
        window.makeKeyAndOrderFront(nil)
        return true
    }
}
