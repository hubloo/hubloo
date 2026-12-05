import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// MachinePlace is where a machine of the settings stands for this device.
public enum MachinePlace: Equatable, Sendable {
    /// thisMac is the machine of this Mac, reached through its socket.
    case thisMac
    /// network is a machine reached through its network listener.
    case network
    /// otherDevice is the Mac of another device of the user, which this one does not reach.
    case otherDevice
}

/// MachineRow is a machine the settings list: one the user added, one that is connected, or both.
public struct MachineRow: Identifiable, Equatable, Sendable {
    /// id is the identifier the machine gives itself.
    public let id: String
    /// name is the name of the machine.
    public let name: String
    /// entry is the machine as the settings hold it, nil for a connected machine not added yet.
    public let entry: MachineEntry?
    /// place is where the machine stands for this device.
    public let place: MachinePlace
    /// status is how the app stands with the machine, nil when there is nothing to show: a machine
    /// this device does not reach, or this Mac while its service does not answer, which the window
    /// tells already.
    public let status: ConnectionStatus?
    /// symbol is the symbol of the machine: a Mac of the user, a Mac mini or a server reached through
    /// the network.
    public let symbol: Symbol
}

/// MachineList merges the machines of the settings with those the store is connected to.
public enum MachineList {
    /// rows lists the machines of entries in their order, then this Mac, localMachineID, when they
    /// lack it, each with how the app stands with it from states, info and failure.
    public static func rows(
        entries: [MachineEntry], info: [String: Hubloo_V1_Machine], states: [String: ConnectionState],
        failure: (String) -> ConnectionFailure? = { _ in nil }, localMachineID: String?
    ) -> [MachineRow] {
        func row(_ id: String, name: String, entry: MachineEntry?) -> MachineRow {
            let place = place(of: id, entry: entry, localMachineID: localMachineID)
            return MachineRow(
                id: id, name: name, entry: entry, place: place,
                status: status(at: place, state: states[id], machine: info[id], failure: failure(id)),
                symbol: .machine(throughNetwork: place == .network, info[id]))
        }
        let added = entries.map { row($0.id, name: info[$0.id]?.name ?? $0.name, entry: $0) }
        // Of the machines connected, the settings may lack this Mac alone: a machine just removed
        // stays connected until it is forgotten.
        guard let localMachineID, let local = info[localMachineID],
            !entries.contains(where: { $0.id == localMachineID })
        else { return added }
        return added + [row(localMachineID, name: local.name, entry: nil)]
    }

    /// missingEntries is the entry of this Mac, localMachineID, reached through socketPath, while it
    /// is connected and the settings lack it: the only machine the app adds without a code. Its import
    /// options show right under it in the settings, which counts as offering them.
    public static func missingEntries(
        entries: [MachineEntry], info: [String: Hubloo_V1_Machine], localMachineID: String?, socketPath: String
    ) -> [MachineEntry] {
        guard let localMachineID, let machine = info[localMachineID] else { return [] }
        guard !entries.contains(where: { $0.id == localMachineID }) else { return [] }
        let entry = MachineEntry(
            id: machine.id, name: machine.name, transport: .localSocket(path: socketPath), importOffered: true)
        return [entry]
    }

    /// place is where the machine id, held by the settings as entry, stands for this device.
    static func place(of id: String, entry: MachineEntry?, localMachineID: String?) -> MachinePlace {
        if id == localMachineID { return .thisMac }
        if case .network = entry?.transport { return .network }
        return .otherDevice
    }

    /// status is how the app stands with a machine at place, from the state of its connection, what it
    /// said of itself and why its stream last failed. A machine of the network not connected yet is
    /// connecting.
    static func status(
        at place: MachinePlace, state: ConnectionState?, machine: Hubloo_V1_Machine?, failure: ConnectionFailure?
    ) -> ConnectionStatus? {
        switch place {
        case .otherDevice:
            return nil
        case .network:
            return ConnectionStatus.of(state ?? .connecting, machine: machine, failure: failure)
        case .thisMac:
            let status = ConnectionStatus.of(state ?? .offline, machine: machine, failure: failure)
            return status == .offline ? nil : status
        }
    }

