import Foundation
import Synchronization
import Testing

@testable import ServiceSetup

@MainActor
struct ServiceSetupTests {
    let label = ServiceSetup.label

    @Test(arguments: [ServiceStatus.notRegistered, .notFound])
    func registersAServiceNotRegisteredYet(status: ServiceStatus) async {
        let installer = FakeInstaller(status: status)
        let record = FakeRecord()
        let setup = ServiceSetup(installer: installer, record: record, build: "1.0 (1)")

        await setup.install()

        #expect(installer.calls == [.register])
        #expect(setup.state == .enabled)
        #expect(record.registeredBuild(of: label) == "1.0 (1)")
    }

    @Test func showsTheInstallationBeforeItReadsTheBuildOnce() async {
        let installer = FakeInstaller(status: .notFound)
        installer.statusAfterRegister = .notFound
        installer.registerError = FakeError()
        let reads = Mutex(0)
        let holds = Mutex(false)
        let reading = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let setup = ServiceSetup(installer: installer, record: FakeRecord()) {
            reads.withLock { $0 += 1 }
            if holds.withLock({ $0 }) {
                reading.signal()
                proceed.wait()
            }
            return "1.0 (1)"
        }
        await setup.install()
        #expect(setup.state == .failed("refused"))

        holds.withLock { $0 = true }
        let installing = Task { await setup.install() }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                reading.wait()
                continuation.resume()
            }
        }
        #expect(setup.state == .installing)
        proceed.signal()
        await installing.value

        #expect(reads.withLock { $0 } == 2)
    }

    @Test func leavesTheRegisteredBuildAlone() async {
        let installer = FakeInstaller(status: .enabled)
        let setup = ServiceSetup(installer: installer, record: FakeRecord([label: "1.0 (1)"]), build: "1.0 (1)")

        await setup.install()

        #expect(installer.calls.isEmpty)
        #expect(setup.state == .enabled)
    }

    @Test func registersAgainWhenTheBuildChanges() async {
        let installer = FakeInstaller(status: .enabled)
        let record = FakeRecord([label: "1.0 (1)"])
        let setup = ServiceSetup(installer: installer, record: record, build: "1.1 (2)")

        await setup.install()

        #expect(installer.calls == [.unregister, .register])
        #expect(setup.state == .enabled)
        #expect(record.registeredBuild(of: label) == "1.1 (2)")
    }

    @Test func registersAgainOnDemandWhateverTheRecordedBuild() async {
        let installer = FakeInstaller(status: .enabled)
        let record = FakeRecord([label: "1.0 (1)"])
        let setup = ServiceSetup(installer: installer, record: record, build: "1.0 (1)")

        await setup.registerAgain()

        #expect(installer.calls == [.unregister, .register])
        #expect(setup.state == .enabled)
        #expect(record.registeredBuild(of: label) == "1.0 (1)")
    }

    @Test func registersAgainEvenWhenTheOldJobIsGone() async {
        let installer = FakeInstaller(status: .enabled)
        installer.unregisterError = FakeError()
        let setup = ServiceSetup(installer: installer, record: FakeRecord(), build: "1.1 (2)")

        await setup.install()

        #expect(installer.calls == [.unregister, .register])
        #expect(setup.state == .enabled)
    }

    @Test func keepsTheOldBuildWhenItCannotBeUnregistered() async {
        let installer = FakeInstaller(status: .enabled)
        installer.statusAfterUnregister = .enabled
        installer.unregisterError = FakeError()
        let record = FakeRecord([label: "1.0 (1)"])
        let setup = ServiceSetup(installer: installer, record: record, build: "1.1 (2)")

        await setup.install()

        #expect(installer.calls == [.unregister])
        #expect(setup.state == .enabled)
        #expect(record.registeredBuild(of: label) == "1.0 (1)")
    }

    @Test func waitsForTheApprovalOfTheUser() async {
        let installer = FakeInstaller(status: .notRegistered)
        installer.statusAfterRegister = .requiresApproval
        installer.registerError = FakeError()
        let record = FakeRecord()
        let setup = ServiceSetup(installer: installer, record: record, build: "1.0 (1)")

        await setup.install()

        #expect(setup.state == .requiresApproval)
        #expect(record.registeredBuild(of: label) == "1.0 (1)")
    }

    @Test func registersAgainAServiceAwaitingApprovalWhenTheBuildChanges() async {
        let installer = FakeInstaller(status: .requiresApproval)
        installer.statusAfterRegister = .requiresApproval
        let setup = ServiceSetup(installer: installer, record: FakeRecord([label: "1.0 (1)"]), build: "1.1 (2)")

        await setup.install()

        #expect(installer.calls == [.unregister, .register])
        #expect(setup.state == .requiresApproval)
    }

    @Test func seesTheApprovalOnRefresh() async {
        let installer = FakeInstaller(status: .requiresApproval)
        let setup = ServiceSetup(installer: installer, record: FakeRecord([label: "1.0 (1)"]), build: "1.0 (1)")
        await setup.install()

        installer.set(.enabled)
        setup.refresh()

        #expect(setup.state == .enabled)
    }

    @Test func failsWithTheReasonOfMacOS() async {
        let installer = FakeInstaller(status: .notFound)
        installer.statusAfterRegister = .notFound
        installer.registerError = FakeError()
        let record = FakeRecord()
        let setup = ServiceSetup(installer: installer, record: record, build: "1.0 (1)")

        await setup.install()

        #expect(setup.state == .failed("refused"))
        #expect(record.registeredBuild(of: label) == nil)
    }

    @Test func triesAgainAfterAFailure() async {
        let installer = FakeInstaller(status: .notFound)
        installer.statusAfterRegister = .notFound
        installer.registerError = FakeError()
        let setup = ServiceSetup(installer: installer, record: FakeRecord(), build: "1.0 (1)")
        await setup.install()

        installer.statusAfterRegister = .enabled
        installer.registerError = nil
        await setup.install()

        #expect(setup.state == .enabled)
    }
}

