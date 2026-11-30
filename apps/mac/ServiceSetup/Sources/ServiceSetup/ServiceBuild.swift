import Foundation
import Security

/// ServiceBuild names the build of the service an app embeds, as launchd sees it.
///
/// launchd pins the code of the service when the job is registered: an ad hoc signed service is
/// pinned by its code directory hash, and launchd refuses to start any other code at that path
/// until the job is registered again. So the build is told by the code directory hashes of the
/// signed helpers the app holds, not by the files they were built from.
public enum ServiceBuild {
    /// The build of the service embedded in the app at appPath: where the app lies, since the
    /// LaunchAgent starts the service from there, its version, and the code identity of each
    /// helper, read by identity. A helper without one is left out.
    public static func describe(
        appPath: String, version: String, helpers: [URL],
        identity: (URL) -> String? = CodeIdentity.of
    ) -> String {
        ([appPath, version] + helpers.compactMap(identity)).joined(separator: " ")
    }
}

/// CodeIdentity reads the identity of signed code.
public enum CodeIdentity {
    /// The code directory hash of the code at url, in hexadecimal, or nil when it is not signed
    /// code. Any change to the code, or to its signature, changes it.
    public static func of(_ url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            return nil
        }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &information) == errSecSuccess,
            let values = information as? [String: Any],
            let hash = values[kSecCodeInfoUnique as String] as? Data
        else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}
