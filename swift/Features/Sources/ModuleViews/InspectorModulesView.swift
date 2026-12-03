import DesignSystem
import SwiftUI

/// InspectorModulesView is the list of the blocks of the inspector, in the order of the service. A
/// module with nothing to draw has no block, so an empty list draws nothing.
public struct InspectorModulesView: View {
    let modules: [InspectorModule]
    let machineStatus: ConnectionStatus?

    /// The view of modules, already in the order of the service (InspectorModule.blocks); the block of
    /// the machine shows machineStatus, the state of a machine the app reaches through the network.
    public init(_ modules: [InspectorModule], machineStatus: ConnectionStatus? = nil) {
        self.modules = modules
        self.machineStatus = machineStatus
    }

    public var body: some View {
        if !modules.isEmpty {
            VStack(spacing: Spacing.s) {
                ForEach(modules) { ModuleBlockView($0, status: status(of: $0)) }
            }
        }
    }

    /// status is the state the block of module shows: the block of the machine alone shows one.
    func status(of module: InspectorModule) -> ConnectionStatus? {
        module.moduleID == InspectorModule.machineID ? machineStatus : nil
    }
}

extension InspectorModule {
    /// machineID is the module of the block of the machine a session runs on.
    public static let machineID = "machine"
}

/// ModuleBlockView is the block of one module: a section draws its own card, any other root is laid
/// on a card of its own, as the context line is.
public struct ModuleBlockView: View {
    let module: InspectorModule
    let status: ConnectionStatus?

    /// The block of module; a section shows status right of its title, as the state of the machine
    /// of its block.
    public init(_ module: InspectorModule, status: ConnectionStatus? = nil) {
        self.module = module
        self.status = status
    }

    public var body: some View {
        if case .section(let section) = module.root {
            SectionView(section: section, module: module, nested: false, status: status)
        } else {
            ModuleNodeView(module.root, module: module)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(.card)
        }
    }
}

private struct InspectorPreview: View {
    let scheme: ColorScheme
    @State private var actions = ModuleActions { _ in try await Task.sleep(for: .seconds(2)) }
    @Environment(\.theme) private var theme

    var body: some View {
        InspectorModulesView(InspectorModule.blocks(ModuleSamples.states))
            .padding(Spacing.m)
            .frame(width: Size.inspector)
            .background(theme.background)
            .environment(\.moduleActions, actions)
            .environment(\.colorScheme, scheme)
            .preferredColorScheme(scheme)
    }
}

#Preview("Light") { InspectorPreview(scheme: .light) }

#Preview("Dark") { InspectorPreview(scheme: .dark) }
