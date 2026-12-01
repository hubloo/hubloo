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
    /// the socket of this Mac, the only machine the app can add. Their import options show right
    /// under them in the settings, which counts as offering them.
    public static func missingEntries(entries: [MachineEntry], info: [String: Hubloo_V1_Machine], socketPath: String)
        -> [MachineEntry]
    {
        rows(entries: entries, info: info)
            .filter { $0.entry == nil }
            .map {
                MachineEntry(id: $0.id, name: $0.name, transport: .localSocket(path: socketPath), importOffered: true)
            }
    }

    static func isCompatible(_ machine: Hubloo_V1_Machine) -> Bool {
        MachineCompatibility.isCompatible(machine)
    }
}

/// MachinesSection lists the machines the sessions may run on, with the import options of those
/// connected: their services keep them for the user.
struct MachinesSection: View {
    @State private var imports = HistoryImportModel()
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
                        if let failure = imports.failures[row.id] {
                            Image(.alert)
                                .iconSize(.small)
                                .foregroundStyle(theme.danger)
                                .help(failure.message)
                                .accessibilityLabel(failure.message)
                        }
                        if !row.isCompatible {
                            Image(.warning)
                                .iconSize(.small)
                                .foregroundStyle(theme.attention)
                                .help(
                                    LocalizedStringResource(
                                        "This service doesn’t match this version of the app. Update it.",
                                        bundle: #bundle
                                    )
                                )
                                .accessibilityLabel(LocalizedStringResource("Incompatible", bundle: #bundle))
                        }
                        connectionIcon(of: row.id)
                    }
                }
                if let options = store.importSettings(of: row.id) {
                    importRows(of: row.id, options)
                }
            }
            .task(id: store.connectionState(of: row.id) == .live) {
                guard store.connectionState(of: row.id) == .live else { return }
                await imports.load(row.id, in: store)
            }
        }
        let missing = MachineList.missingEntries(
            entries: settings.settings.machines, info: store.machineInfo,
            socketPath: UnixSocketTransport.localMachine.path)
        if !missing.isEmpty {
            AddRowButton(String(localized: "Add this Mac", bundle: #bundle)) {
                try? settings.update { $0.machines += missing }
            }
        }
    }

    @ViewBuilder private func importRows(of machineID: String, _ options: Hubloo_V1_ImportSettings) -> some View {
        SettingsRow(String(localized: "Import existing conversations", bundle: #bundle)) {
            HStack(spacing: Spacing.s) {
                if let line = imports.line(of: machineID, in: store) {
                    JobProgressLine(status: line.status, done: line.done, total: line.total, failed: line.failed)
                }
                SettingsToggle(
                    String(localized: "Import existing conversations", bundle: #bundle),
                    isOn: Binding(
                        get: { options.importExisting },
                        set: { isOn in
                            Task { await imports.setImportExisting(isOn, on: machineID, in: store) }
                        }))
            }
        }
        SettingsRow(String(localized: "Import new conversations automatically", bundle: #bundle)) {
            SettingsToggle(
                String(localized: "Import new conversations automatically", bundle: #bundle),
                isOn: Binding(
                    get: { options.autoImport },
                    set: { isOn in Task { await imports.setAutoImport(isOn, on: machineID, in: store) } }))
        }
    }

    @ViewBuilder private func connectionIcon(of machineID: String) -> some View {
        switch store.connectionState(of: machineID) {
        case .live: StatusIcon(.done, size: .medium)
        case .connecting, .reconnecting: StatusIcon(.working, size: .medium)
        case .offline: EmptyView()
        }
    }
}

#Preview("Light") { VStack(alignment: .leading) { MachinesSection() }.padding(Spacing.l).previewEnvironment(.light) }

#Preview("Dark") { VStack(alignment: .leading) { MachinesSection() }.padding(Spacing.l).previewEnvironment(.dark) }
