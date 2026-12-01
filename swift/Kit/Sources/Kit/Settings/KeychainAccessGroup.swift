import Foundation

/// KeychainAccessGroup names the keychain group the apps of Hubloo share, `<team>.com.hubloo`: the
/// group the entitlement `keychain-access-groups` of a build signed by a team grants. The build
/// writes its team into the Info.plist from the build setting `DEVELOPMENT_TEAM`; an ad hoc build
/// has none, holds no such entitlement, and its keychain items take no group.
public enum KeychainAccessGroup {
    /// infoKey is the key of the Info.plist that holds the team.
    public static let infoKey = "HublooTeamIdentifier"
    /// suffix is the name of the group after the team prefix.
    public static let suffix = "com.hubloo"

    /// shared is the group of the team of info, nil when the build was signed by no team: an unset
    /// build setting expands to an empty string, and a value Xcode left unexpanded is no team either.
    public static func shared(in info: [String: Any]?) -> String? {
        guard let value = info?[infoKey] as? String else { return nil }
        let team = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !team.isEmpty, !team.contains("$(") else { return nil }
        return "\(team).\(suffix)"
    }
}
