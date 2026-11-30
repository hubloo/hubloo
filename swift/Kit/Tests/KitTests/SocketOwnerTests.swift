import Darwin
import Foundation
import Testing

@testable import Kit

@Suite struct SocketOwnerTests {
    /// A folder of the user alone, short enough for the path of a socket.
    private func folder(mode: mode_t = 0o700) throws -> String {
        let template = "/tmp/hubsock-XXXXXX"
        var bytes = Array(template.utf8CString)
        let made = try #require(mkdtemp(&bytes))
        let path = String(cString: made)
        #expect(chmod(path, mode) == 0)
        return path
    }

    private func listen(at path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in path.utf8.enumerated() { raw[index] = byte }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0)
        return descriptor
    }

    private func remove(_ folder: String) {
        try? FileManager.default.removeItem(atPath: folder)
    }

    @Test func acceptsASocketOfTheUserInAFolderOfItsOwn() throws {
        let dir = try folder()
        defer { remove(dir) }
        let descriptor = try listen(at: dir + "/h.sock")
        defer { close(descriptor) }

        try SocketOwner.check(dir + "/h.sock")
    }

    @Test func letsAMissingSocketFailAsAStoppedService() throws {
        let dir = try folder()
        defer { remove(dir) }

        try SocketOwner.check(dir + "/h.sock")
    }

    @Test func refusesASocketOfAnotherAccount() throws {
        let dir = try folder()
        defer { remove(dir) }
        let descriptor = try listen(at: dir + "/h.sock")
        defer { close(descriptor) }

        #expect(throws: UntrustedSocketError.foreignOwner) {
            try SocketOwner.check(dir + "/h.sock", uid: getuid() + 1)
        }
    }

    @Test func refusesASocketInAFolderOthersCanEnter() throws {
        let dir = try folder(mode: 0o755)
        defer { remove(dir) }
        let descriptor = try listen(at: dir + "/h.sock")
        defer { close(descriptor) }

        #expect(throws: UntrustedSocketError.openFolder) { try SocketOwner.check(dir + "/h.sock") }
    }

    @Test func refusesWhatIsNotASocket() throws {
        let dir = try folder()
        defer { remove(dir) }
        FileManager.default.createFile(atPath: dir + "/h.sock", contents: Data())

        #expect(throws: UntrustedSocketError.notASocket) { try SocketOwner.check(dir + "/h.sock") }
    }

    @Test func theTransportSaysWhyItRefusesASocket() throws {
        let dir = try folder(mode: 0o755)
        defer { remove(dir) }
        let descriptor = try listen(at: dir + "/h.sock")
        defer { close(descriptor) }

        #expect(UnixSocketTransport(path: dir + "/h.sock").untrustedReason == UntrustedSocketError.openFolder.reason)
        #expect(UnixSocketTransport(path: dir + "/missing.sock").untrustedReason == nil)
        #expect(Set([UntrustedSocketError.notASocket, .foreignOwner, .openFolder].map(\.reason)).count == 3)
    }

    @Test func theTransportsRefuseAnUntrustedSocket() async throws {
        let dir = try folder(mode: 0o755)
        defer { remove(dir) }
        let descriptor = try listen(at: dir + "/h.sock")
        defer { close(descriptor) }
        let request = HTTPRequest(method: "GET", path: "/v1/machine")

        await #expect(throws: UntrustedSocketError.openFolder) {
            _ = try await UnixSocketTransport(path: dir + "/h.sock").send(request)
        }
        await #expect(throws: UntrustedSocketError.openFolder) {
            _ = try await UnixSocketStreamTransport(path: dir + "/h.sock").connect()
        }
    }
}
