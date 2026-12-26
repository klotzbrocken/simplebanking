import XCTest
@testable import simplebanking

/// „Wo zahle ich zu viel?“ in „Abos & Verträge“. Die einzelnen Regeln prüft `HinweisregelnTests`.
final class ZuvielTests: XCTestCase {
    private let heute = AbosForecast.parseDate("2026-12-10")!

    override func setUp() { OwnPartyRegistry.leeren() }

    private func ausgabe(_ datum: String, _ betrag: Double, _ name: String?, _ zweck: String, code: String? = nil, slot: String? = "a") -> TransactionsResponse.Transaction {
        var tx = TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: .init(currency: "EUR", amount: String(format: "%.2f", -betrag)),
            creditor: name.map { .init(name: $0, fullName: $0, iban: nil, bic: nil) }, debtor: nil,
            remittanceInformation: [zweck], additionalInformation: nil, purposeCode: nil, bankTransactionCode: code)
        tx.slotId = slot
        return tx
    }

    func test_belegeEinesJahres() {
        let kauf = ausgabe("2026-12-01", 25, "Zwölfender GmbH", "Rechnung 7")
        let b = Zuviel.belege([
            ausgabe("2025-11-30", 5, nil, "Entgeltabschluss", code: "SWIFT:CHG;GVC:805"),
            ausgabe("2026-01-30", 5, nil, "Entgeltabschluss", code: "SWIFT:CHG;GVC:805"),
            ausgabe("2026-02-27", 5.5, nil, "Entgeltabschluss"),
            kauf, kauf, kauf,
        ], heute: heute)
        XCTAssertEqual(b.gebuehren.sorted(), [500, 550], "die von November 2025 ist über ein Jahr her")
        XCTAssertEqual(b.doppelt, [.init(name: "Zwölfender GmbH", datum: AbosForecast.parseDate("2026-12-01")!, cent: 5000)])
        XCTAssertEqual(b.ab, AbosForecast.parseDate("2025-12-10"))
    }

    func test_derselbeKaufAufZweiKontenIstNichtDoppelt() {
        let kaeufe = ["a", "b"].map { ausgabe("2026-12-01", 25, "Zwölfender GmbH", "Rechnung 7", slot: $0) }
        XCTAssertEqual(Zuviel.belege(kaeufe, heute: heute).doppelt, [])
    }

    /// Die Demo zeigt, was der Block kann: ein teureres Abo, eine doppelte Abbuchung und zwei Mobilfunkverträge.
    func test_demoHatEtwasZuZeigen() throws {
        var seed: UInt64 = 42
        let demo = FakeData.generateDemoTransactions(seed: &seed, days: TransactionsDatabase.demoHistorieTage, slotProfile: 0)
        let posten = SubscriptionDetector.detect(in: demo), teurer = Zuviel.teurer(posten)
        XCTAssertEqual(teurer.map(\.preis.imJahr), [7200])
        XCTAssertTrue(try XCTUnwrap(teurer.first).posten.displayName.hasPrefix("Netflix"))
        XCTAssertEqual(Zuviel.belege(demo).doppelt.map(\.cent), [7850])
        XCTAssertEqual(Zuviel.mehrere(posten).first { $0.art == .telefon }?.anzahl, 2)
        XCTAssertTrue(posten.contains { $0.cadence == .quarterly && $0.lastAmount == 41.70 }, "für „Was im Jahr kommt“")
        XCTAssertEqual(AttentionInboxDetector.detectSubscriptionIncrease(posten).count, 1)
    }

    /// Nur die allgemeine Regel, nur bei deutschen Anbietern, und nie „du hast Anspruch“.
    func test_kuendigungsrechtNurWoEsEinesGibt() throws {
        func text(_ zweck: String, _ glaeubiger: String? = "DE98ZZZ09999999999") -> String? {
            Zuviel.kuendigungsrecht(Regelbuchung(cent: -5000, zweck: zweck, glaeubigerID: glaeubiger))
        }
        XCTAssertTrue(try XCTUnwrap(text("Stadtwerke Abschlag")).contains("EnWG"))
        XCTAssertTrue(try XCTUnwrap(text("Vodafone Rechnung")).contains("TKG"))
        XCTAssertTrue(try XCTUnwrap(text("Hausratversicherung")).contains("VVG"))
        XCTAssertNil(text("Netflix"))
        XCTAssertNil(text("Techniker Krankenkasse"), "gesetzliche Kassen haben eigene Regeln")
        XCTAssertNil(text("Vodafone Rechnung", "AT"), "nur deutsche Anbieter")
        XCTAssertNil(text("Vodafone Rechnung", nil))
        for t in [text("Stadtwerke Abschlag"), text("Vodafone Rechnung"), text("Hausratversicherung")] { XCTAssertFalse(t?.contains("Anspruch") ?? true) }
    }

    /// Zwei Tage im Minus, der Rest nicht.
    func test_tageImMinus() {
        var k = Reichweite.Konto(buchungen: [], gebucht: [
            ausgabe("2026-11-10", 1, "Anfang GmbH", "Start"), ausgabe("2026-12-05", 200, "Zwölfender GmbH", "Rechnung 8"),
        ].compactMap(Reichweite.Buchung.init), liste: [], zuordnung: RecurringAssignments(), saldo: 100, heute: heute)
        XCTAssertEqual(Reichweite.lage(k).minus, .init(tage: 0, von: 30, dauerhaft: false))
        k.saldo = -100
        XCTAssertEqual(Reichweite.lage(k).minus, .init(tage: 5, von: 30, dauerhaft: false), "5. bis 9. Dezember")
        k.saldo = nil
        XCTAssertNil(Reichweite.lage(k).minus)
    }
}
