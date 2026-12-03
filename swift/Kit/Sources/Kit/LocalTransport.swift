import Foundation

/// LocalTransport is a Transport whose requests never leave this device: the Unix socket of a
/// service of this Mac, whose owner the app checks. The secrets of a session cross it in clear to a
/// service too old to seal them (docs/remote.md, Sealed secrets); any other transport counts as the
/// network, where they never go in clear.
public protocol LocalTransport: Transport {}

extension UnixSocketTransport: LocalTransport {}
