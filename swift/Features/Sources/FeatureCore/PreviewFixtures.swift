import DesignSystem
import Foundation
import Kit
import SwiftProtobuf
import SwiftUI

/// PreviewFixtures builds the store, the settings and the navigation the previews of the screens
/// show, without any service.
@MainActor
public enum PreviewFixtures {
    /// machineID is the machine of the sessions of the previews.
    public nonisolated static let machineID = "mac"

    /// sessions are the sessions of the previews, as a service would describe them.
    public nonisolated static func sessions(now: Date = .now) -> [Hubloo_V1_Session] {
        [
            session("s1", "Auth en middleware", cwd: "/Users/maxime/dev/api", state: .working, minutesAgo: 2, now: now),
            session(
                "s2", "Pagination des users", cwd: "/Users/maxime/dev/api", state: .waiting, unread: true,
                minutesAgo: 14, now: now),
            session(
                "s3", "Section hero animée", cwd: "/Users/maxime/dev/landing", state: .done, minutesAgo: 60, now: now),
            session(
                "s4", "Retry avec backoff", cwd: "/Users/maxime/dev/scraper", state: .failed, minutesAgo: 180, now: now),
            session("s5", "Vérif disque et RAM", cwd: "", state: .done, minutesAgo: 300, now: now),
        ]
    }

    /// store is a store holding the sessions of the previews.
    public static func store() -> Store {
        Store(snapshot: StoreSnapshot(machines: [machineID: .init(sessions: sessions())]))
    }

    /// settingsModel is a settings model kept in memory, with the given profile.
    public static func settingsModel(firstName: String = "Maxime") -> SettingsModel {
        let model = SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore()))
        try? model.update {
            $0.profile.firstName = firstName
            $0.profile.onboarded = !firstName.isEmpty
        }
        return model
    }

    /// session is a session of the previews and the tests.
    public nonisolated static func session(
        _ id: String, _ title: String, cwd: String, state: Hubloo_V1_SessionState, unread: Bool = false,
        archived: Bool = false, minutesAgo: Double = 0, createdMinutesAgo: Double? = nil, now: Date = .now
    ) -> Hubloo_V1_Session {
        .with {
            $0.id = id
            $0.machineID = machineID
            $0.title = title
            $0.cwd = cwd
            $0.state = state
            $0.unread = unread
            $0.archived = archived
            $0.updateTime = Google_Protobuf_Timestamp(date: now.addingTimeInterval(-minutesAgo * 60))
            $0.createTime = Google_Protobuf_Timestamp(
                date: now.addingTimeInterval(-(createdMinutesAgo ?? minutesAgo) * 60))
        }
    }
}

extension View {
    /// previewEnvironment gives a preview the store, the settings and the navigation of the
    /// fixtures, in the given appearance on the background of the window.
    @MainActor
    public func previewEnvironment(
        _ scheme: ColorScheme, store: Store = PreviewFixtures.store(),
        settings: SettingsModel = PreviewFixtures.settingsModel(), navigation: Navigation = Navigation()
    ) -> some View {
        modifier(PreviewBackground())
            .environment(store)
            .environment(settings)
            .environment(navigation)
            .environment(\.colorScheme, scheme)
            .preferredColorScheme(scheme)
    }
}

private struct PreviewBackground: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.background(theme.background)
    }
}