    /// advice is what a machine of the network says under its name, in Markdown, a command between
    /// backquotes: what to do when it is out of date, refuses the key or does not prove its own; nil
    /// otherwise.
    public static func advice(for status: ConnectionStatus?) -> String? {
        switch status {
        case .outdated:
            String(localized: "Run `hubloo update` on this machine to use it with this app.", bundle: #bundle)
        case .keyRefused:
            String(
                localized:
                    "This machine refuses your key. Run `hubloo pair --user` with your name on it, then add it again.",
                bundle: #bundle)
        case .untrusted:
            String(
                localized: "This machine doesn’t prove the key it was paired with: the app doesn’t trust it.",
                bundle: #bundle)
        case .live, .connecting, .offline, nil:
            nil
        }
    }
}

/// MachinesSection lists the machines the sessions may run on: this Mac, with the options of the
/// import of its history, the machines reached through the network, with their state, those to add
/// with a code, and the change of the key of the person on them.
struct MachinesSection: View {
    let access: MachineAccess?
    @State private var imports = HistoryImportModel()
    /// ownKeyChange changes the key where the app gives no model of its own, as in the previews.
    @State private var ownKeyChange = KeyChangeModel()
    @State private var isAdding = false
    @State private var removing: MachineRow?
    @State private var confirmingKeyChange: Bool?
    @Environment(SettingsModel.self) private var settings
    @Environment(Store.self) private var store
    @Environment(MachineConnections.self) private var connections: MachineConnections?
    /// appKeyChange is the change of key of the app, which goes on with itself once a machine comes
    /// back.
    @Environment(KeyChangeModel.self) private var appKeyChange: KeyChangeModel?
    @Environment(\.theme) private var theme

    private var keyChange: KeyChangeModel { appKeyChange ?? ownKeyChange }

    var body: some View {
        let rows = MachineList.rows(
            entries: settings.settings.machines, info: store.machineInfo, states: store.connectionStates,
            failure: store.connectionFailure(of:), localMachineID: connections?.localMachineID)
        let remote = rows.filter { $0.place == .network }
        VStack(alignment: .leading, spacing: Spacing.l) {
            ForEach(rows.filter { $0.place != .network }) { row in
                SettingsGroup {
                    machineRows(row)
                    if row.place == .thisMac, let options = store.importSettings(of: row.id) {
                        importRows(of: row.id, options)
                    }
                }
                .task(id: row.place == .thisMac && row.status == .live) {
                    guard row.place == .thisMac, row.status == .live else { return }
                    await imports.load(row.id, in: store)
                }
            }
            let missing = MachineList.missingEntries(
                entries: settings.settings.machines, info: store.machineInfo,
                localMachineID: connections?.localMachineID, socketPath: UnixSocketTransport.localMachine.path)
            if !missing.isEmpty {
                AddRowButton(String(localized: "Add This Mac", bundle: #bundle)) {
                    try? settings.update { $0.machines += missing }
                }
            }
            if remote.isEmpty {
                addMachineButton
            } else {
                SettingsGroup {
                    ForEach(remote) { machineRows($0) }
                    addMachineButton
                }
                // Removing a machine from the list leaves its service as it is.
                .confirmation(removeConfirmation, subject: $removing) { row in
                    try? settings.update { $0.machines.removeAll { $0.id == row.id } }
                }
            }
            // A change under way shows until it ends, even once its machines left the list.
            if !remote.isEmpty || keyChange.isUnderWay {
                keyGroup
            }
        }
        .sheet(isPresented: $isAdding) {
            if let access {
                AddMachineSheet(access: access)
            }
        }
        .task {
            if appKeyChange == nil, let access { await ownKeyChange.load(with: access) }
        }
    }

    @ViewBuilder private var addMachineButton: some View {
        if access != nil {
            AddRowButton(String(localized: "Add a Machine", bundle: #bundle)) { isAdding = true }
        }
    }

    /// machineRows are the row of a machine and the rows of the tools installed on it, read again
    /// each time the page shows while the app reaches the machine.
    @ViewBuilder private func machineRows(_ row: MachineRow) -> some View {
        machineRow(row)
            .task(id: row.status == .live) {
                guard row.status == .live else { return }
                // A service older than the tools, or one that fails, shows none.
                try? await store.loadTools(of: row.id)
            }
        if row.status == .live, let tools = store.tools(of: row.id) {
            ForEach(ToolRow.rows(tools)) { toolRow($0) }
        }
    }

    private func toolRow(_ tool: ToolRow) -> some View {
        SettingsRow {
            VStack(alignment: .leading, spacing: Spacing.xxxs) {
                SettingsRowTitle(tool.title)
                if let advice = tool.advice {
                    Text(advice)
                        .textStyle(.subtitle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } control: {
            HStack(spacing: Spacing.s) {
                if !tool.version.isEmpty {
                    Text(verbatim: tool.version).textStyle(.mono)
                }
                if tool.advice == nil {
                    Image(.done)
                        .iconSize(.small)
                        .foregroundStyle(theme.success)
                        .accessibilityLabel(LocalizedStringResource("In use", bundle: #bundle))
                } else {
                    Image(.warning)
                        .iconSize(.small)
                        .foregroundStyle(theme.attention)
                        .accessibilityLabel(LocalizedStringResource("Not in use", bundle: #bundle))
                }
            }
        }
    }

    @ViewBuilder private func machineRow(_ row: MachineRow) -> some View {
        SettingsRow {
            HStack(spacing: Spacing.s) {
                Image(row.symbol)
                    .iconSlot(.medium)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Spacing.xxxs) {
                    SettingsRowTitle(row.name)
                    if row.place == .network, let advice = MachineList.advice(for: row.status) {
                        // The command it names is set in the font of code.
                        Text(InlineMarkdown.parse(advice))
                            .textStyle(.subtitle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, Spacing.m)
            }
        } control: {
            HStack(spacing: Spacing.s) {
                if row.place == .thisMac, let failure = imports.failures[row.id] {
                    Image(.alert)
                        .iconSize(.small)
                        .foregroundStyle(theme.danger)
                        .help(failure.message)
                        .accessibilityLabel(failure.message)
                }
                if let status = row.status {
                    ConnectionIcon(status, help: help(for: status, at: row.place))
                }
                if row.place == .network {
                    PlainIconButton(
                        .remove, help: String(localized: "Remove \(row.name)", bundle: #bundle), size: .small
                    ) {
                        removing = row
                    }
                }
            }
        }
    }

    /// help is what the pointer shows on the state of a machine: what to do with the service of this
    /// Mac out of date; the name of the state otherwise, a machine of the network saying what to do
    /// under its name.
    private func help(for status: ConnectionStatus, at place: MachinePlace) -> String? {
        guard place == .thisMac, status == .outdated else { return nil }
        return String(localized: "This service doesn’t match this version of the app. Update it.", bundle: #bundle)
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

    /// keyGroup changes the key of the person on the machines reached through the network.
    @ViewBuilder private var keyGroup: some View {
        if access != nil {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                SettingsGroup {
                    SettingsRow(String(localized: "Your key on these machines", bundle: #bundle)) {
                        HStack(spacing: Spacing.s) {
                            switch keyChange.phase {
                            case .changing: Spinner(size: .medium)
                            case .done: StatusIcon(.done, size: .medium)
                            case .idle, .pending, .failed: EmptyView()
                            }
                            SecondaryButton(String(localized: "Change Key…", bundle: #bundle)) {
                                confirmingKeyChange = true
                            }
                            .disabled(keyChange.phase == .changing)
                        }
                    }
                }
                if let message = keyChange.message() {
                    FailureLine(message, lineLimit: nil) { changeKey() }
                        .padding(.horizontal, Spacing.xxxs)
                }
            }
            .confirmation(keyChangeConfirmation, subject: $confirmingKeyChange) { _ in changeKey() }
        }
    }

    private func changeKey() {
        guard let access else { return }
        Task { await keyChange.change(with: access, in: settings) }
    }

    private var removeConfirmation: Confirmation? {
        removing.map { row in
            Confirmation(
                String(localized: "Remove \(row.name)?", bundle: #bundle),
                message: String(
                    localized:
                        "Its sessions leave the app on all your devices; the machine keeps them. Adding it again takes a new code from hubloo pair.",
                    bundle: #bundle),
                action: String(localized: "Remove Machine", bundle: #bundle), isDestructive: true)
        }
    }

    private var keyChangeConfirmation: Confirmation? {
        Confirmation(
            String(localized: "Change your key?", bundle: #bundle),
            message: String(
                localized:
                    "A new key goes to every machine, then the old one is revoked once they all have it. Your other devices get the new key through iCloud.",
                bundle: #bundle),
            action: String(localized: "Change Key", bundle: #bundle))
    }
}

extension MachineAccess {
    /// preview reaches no machine, for the previews.
    fileprivate static let preview = MachineAccess(
        pair: { _, _ in throw CancellationError() }, changeKey: { _ in .done }, isChangingKey: { true })
}

#Preview("Light") {
    VStack(alignment: .leading) { MachinesSection(access: .preview) }.padding(Spacing.l).previewEnvironment(.light)
}

#Preview("Dark") {
    VStack(alignment: .leading) { MachinesSection(access: .preview) }.padding(Spacing.l).previewEnvironment(.dark)
}
