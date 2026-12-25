import XCTest
@testable import simplebanking

// MARK: - Gemeldet am 28.11.2026
//
// - Ein Übertrag an das eigene Konto bei Bank Norwegian hieß „Konto 5724": Die App kennt
//   Institute nur über deutsche Bankleitzahlen, die BIC lag ungenutzt daneben.
// - 25 gleiche Kategorieregeln für einen Händler: Jeder Klick in den Buchungsdetails
//   hängte eine weitere an.

final class InstitutAusBicTests: XCTestCase {

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.leeren()
        OwnPartyRegistry.ersetzen([(slotId: "ing", iban: "DE87500105172198765432", inhaber: "Karl Mustermann")])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    /// Der Datensatz aus der Meldung, ohne Verwendungszweck.
    func test_uebertragAnBankNorwegianHeisstWieDasInstitut() {
        let a = MerchantResolver.resolve(
            empfaenger: "Karl Mustermann", absender: nil, verwendungszweck: "",
            additionalInformation: "Überweisung", direction: .outgoing,
            empfaengerIban: "NO9386011117947", empfaengerBic: "NORWNOK1XXX")
        XCTAssertEqual(a.effectiveMerchant, "Bank Norwegian")
        XCTAssertEqual(a.source, MerchantResolver.eigenesKontoQuelle)
    }

    func test_unbekannteBicBleibtBeiDenLetztenStellen() {
        XCTAssertEqual(MerchantResolver.eigenesKontoName(iban: "NO9386011117947", zweck: nil, bic: "DNBANOKK"),
                       "Konto 7947")
        XCTAssertNil(MerchantResolver.institutAusBic("NORW"))
    }
}

final class RegelDublettenTests: XCTestCase {

    private func regel(_ wert: String, _ kategorie: TransactionCategory?, abo: RecurringAction? = nil) -> AssignmentRule {
        AssignmentRules.make(conditions: [RuleCondition(field: .empfaenger, op: .contains, value: wert)],
                             setCategory: kategorie, recurring: abo)
    }

    func test_gleicheBedingungErsetztStattAnzuhaengen() {
        let erste = regel("Dornseifers Frischeb.", .essenAlltag)
        var regeln = [erste]
        for _ in 0..<24 {
            regeln = AssignmentRules.einfuegen(regel("dornseifers frischeb. ", .sonstiges), in: regeln).0
        }
        XCTAssertEqual(regeln.count, 1)
        XCTAssertEqual(regeln[0].id, erste.id)
        XCTAssertEqual(regeln[0].setCategory, .sonstiges, "die neue Wahl gilt")
    }

    func test_andereBedingungKommtDazu() {
        let regeln = AssignmentRules.einfuegen(regel("REWE", .essenAlltag), in: [regel("Dornseifer", .essenAlltag)]).0
        XCTAssertEqual(regeln.count, 2)
    }

    /// Eine Kategorie-Regel aus den Details löscht die Abo-Aktion der vorhandenen nicht.
    func test_ersetzenBehaeltWasDieNeueNichtSetzt() {
        let alt = regel("Netflix", nil, abo: RecurringAction.allCases.first)
        let neu = AssignmentRules.einfuegen(regel("Netflix", .abosDigital), in: [alt]).0[0]
        XCTAssertEqual(neu.recurring, alt.recurring)
        XCTAssertEqual(neu.setCategory, .abosDigital)
    }
}
