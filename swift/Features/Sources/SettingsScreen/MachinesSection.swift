import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// MachineRow is a machine the settings list: one the user added, one that is connected, or both.
public struct MachineRow: Identifiable, Equatable, Sendable {
    /// id is the identifier the machine gives itself.
    public let id: String
    /// name is the name of the machine.
    public let name: String
    /// entry is the machine as the settings hold it, nil for a connected machine not added yet.
    public let entry: MachineEntry?
    /// isCompatible tells whether the service speaks a version of the API the app knows; a machine
    /// never connected counts as compatible, since nothing says otherwise.
    public let isCompatible: Bool
}

/// MachineList merges the machines of the settings with those the store is connected to.
public enum MachineList {
    /// apiVersion is the version of the API the app speaks.
    public static let apiVersion = "v1"

    /// rows lists the machines of entries in their order, then the connected machines they lack, by
    /// name.
    public static func rows(entries: [MachineEntry], info: [String: Hubloo_V1_Machine]) -> [MachineRow] {
        let added = entries.map { entry in
            MachineRow(
                id: entry.id, name: info[entry.id]?.name ?? entry.name, entry: entry,
                isCompatible: info[entry.id].map(isCompatible) ?? true)
        }
        let known = Set(entries.map(\.id))
        let connected = info.values
            .filter { !known.contains($0.id) }
            .sorted { $0.name != $1.name ? $0.name < $1.name : $0.id < $1.id }
            .map { MachineRow(id: $0.id, name: $0.name, entry: nil, isCompatible: isCompatible($0)) }
        return added + connected
    }

    /// missingEntries are the entries of the connected machines the settings lack, reached through
    /// the socket of this Mac, the only machine the app can add.
    public static func missingEntries(entries: [MachineEntry], info: [String: Hubloo_V1_Machine], socketPath: String)
        -> [MachineEntry]
    {
        rows(entries: entries, info: info)
            .filter { $0.entry == nil }
            .map { MachineEntry(id: $0.id, name: $0.name, transport: .localSocket(path: socketPath)) }
    }

    static func isCompatible(_ machine: Hubloo_V1_Machine) -> Bool {
        machine.apiVersions.contains(apiVersion)
    }
}

/// MachinesSection lists the machines the sessions may run on, with their import options.
struct MachinesSection: View {
    @Environment(SettingsModel.self) private var settings
    @Environment(Store.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        let rows = MachineList.rows(entries: settings.settings.machines, info: store.machineInfo)
        ForEach(rows) { row in
            SettingsGroup {
                SettingsRow {
                    HStack(spacing: Spacing.s) {
                        Image(.laptop)
                            .iconSize(.medium)
                            .foregroundStyle(theme.textSecondary)
                        SettingsRowTitle(row.name)
                    }
                } control: {
                    HStack(spacing: Spacing.s) {
                        if !row.isCompatible {
                            Image(.warning)
                                .iconSize(.small)
                                .foregroundStyle(theme.attention)
                                .help("Ce service ne parle pas la version de l'app : mets-le à jour")
                                .accessibilityLabel("Incompatible")
                        }
                        connectionIcon(of: row.id)
                    }
                }
                if row.entry != nil {
                    SettingsRow("Importer les conversations existantes") {
                        SettingsToggle(
                            "Importer les conversations existantes",
                            isOn: entryBinding(row.id, \.importExistingConversations))
                    }
                    SettingsRow("Importer automatiquement les nouvelles") {
                        SettingsToggle("Importer automatiquement", isOn: entryBinding(row.id, \.autoImport))
                    }
                }
            }
        }
        let missing = MachineList.missingEntries(
            entries: settings.settings.machines, info: store.machineInfo,
            socketPath: UnixSocketTransport.localMachine.path)
        if !missing.isEmpty {
            AddRowButton("Ajouter ce Mac") {
                try? settings.update { $0.machines += missing }
            }
        }
    }

    @ViewBuilder private func connectionIcon(of machineID: String) -> some View {
        switch store.connectionState(of: machineID) {
        case .live: StatusIcon(.done, size: .medium)
        case .connecting, .reconnecting: StatusIcon(.working, size: .medium)
        case .offline: EmptyView()
        }
    }

    private func entryBinding(_ id: String, _ option: WritableKeyPath<MachineEntry, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings.settings.machines.first { $0.id == id }?[keyPath: option] ?? false },
            set: { value in
                try? settings.update { settings in
                    guard let index = settings.machines.firstIndex(where: { $0.id == id }) else { return }
                    settings.machines[index][keyPath: option] = value
                }
            })
    }
}

#Preview("Light") { VStack(alignment: .leading) { MachinesSection() }.padding(Spacing.l).previewEnvironment(.light) }

#Preview("Dark") { VStack(alignment: .leading) { MachinesSection() }.padding(Spacing.l).previewEnvironment(.dark) }
