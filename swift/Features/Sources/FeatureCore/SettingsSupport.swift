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
    /// title is the label of the effort, as the agent names it.
    public var title: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "XHigh"
        case .max: "Max"
        }
    }
}

extension Kit.PermissionMode {
    /// title is the label of the mode.
    public var title: String {
        switch self {
        case .auto: "Auto"
        case .plan: "Plan"
        case .acceptEdits: "Accepter les modifs"
        case .default: "Demander"
        case .bypassPermissions: "Bypass permissions"
        }
    }

    /// menuOrder is the order of the menu of the modes: Auto, the default, first.
    public static let menuOrder: [Kit.PermissionMode] = [.auto, .plan, .acceptEdits, .default, .bypassPermissions]
}

/// SettingChoices are the options of the menus of the model, the effort and the mode, for the
/// setting chips of a new session and the popups of the settings.
public enum SettingChoices {
    /// machineDefault is the id of the option that leaves a setting to the machine.
    public static let machineDefault = ""
    /// machineDefaultTitle is the label of that option.
    public static let machineDefaultTitle = "Par défaut"

    /// ModelChoice is a model the menu offers.
    public struct ModelChoice: Sendable, Equatable {
        /// id is what the service expects.
        public let id: String
        /// provider, family and version place the model in the menu.
        public let provider: String
        public let family: String
        public let version: String

        /// title is the label of the model: "Opus 5.5".
        public var title: String { "\(family) \(version)" }
    }

    /// models are the models offered while the services do not list theirs, grouped by provider and
    /// family, the most capable family first and the newest version first.
    public static let models: [ModelChoice] = [
        ModelChoice(id: "claude-fable-5", provider: "Claude", family: "Fable", version: "5"),
        ModelChoice(id: "claude-opus-5-5", provider: "Claude", family: "Opus", version: "5.5"),
        ModelChoice(id: "claude-opus-5", provider: "Claude", family: "Opus", version: "5"),
        ModelChoice(id: "claude-sonnet-5-5", provider: "Claude", family: "Sonnet", version: "5.5"),
        ModelChoice(id: "claude-sonnet-5", provider: "Claude", family: "Sonnet", version: "5"),
        ModelChoice(id: "claude-haiku-5-5", provider: "Claude", family: "Haiku", version: "5.5"),
    ]

    /// modelOptions are the entries of the menu of the model: the default of the machine, then each
    /// provider and its families. The models the machine served come in its order; without them,
    /// the list of the app. The current model is always among them, by the name it is known by.
    public static func modelOptions(
        keeping current: String = machineDefault, served: [FeatureCore.ModelChoice] = []
    ) -> [MenuOption<String>] {
        [MenuOption(machineDefault, title: machineDefaultTitle)]
            + ModelMenu.options(served.isEmpty ? appModels : served, current: current)
    }

    /// appModels are the models of the app, in the order of its list.
    static var appModels: [FeatureCore.ModelChoice] {
        models.enumerated().map { index, model in
            FeatureCore.ModelChoice(
                id: model.id, provider: model.provider, family: model.family, version: model.version, order: index)
        }
    }

    /// modelTitle is the label of the model id.
    public static func modelTitle(_ id: String) -> String {
        guard id != machineDefault else { return machineDefaultTitle }
        return models.first { $0.id == id }?.title ?? ModelNaming.choice(for: id).title
    }

    /// effortOptions are the entries of the menu of the effort, the default of the machine first.
    public static var effortOptions: [MenuOption<String>] {
        effortOptions(current: machineDefault)
    }

    /// effortOptions are the entries of the menu of the effort for the model model: the default of
    /// the machine, then the efforts the model takes as served says, and current; every effort
    /// while served does not say.
    public static func effortOptions(
        current: String, model: String = machineDefault, served: [FeatureCore.ModelChoice] = []
    ) -> [MenuOption<String>] {
        let levels = model == machineDefault ? nil : ModelMenu.efforts(of: model, in: served)
        return [MenuOption(machineDefault, title: machineDefaultTitle)]
            + ModelMenu.offered(levels: levels, current: current).map { MenuOption($0.rawValue, title: $0.title) }
    }

    /// modeOptions are the entries of the menu of the permission mode.
    public static var modeOptions: [MenuOption<String>] {
        Kit.PermissionMode.menuOrder.map { MenuOption($0.rawValue, title: $0.title) }
    }
}
