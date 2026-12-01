import Observation
import SwiftUI
import Synchronization

/// Zoom is the scale of the whole interface, one of a few levels the reader steps through with ⌘+
/// and ⌘-. Every token of the design system reads it: the text styles, the icons, the spacings, the
/// radii and the sizes of the controls, so a view built from the tokens follows it with no code of
/// its own. The measures of the windows themselves (`Size.windowWidth`, the columns, the header row
/// AppKit draws) stay as they are.
public struct Zoom: Hashable, Comparable, Sendable {
    /// percent is the scale, as a share of the sizes the tokens are written at.
    public let percent: Int

    /// levels are the scales the reader steps through, the smallest first.
    public static let levels = [85, 90, 100, 110, 120, 135, 150].map(Zoom.init(exactly:))

    /// actualSize is the scale the tokens are written at.
    public static let actualSize = Zoom(exactly: 100)

    fileprivate init(exactly percent: Int) {
        self.percent = percent
    }

    /// Zoom is the level nearest to percent, the smaller of two as near, within the smallest and
    /// the largest: a value kept by hand never sets a scale the app does not offer.
    public init(percent: Int) {
        self = Self.levels.min { abs($0.percent - percent) < abs($1.percent - percent) } ?? .actualSize
    }

    /// factor is the scale as a multiplier.
    public var factor: CGFloat {
        CGFloat(percent) / 100
    }

    /// larger is the level after this one, nil at the largest.
    public var larger: Zoom? {
        Self.levels.first { $0 > self }
    }

    /// smaller is the level before this one, nil at the smallest.
    public var smaller: Zoom? {
        Self.levels.last { $0 < self }
    }

    public static func < (lhs: Zoom, rhs: Zoom) -> Bool {
        lhs.percent < rhs.percent
    }

    /// points scales a measure written at the actual size, rounded to the half point a Retina
    /// display draws sharp: a hairline stays a line, a gap never blurs.
    public func points(_ base: CGFloat) -> CGFloat {
        percent == 100 ? base : (base * factor * 2).rounded() / 2
    }

    /// textPoints scales the size of a text or a symbol written at the actual size, rounded to a
    /// whole point, as the text styles are.
    public func textPoints(_ base: CGFloat) -> CGFloat {
        percent == 100 ? base : (base * factor).rounded()
    }

    /// controlSize is the size of the controls of the system at this scale, such as a switch: the
    /// small size the design system draws them at, a step down or up as the scale goes.
    public var controlSize: ControlSize {
        switch percent {
        case ..<90: .mini
        case ..<120: .small
        default: .regular
        }
    }
}

extension Zoom {
    /// current is the zoom the tokens read: the one `with` binds to the code running, else the
    /// zoom of the app. A view that reads a token in its body is drawn again when the zoom of the app
    /// changes, as for any observable value it reads.
    public static var current: Zoom {
        let app = ZoomStore.shared.zoom
        return scoped ?? app
    }

    /// apply sets the zoom of the app: every view that reads a token is drawn again at the new
    /// scale.
    @MainActor
    public static func apply(_ zoom: Zoom) {
        guard ZoomStore.shared.zoom != zoom else { return }
        ZoomStore.shared.zoom = zoom
    }

    /// with runs body with the tokens at zoom, whatever the zoom of the app, on the thread that calls
    /// it: the conversation lays its rows out away from the main thread at the zoom it holds, and a
    /// test reads the tokens at a scale without changing the app's.
    public static func with<Result>(_ zoom: Zoom, _ body: () throws -> Result) rethrows -> Result {
        try $scoped.withValue(zoom, operation: body)
    }

    @TaskLocal private static var scoped: Zoom?
}

/// ZoomStore holds the zoom of the app for every thread: the views read it on the main thread, the
/// layouts of the conversation away from it, at no more than the cost of an atomic load.
private final class ZoomStore: Observable, Sendable {
    static let shared = ZoomStore()

    private let registrar = ObservationRegistrar()
    private let percent = Atomic<Int>(Zoom.actualSize.percent)

    var zoom: Zoom {
        get {
            registrar.access(self, keyPath: \.zoom)
            return Zoom(exactly: percent.load(ordering: .relaxed))
        }
        set {
            registrar.withMutation(of: self, keyPath: \.zoom) {
                percent.store(newValue.percent, ordering: .relaxed)
            }
        }
    }
}

extension EnvironmentValues {
    /// zoom is the zoom of the app, which the views of AppKit inside SwiftUI read to lay out again
    /// when it changes: they draw outside of the bodies that follow it on their own.
    @Entry public var zoom: Zoom = .actualSize
}

extension View {
    /// followingZoom puts the zoom of the app in the environment of the view, for the views of AppKit
    /// inside it. The root of each window carries it.
    public func followingZoom() -> some View {
        modifier(ZoomEnvironment())
    }
}

private struct ZoomEnvironment: ViewModifier {
    func body(content: Content) -> some View {
        content.environment(\.zoom, Zoom.current)
    }
}
