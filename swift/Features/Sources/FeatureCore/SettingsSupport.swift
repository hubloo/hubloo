import DesignSystem
import Foundation
import Kit
import SwiftUI

extension MascotStyle {
    /// MascotStyle(profile:) is the avatar a profile names; a name the design system does not know
    /// keeps the value of the standard avatar.
    public init(profile: Profile) {
        self.init(
            mascot: Mascot(rawValue: profile.mascotID) ?? MascotStyle.standard.mascot,
            background: MascotBackground(rawValue: profile.backgroundColorID) ?? MascotStyle.standard.background,
            color: MascotColor(rawValue: profile.mascotColorID) ?? MascotStyle.standard.color)
    }
}

extension Appearance {
    /// animates tells whether the screens move: only while the Animations setting is on and the Mac
    /// does not ask to reduce the motion.
    public func animates(reduceMotion: Bool) -> Bool {
        animations && !reduceMotion
    }
}

extension View {
    /// animationsFollowing stops every animation of the view, the explicit withAnimation of a view
    /// too, and the turn of its spinners, while appearance and the Mac say the screens do not move.
    /// The window applies it at its root; a view hosted apart, such as a row of a TableList, applies
    /// it again.
    public func animationsFollowing(_ appearance: Appearance) -> some View {
        modifier(AnimationGate(appearance: appearance))
    }
}

extension View {
    /// animationsFollowing applies the animation setting of settings as it changes: a view hosted
    /// apart, such as a row of a TableList, reads it in its own body rather than take the value of
    /// the view that made it.
    public func animationsFollowing(_ settings: SettingsModel) -> some View {
        modifier(SettingsAnimationGate(settings: settings))
    }
}

private struct SettingsAnimationGate: ViewModifier {
    let settings: SettingsModel

    func body(content: Content) -> some View {
        content.animationsFollowing(settings.settings.appearance)
    }
}

private struct AnimationGate: ViewModifier {
    let appearance: Appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let animates = appearance.animates(reduceMotion: reduceMotion)
        content
            .environment(\.animatesMotion, appearance.animations)
            .transaction { transaction in
                if !animates {
                    transaction.disablesAnimations = true
                    transaction.animation = nil
                }
            }
    }
}

extension Profile {
    /// avatar is the avatar of the profile; setting it stores the names of its parts.
    public var avatar: MascotStyle {
        get { MascotStyle(profile: self) }
        set {
            mascotID = newValue.mascot.rawValue
            backgroundColorID = newValue.background.rawValue
            mascotColorID = newValue.color.rawValue
        }
    }
}

extension SettingsModel {
    /// recordRelaunch records that the app relaunched the imported session sessionID at now, which
    /// places it on top of En cours for good. A relaunch already recorded is kept.
    public func recordRelaunch(of sessionID: String, at now: Date = .now) {
        guard settings.order.relaunches[sessionID] == nil else { return }
        try? update { $0.order.relaunches[sessionID] = now }
    }

    /// binding reads the setting at keyPath and writes a change through update(_:). A change the
    /// store refuses leaves the setting as it was.
    public func binding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { value in try? self.update { $0[keyPath: keyPath] = value } })
    }
}

extension Kit.Effort {
    /// title is the label of the effort.
    public var title: String {
        switch self {
        case .low: String(localized: "Low", bundle: #bundle)
        case .medium: String(localized: "Medium", bundle: #bundle)
        case .high: String(localized: "High", bundle: #bundle)
        case .xhigh: String(localized: "Extra high", bundle: #bundle)
        case .max: String(localized: "Max", bundle: #bundle)
        }
    }
}

extension Kit.PermissionMode {
    /// title is the label of the mode.
    public var title: String {
        switch self {
        case .auto: "Auto"
        case .plan: "Plan"
        case .acceptEdits: String(localized: "Accept edits", bundle: #bundle)
        case .default: String(localized: "Ask", bundle: #bundle)
        case .bypassPermissions: String(localized: "Bypass Permissions", bundle: #bundle)
        }
    }

    /// menuOrder is the order of the menu of the modes: Auto, the default, first.
    public static let menuOrder: [Kit.PermissionMode] = [.auto, .plan, .acceptEdits, .default, .bypassPermissions]
}

/// SettingChoices are the choices of the settings of a session the machines do not list: the
/// models while none answered, and the permission modes.
public enum SettingChoices {
    /// models are the models offered while no machine lists its own, by family from the most
    /// capable, the newest version first.
    public static let models: [ModelChoice] = [
        ("claude-fable-5", "Fable", "5"), ("claude-opus-5-5", "Opus", "5.5"), ("claude-opus-5", "Opus", "5"),
        ("claude-sonnet-5-5", "Sonnet", "5.5"), ("claude-sonnet-5", "Sonnet", "5"),
        ("claude-haiku-5-5", "Haiku", "5.5"),
    ].enumerated().map { index, model in
        ModelChoice(id: model.0, provider: ModelNaming.anthropic, family: model.1, version: model.2, order: index)
    }

    /// models(served:) are the models a picker offers: those the machine served, else the list of
    /// the app.
    public static func models(served: [ModelChoice]) -> [ModelChoice] {
        served.isEmpty ? models : served
    }

    /// modeOptions are the entries of the menu of the permission mode.
    public static var modeOptions: [MenuOption<String>] {
        Kit.PermissionMode.menuOrder.map { MenuOption($0.rawValue, title: $0.title) }
    }
}
