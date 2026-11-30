import Testing

@testable import ServiceSetup

@Suite struct ServiceSignTests {
    @Test func signsEveryHealth() {
        #expect(ServiceHealth.installing.sign == .starting)
        #expect(ServiceHealth.requiresApproval.sign == .attention)
        #expect(ServiceHealth.running(MachineIdentity(name: "Mac", version: "1.2.0")).sign == .running)
        #expect(ServiceHealth.unreachable.sign == .unreachable)
    }

    @Test func namesTheMachineOnlyWhileItAnswers() {
        #expect(
            ServiceHealth.running(MachineIdentity(name: "Mac de Max", version: "1.2.0")).line == "Mac de Max · 1.2.0")
        for health in [ServiceHealth.installing, .requiresApproval, .unreachable] {
            #expect(health.line == "Service")
        }
    }
}
