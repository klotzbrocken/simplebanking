import XCTest
@testable import simplebanking

// MARK: - Übertrag vom eigenen Konto, ohne IBAN
//
// Gemeldet am 27.11.2026: ING liefert bei einem Eingang vom eigenen Girokonto nur Name und
// BIC („KARL MUSTERMANN", „WELADED1SIE"), keine IBAN. Die App erkannte den Namen als eigene
// Seite, wusste aber nicht, welches Konto es ist, und schrieb „Unbekannt".

final class EigenesKontoOhneIbanTests: XCTestCase {

    private let sparkasse = "DE73460500010001234567"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.leeren()
        OwnPartyRegistry.ersetzen([(slotId: "spk", iban: sparkasse, inhaber: "Karl Mustermann")])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func eingang(von name: String, bic: String?) -> MerchantResolution {
        MerchantResolver.resolve(empfaenger: nil, absender: name, verwendungszweck: "Gehalt",
                                 additionalInformation: "Gutschrift", direction: .incoming,
                                 absenderBic: bic)
    }

    /// Ohne gelernte BIC: wenigstens „Eigenes Konto", nicht „Unbekannt".
    func test_ohneGelernteBicEigenesKonto() {
        let a = eingang(von: "KARL MUSTERMANN", bic: "INGDDEFFXXX")
        XCTAssertEqual(a.source, MerchantResolver.eigenesKontoQuelle)
        XCTAssertNotEqual(a.effectiveMerchant, "Unbekannt")
    }

    /// Mit gelernter BIC: das Konto selbst. Gelernt aus einer eigenen Ausgabe, die
    /// IBAN und BIC trägt (bei der Sparkasse jede Kartenzahlung).
    func test_gelernteBicNenntDasKonto() {
        OwnPartyRegistry.lerneInhaber(ausAusgabe: -12.5, debtorName: "KARL MUSTERMANN",
                                      debtorIban: sparkasse, debtorBic: "WELADED1SIE")
        XCTAssertEqual(OwnPartyRegistry.eigeneIban(zuBic: "WELADED1XXX"), sparkasse,
                       "die ersten acht Zeichen bezeichnen das Institut")
        let a = eingang(von: "KARL MUSTERMANN", bic: "WELADED1SIE")
        XCTAssertEqual(a.source, MerchantResolver.eigenesKontoQuelle)
        XCTAssertTrue(a.effectiveMerchant.contains("Sparkasse"), a.effectiveMerchant)
    }

    /// Die App merkt sich aufgelöste Namen, aber nur, solange die Konten so heißen. Sonst trüge ein Übertrag bis zum Neustart
    /// den alten Namen, und ein neu hinzugefügtes Konto bliebe eine fremde Zahlung.
    @MainActor
    func test_uebertragFolgtDemKontonamen() {
        let store = MultibankingStore.shared, vorher = store.slots
        defer { store.replaceAllSlotsForTesting(vorher) }
        let uebertrag = TransactionsResponse.Transaction(
            bookingDate: "2026-12-01", valueDate: nil, status: "booked", endToEndId: nil,
            amount: .init(currency: "EUR", amount: "-50.00"),
            creditor: .init(name: "Karl Mustermann", iban: "DE02120300000000202051", bic: nil), debtor: nil,
            remittanceInformation: ["Urlaub"], additionalInformation: nil, purposeCode: nil)
        func name() -> String { MerchantResolver.resolve(transaction: uebertrag).effectiveMerchant }

        store.replaceAllSlotsForTesting([BankSlot(id: "spk", iban: sparkasse, displayName: "Girokonto", logoId: nil)])
        XCTAssertEqual(name(), "Karl Mustermann")
        let neu = BankSlot(id: "spar", iban: "DE02120300000000202051", displayName: "Sparkonto", logoId: nil)
        store.addSlot(neu)
        XCTAssertEqual(name(), "Sparkonto")
        var umbenannt = neu
        umbenannt.displayName = "Reisekasse"
        store.updateSlot(umbenannt)
        XCTAssertEqual(name(), "Reisekasse")
    }

    /// Eine fremde BIC an einer fremden IBAN wird nicht gelernt.
    func test_fremdeAusgabeLerntNichts() {
        OwnPartyRegistry.lerneInhaber(ausAusgabe: -12.5, debtorName: "Jemand Anders",
                                      debtorIban: "DE02120300000000202051", debtorBic: "BYLADEM1001")
        XCTAssertNil(OwnPartyRegistry.eigeneIban(zuBic: "BYLADEM1001"))
    }

    /// Zwei eigene Konten bei derselben Bank: Die BIC sagt nicht, welches gemeint ist.
    /// Bis 2.4.0 sprang die Zuordnung mit jeder Buchung um und schrieb jedes Mal in die
    /// UserDefaults; das war der Auslöser des Einfrierens vom 03.12.2026.
    func test_zweiKontenGleicheBicSindMehrdeutig() {
        let zweites = "DE89370400440532013000"
        OwnPartyRegistry.ersetzen([(slotId: "spk", iban: sparkasse, inhaber: "Karl Mustermann"),
                                   (slotId: "spk2", iban: zweites, inhaber: "Karl Mustermann")])
        OwnPartyRegistry.lerneInhaber(ausAusgabe: -1, debtorName: "Karl Mustermann",
                                      debtorIban: sparkasse, debtorBic: "WELADED1SIE")
        OwnPartyRegistry.lerneInhaber(ausAusgabe: -1, debtorName: "Karl Mustermann",
                                      debtorIban: zweites, debtorBic: "WELADED1SIE")
        XCTAssertNil(OwnPartyRegistry.eigeneIban(zuBic: "WELADED1SIE"))
        // Und es bleibt dabei, auch wenn wieder das erste Konto kommt.
        OwnPartyRegistry.lerneInhaber(ausAusgabe: -1, debtorName: "Karl Mustermann",
                                      debtorIban: sparkasse, debtorBic: "WELADED1SIE")
        XCTAssertNil(OwnPartyRegistry.eigeneIban(zuBic: "WELADED1SIE"))
    }

    /// Ein fremder Absender ohne IBAN bleibt beim Namen.
    func test_fremderAbsenderOhneIbanBleibtName() {
        let a = eingang(von: "Erika Mustermann", bic: "WELADED1SIE")
        XCTAssertEqual(a.effectiveMerchant, "Erika Mustermann")
    }
}
