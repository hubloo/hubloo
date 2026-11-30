import Foundation

/// GitHubAppConfiguration reads the client id of the GitHub App of Hubloo, which the build writes
/// into the Info.plist of the app from the build setting `HUBLOO_GITHUB_CLIENT_ID`.
public enum GitHubAppConfiguration {
    /// infoKey is the key of the Info.plist that holds the client id.
    public static let infoKey = "HublooGitHubClientID"

    /// clientID is the client id of info, nil when the build set none: an unset build setting
    /// expands to an empty string, and a value Xcode left unexpanded is no client id either.
    public static func clientID(in info: [String: Any]?) -> String? {
        guard let value = info?[infoKey] as? String else { return nil }
        let clientID = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty, !clientID.contains("$(") else { return nil }
        return clientID
    }
}
