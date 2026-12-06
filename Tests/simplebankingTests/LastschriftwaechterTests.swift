import XCTest
@testable import simplebanking

// MARK: - Lastschrift-Wächter
//
// Anlass: Datenlecks mit Name und IBAN (Dezember 2026). Eine fremde
// Lastschrift soll sich melden, ohne dass man die Umsatzliste öffnet.

@MainActor
final class LastschriftwaechterTests: XCTestCase {

    private let heute = Lastschriftwaechter.datum("2026-12-05")!

    private func lastschrift(_ datum: String, _ betrag: Double, an name: String,
                             glaeubigerId: String? = nil, iban: String = "DE02120300000000202051",
                             art: String = "FOLGELASTSCHRIFT", code: String? = "SWIFT:DDT;GVC:105",
                             status: String = "booked") -> TransactionsResponse.Transaction {
        var tx = TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: status, endToEndId: nil,
            amount: TransactionsResponse.Amount(
                currency: "EUR", amount: String(format: "%.2f", -betrag).replacingOccurrences(of: ".", with: ",")),
            creditor: TransactionsResponse.Party(name: name, fullName: name, iban: iban, bic: nil),
            debtor: nil, remittanceInformation: ["Beitrag"], additionalInformation: art, purposeCode: nil,
            mandateId: glaeubigerId == nil ? nil : "M-1", creditorId: glaeubigerId)
        tx.bankTransactionCode = code
        return tx
    }

    func test_kartenzahlungIstKeineLastschrift() {
        XCTAssertTrue(Lastschriftwaechter.istLastschrift(lastschrift("2026-12-01", 30, an: "Versicherung")))
        XCTAssertFalse(Lastschriftwaechter.istLastschrift(
            lastschrift("2026-12-01", 30, an: "REWE", art: "KARTENZAHLUNG", code: "SWIFT:DDT;GVC:106")))
        XCTAssertFalse(Lastschriftwaechter.istLastschrift(
            lastschrift("2026-12-01", 30, an: "Shop", art: "CGDDDDT107019LASTSCHRIFT", code: nil)))
    }

    /// Erster Lauf: alles Vorhandene gilt als bekannt, nichts meldet sich.
    func test_ersterLaufMeldetNichts() {
        var z: Lastschriftwaechter.Zustand? = nil
        let m = Lastschriftwaechter.pruefen([lastschrift("2026-12-01", 30, an: "Versicherung")],
                                            zustand: &z, wachsam: false, heute: heute)
        XCTAssertTrue(m.isEmpty)
        XCTAssertEqual(z?.bekannt.count, 1)
    }

    func test_neuerGlaeubigerMeldetSichEinmal() {
        let alt = lastschrift("2026-11-01", 30, an: "Versicherung", glaeubigerId: "DE11ZZZ00000000001")
        var z: Lastschriftwaechter.Zustand? = nil
        _ = Lastschriftwaechter.pruefen([alt], zustand: &z, wachsam: false, heute: heute)

        let fremd = lastschrift("2026-12-04", 1.99, an: "Unbekannt GmbH", glaeubigerId: "DE22ZZZ00000000002")
        let wieder = lastschrift("2026-12-01", 30, an: "Versicherung", glaeubigerId: "DE11ZZZ00000000001")
        let m = Lastschriftwaechter.pruefen([alt, wieder, fremd], zustand: &z, wachsam: false, heute: heute)
        XCTAssertEqual(m.map(\.buchung), [fremd])
        XCTAssertTrue(m[0].fremd)

        // Derselbe Abruf noch einmal: nichts Neues.
        XCTAssertTrue(Lastschriftwaechter.pruefen([alt, wieder, fremd], zustand: &z, wachsam: false, heute: heute).isEmpty)
    }

    /// Über einen Zahlungsdienstleister: bekannte IBAN, neue Gläubiger-ID. Muss auffallen.
    func test_neueGlaeubigerIdBeiBekannterIban() {
        var z: Lastschriftwaechter.Zustand? = nil
        _ = Lastschriftwaechter.pruefen([lastschrift("2026-11-01", 30, an: "Dienst", glaeubigerId: "DE11ZZZ00000000001")],
                                        zustand: &z, wachsam: false, heute: heute)
        let m = Lastschriftwaechter.pruefen([lastschrift("2026-12-03", 49, an: "Dienst", glaeubigerId: "DE33ZZZ00000000003")],
                                            zustand: &z, wachsam: false, heute: heute)
        XCTAssertEqual(m.count, 1)
    }

    func test_wachsamMeldetAuchBekannte() {
        var z: Lastschriftwaechter.Zustand? = nil
        _ = Lastschriftwaechter.pruefen([lastschrift("2026-11-01", 30, an: "Versicherung")],
                                        zustand: &z, wachsam: true, heute: heute)
        let m = Lastschriftwaechter.pruefen([lastschrift("2026-12-01", 30, an: "Versicherung")],
                                            zustand: &z, wachsam: true, heute: heute)
        XCTAssertEqual(m.count, 1)
        XCTAssertFalse(m[0].fremd)
    }

    /// Erst nach Wochen auftauchend (längerer Abruf, Import): kein Alarm, aber gemerkt.
    func test_alteLastschriftMeldetSichNicht() {
        var z: Lastschriftwaechter.Zustand? = Lastschriftwaechter.Zustand()
        let m = Lastschriftwaechter.pruefen([lastschrift("2026-10-01", 30, an: "Alt GmbH")],
                                            zustand: &z, wachsam: false, heute: heute)
        XCTAssertTrue(m.isEmpty)
        XCTAssertEqual(z?.bekannt.count, 1)
    }

    func test_vormerkungWartetAufBuchung() {
        var z: Lastschriftwaechter.Zustand? = Lastschriftwaechter.Zustand()
        XCTAssertTrue(Lastschriftwaechter.pruefen([lastschrift("2026-12-04", 9, an: "Neu", status: "pending")],
                                                  zustand: &z, wachsam: false, heute: heute).isEmpty)
        XCTAssertEqual(Lastschriftwaechter.pruefen([lastschrift("2026-12-04", 9, an: "Neu")],
                                                   zustand: &z, wachsam: false, heute: heute).count, 1)
    }

    func test_listeFasstJeGlaeubigerZusammen() {
        let txs = [lastschrift("2026-10-01", 30, an: "Versicherung", glaeubigerId: "DE11ZZZ00000000001"),
                   lastschrift("2026-11-01", 30, an: "Versicherung", glaeubigerId: "DE11ZZZ00000000001"),
                   lastschrift("2026-11-20", 12, an: "Verein")]
        let liste = Lastschriftwaechter.liste(txs) { $0.creditor?.name ?? "" }
        XCTAssertEqual(liste.map(\.name), ["Verein", "Versicherung"])
        XCTAssertEqual(liste[1].anzahl, 2)
        XCTAssertEqual(liste[1].glaeubigerId, "DE11ZZZ00000000001")
    }

    func test_rueckgabeAchtWochen() {
        let bis = Lastschriftwaechter.rueckgabeBis(lastschrift("2026-12-01", 30, an: "X"))
        XCTAssertEqual(bis, Lastschriftwaechter.datum("2027-01-26"))
    }
}
