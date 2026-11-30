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
    /// provider and its families. The models the machine served come in its order, an alias standing
    /// for current checked as current; without them, the list of the app. A model neither knows,
    /// chosen elsewhere, is kept.
    public static func modelOptions(
        keeping current: String = machineDefault, served: [FeatureCore.ModelChoice] = []
    ) -> [MenuOption<String>] {
        var options = [MenuOption(machineDefault, title: machineDefaultTitle)]
        guard !served.isEmpty else {
            if current != machineDefault, !models.contains(where: { $0.id == current }) {
                options.append(MenuOption(current, title: current))
            }
            return options + models.map { MenuOption($0.id, title: $0.title, section: $0.provider, group: $0.family) }
        }
        if current != machineDefault, !served.contains(where: { $0.matches(current) }) {
            options.append(MenuOption(current, title: current))
        }
        let checksAlias = current != machineDefault && !served.contains { $0.id == current }
        return options
            + ModelNaming.ordered(served).map { model in
                let id = checksAlias && model.matches(current) ? current : model.id
                return MenuOption(id, title: model.title, section: model.provider, group: model.family)
            }
    }

    /// modelTitle is the label of the model id.
    public static func modelTitle(_ id: String) -> String {
        guard id != machineDefault else { return machineDefaultTitle }
        return models.first { $0.id == id }?.title ?? id
    }

    /// effortOptions are the entries of the menu of the effort, the default of the machine first.
    public static var effortOptions: [MenuOption<String>] {
        [MenuOption(machineDefault, title: machineDefaultTitle)]
            + Kit.Effort.allCases.map { MenuOption($0.rawValue, title: $0.title) }
    }

    /// modeOptions are the entries of the menu of the permission mode.
    public static var modeOptions: [MenuOption<String>] {
        Kit.PermissionMode.menuOrder.map { MenuOption($0.rawValue, title: $0.title) }
    }
}
