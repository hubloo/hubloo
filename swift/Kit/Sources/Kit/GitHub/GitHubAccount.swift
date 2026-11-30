import Foundation

/// GitHubAccount is the GitHub user the app is connected as.
public struct GitHubAccount: Sendable, Equatable, Codable {
    /// The handle of the user, as in github.com/<login>.
    public let login: String
    /// The picture of the user, when GitHub gives one.
    public let avatarURL: URL?

    /// Creates the account of login, with its picture at avatarURL.
    public init(login: String, avatarURL: URL?) {
        self.login = login
        self.avatarURL = avatarURL
    }
}
