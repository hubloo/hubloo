import Foundation

/// RegistrationRecord remembers, for each job the app declared, the build it last registered.
public protocol RegistrationRecord {
    /// The build last registered for the job of label, if any.
    func registeredBuild(of label: String) -> String?
    /// Records build as the one registered for the job of label.
    func record(_ build: String, for label: String)
}

/// UserDefaultsRegistrationRecord keeps the registrations in the defaults of the app.
public struct UserDefaultsRegistrationRecord: RegistrationRecord {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func registeredBuild(of label: String) -> String? {
        defaults.string(forKey: key(label))
    }

    public func record(_ build: String, for label: String) {
        defaults.set(build, forKey: key(label))
    }

    private func key(_ label: String) -> String {
        "registeredBuild.\(label)"
    }
}
