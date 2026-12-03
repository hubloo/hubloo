import FeatureTesting
import Kit

/// answersMachine makes transport answer the machine "mac", with keys when given.
func answersMachine(_ transport: FakeTransport, keys: Hubloo_V1_ServerKeys? = nil) {
    transport.on(
        "GET", "/v1/machine",
        answer: Hubloo_V1_GetMachineResponse.with {
            $0.machine.id = "mac"
            $0.machine.name = "Mac"
            if let keys { $0.machine.keys = keys }
        })
}
