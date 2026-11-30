import Foundation

/// The calls of the HistoryService of a machine: how the conversations its executors kept outside
/// the service are imported, for the user who asks.
extension ServiceClient {
    /// importSettings returns how the history of the machine is imported.
    public func importSettings() async throws -> Hubloo_V1_ImportSettings {
        let response: Hubloo_V1_GetImportSettingsResponse = try await get("/v1/history/settings")
        return response.settings
    }

    /// updateImportSettings changes what is given and returns the settings that result. Asking for
    /// the existing conversations starts their import in the background, and no longer asking for
    /// them stops it. Sending the same change again leaves the same settings.
    public func updateImportSettings(importExisting: Bool? = nil, autoImport: Bool? = nil) async throws
        -> Hubloo_V1_ImportSettings
    {
        var request = Hubloo_V1_UpdateImportSettingsRequest()
        if let importExisting { request.importExisting = importExisting }
        if let autoImport { request.autoImport = autoImport }
        let response: Hubloo_V1_UpdateImportSettingsResponse = try await call(
            "PATCH", "/v1/history/settings", body: request)
        return response.settings
    }

    /// importProgress returns how far the running import of the existing conversations went, else
    /// the last one since the service started; nil when none ran.
    public func importProgress() async throws -> Hubloo_V1_ImportProgress? {
        let response: Hubloo_V1_GetImportProgressResponse = try await get("/v1/history/progress")
        return response.hasProgress ? response.progress : nil
    }
}
