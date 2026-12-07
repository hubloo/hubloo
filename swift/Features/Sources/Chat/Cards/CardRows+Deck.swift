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

    /// The slides of a deck as the design system draws them, on the slide the reader is on; nil for
    /// a deck without slides, which draws its fallback. The images of the slide shown and of the
    /// slides on either side of it are decoded at most pixels on their long side, so a step shows
    /// its image at once; the others keep their shape alone, as do all of them for no pixels.
    static func deckContent(
        _ card: Hubloo_V1_Card, state: CardRowState, assets: CardAssets, pixels: Int?
    ) -> DeckCardContent? {
        let deck = card.deck
        guard !deck.slides.isEmpty else { return nil }
        let shown = min(max(deckSlide(state), 0), deck.slides.count - 1)
        let decoded = pixels == nil ? [] : Set(DeckPresentedImages.kept(around: shown, count: deck.slides.count))
        let listed = Dictionary(card.assets.map { ($0.assetID, $0) }, uniquingKeysWith: { first, _ in first })
        let slides = deck.slides.enumerated().map { index, slide in
            DeckCardContent.Slide(
                layout: deckLayout(slide.layout), markdown: slide.markdown,
                aside: slide.aside.isEmpty ? nil : slide.aside,
                figures: slide.figures.map { DeckCardContent.Figure(value: $0.value, label: $0.label) },
                picture: deckPicture(
                    slide.imageAssetID, listed: listed, assets: assets,
                    pixels: decoded.contains(index) ? pixels : nil),
                notes: slide.notes.isEmpty ? nil : slide.notes)
        }
        return DeckCardContent(slides: slides, shown: shown)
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

    /// The image of a slide, the asset assetID of its card: its pixels once decoded at most pixels,
    /// its shape from what the card says of it meanwhile or for no pixels, missing once it could not
    /// be fetched; nil for a slide without one.
    static func deckPicture(
        _ assetID: String, listed: [String: Hubloo_V1_CardAsset], assets: CardAssets, pixels: Int?
    ) -> DeckCardContent.Picture? {
        guard !assetID.isEmpty else { return nil }
        let asset = listed[assetID]
        let aspect = asset.flatMap { $0.width > 0 && $0.height > 0 ? CGFloat($0.width) / CGFloat($0.height) : nil }
        return DeckCardContent.Picture(
            id: assetID, name: asset?.name ?? "", image: pixels.flatMap { assets.image(assetID, maxPixelSize: $0) },
            aspect: aspect, isMissing: assets.failed.contains(assetID) || assets.undecodable.contains(assetID))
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

    /// Presents the deck of entry full screen from the slide shown, once the images of that slide
    /// and of its neighbours are decoded for the screen of the window it is presented from; the
    /// window runs each slide it steps to on the card, through its context, so the card in the
    /// conversation shows the slide the window shows.
    @MainActor
    private static func present(_ entry: CardEntry, from shown: Int, context: CardContext) async {
        let card = entry.card
        let key = "\(entry.sessionID)/\(card.cardID)"
        // A deck presented already is brought forward, its images not decoded again.
        guard !DeckWindows.bringForward(key) else { return }
        let pixels = DeckPresentedImages.pixels(of: NSApp.keyWindow?.screen ?? NSScreen.main)
        guard let images = deckPresentation(card, from: shown, assets: context.assets, pixels: pixels) else { return }
        images.show(shown)
        await images.decoded()
        DeckWindows.present(
            images, title: card.title, key: key,
            show: { index in Task { await context.perform(DeckCommand.show(index)) } })
    }

    /// The images of the deck of card a window presents from the slide shown, decoded from assets at
    /// most pixels on their long edge, away from the main thread, as the window steps; nil for a
    /// deck without slides.
    @MainActor
    static func deckPresentation(
        _ card: Hubloo_V1_Card, from shown: Int, assets: CardAssets, pixels: Int
    ) -> DeckPresentedImages? {
        let state = CardRowState(element: [deckSlideKey: String(shown)])
        guard let content = deckContent(card, state: state, assets: assets, pixels: nil) else { return nil }
        return DeckPresentedImages(content, pixels: pixels) { assetID, pixels in
            assets.image(assetID, maxPixelSize: pixels)
        }
    }
}

/// DeckWindows holds the windows that present a deck, one per card: presenting a deck again brings
/// its window forward.
@MainActor
enum DeckWindows {
    private static var windows: [String: NSWindow] = [:]
    /// What lets go of each window as it closes, and has its images follow the screen it moves to.
    private static var observers: [String: [NSObjectProtocol]] = [:]

    /// Presents the deck of images full screen, in a window titled title, kept under key; show is
    /// told each slide the window steps to.
    static func present(
        _ images: DeckPresentedImages, title: String, key: String, show: @escaping (Int) -> Void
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
            rootView: DeckPresenter(images, show: show, close: { [weak window] in window?.close() }).followingZoom())
        windows[key] = window
        let center = NotificationCenter.default
        let closing = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                windows[key] = nil
                for observer in observers.removeValue(forKey: key) ?? [] { center.removeObserver(observer) }
            }
        }
        // A screen of another size or scale decodes the images held again, at its size.
        let screens = [NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification].map {
            center.addObserver(forName: $0, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let screen = window?.screen else { return }
                    images.decode(at: DeckPresentedImages.pixels(of: screen))
                }
            }
        }
        observers[key] = [closing] + screens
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