@MainActor
struct LoginItemTests {
    @Test func registersTheAppOnTheFirstLaunch() {
        let installer = FakeInstaller(status: .notRegistered)
        let record = FakeRecord()

        LoginItem(installer: installer, record: record, build: "1.0 (1)").enableOnce()

        #expect(installer.calls == [.register])
        #expect(record.registeredBuild(of: LoginItem.label) == "1.0 (1)")
    }

    @Test func leavesTheChoiceOfTheUserAfterwards() {
        let installer = FakeInstaller(status: .notRegistered)

        LoginItem(installer: installer, record: FakeRecord([LoginItem.label: "1.0 (1)"]), build: "1.1 (2)")
            .enableOnce()

        #expect(installer.calls.isEmpty)
    }

    @Test func recordsAnAppAlreadyRegistered() {
        let installer = FakeInstaller(status: .enabled)
        let record = FakeRecord()

        LoginItem(installer: installer, record: record, build: "1.0 (1)").enableOnce()

        #expect(installer.calls.isEmpty)
        #expect(record.registeredBuild(of: LoginItem.label) == "1.0 (1)")
    }

    @Test func triesAgainWhenMacOSRefused() {
        let installer = FakeInstaller(status: .notFound)
        installer.statusAfterRegister = .notFound
        installer.registerError = FakeError()
        let record = FakeRecord()

        LoginItem(installer: installer, record: record, build: "1.0 (1)").enableOnce()

        #expect(record.registeredBuild(of: LoginItem.label) == nil)
    }
}

struct UserDefaultsRegistrationRecordTests {
    @Test func keepsABuildPerLabel() throws {
        let suite = "ServiceSetupTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let record = UserDefaultsRegistrationRecord(defaults: defaults)

        record.record("1.0 (1)", for: "a")

        #expect(record.registeredBuild(of: "a") == "1.0 (1)")
        #expect(record.registeredBuild(of: "b") == nil)
    }
}
