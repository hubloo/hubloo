import Foundation
import Testing

@testable import DesignSystem

@Suite struct ConnectionIconTests {
    @Test func everyStateHasItsOwnNameInEachLanguage() {
        let english = ConnectionStatus.allCases.map { $0.label(in: Locale(identifier: "en")) }
        let french = ConnectionStatus.allCases.map { $0.label(in: Locale(identifier: "fr")) }
        #expect(
            english == ["Connected", "Connecting", "Offline", "Service out of date", "Key refused", "Key not proven"])
        #expect(
            french == [
                "Connectée", "Connexion en cours", "Hors ligne", "Service pas à jour", "Clé refusée", "Clé non prouvée",
            ])
    }

    @Test func onlyTheConnectionUnderWayTurns() {
        // Every other state is a still symbol: nothing pulses, a spinner alone turns.
        #expect(ConnectionStatus.allCases.filter { $0.symbol == nil } == [.connecting])
        let symbols = ConnectionStatus.allCases.compactMap(\.symbol)
        #expect(Set(symbols).count == symbols.count)
    }
}
