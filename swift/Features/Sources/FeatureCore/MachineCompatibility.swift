import Kit

/// MachineCompatibility tells whether the service of a machine speaks the API the app knows.
public enum MachineCompatibility {
    /// apiVersion is the version of the API the app speaks.
    public static let apiVersion = "v1"

    /// isCompatible tells whether machine speaks apiVersion.
    public static func isCompatible(_ machine: Hubloo_V1_Machine) -> Bool {
        machine.apiVersions.contains(apiVersion)
    }
}
