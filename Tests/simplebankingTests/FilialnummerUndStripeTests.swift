import XCTest
@testable import simplebanking

// MARK: - Nummern vor dem Namen, Stripe als Abwickler, Rohdatensatz
//
// Gemeldet am 27.11.2026, alle Beispiele aus echten Buchungen:
// - „00956 McDonalds//Freudenberg/DE": Filialnummer vorn, Ort hinten. Derselbe Laden hieß
//   je Filiale anders und zerfiel in den Auswertungen in mehrere Händler.
// - Hinter „Stripe" stand nie der eigentliche Händler. Er steht im `ultimate` des
//   Empfängers (Kartenzahlung) oder im Verwendungszweck (Auszahlungen).

final class FilialnummerUndStripeTests: XCTestCase {

    private func name(_ empfaenger: String) -> String {
        MerchantResolver.resolve(empfaenger: empfaenger, absender: nil,
                                 verwendungszweck: nil, additionalInformation: nil,
                                 direction: .outgoing).effectiveMerchant
    }

    // MARK: Filialnummer

    func test_filialnummerUndOrtFallenWeg() {
        let a = name("00956 McDonalds//Freudenberg/DE")
        let b = name("01384 McDonalds//Berlin/DE")
        XCTAssertFalse(a.contains("00956"), a)
        XCTAssertFalse(a.contains("Freudenberg"), a)
        XCTAssertEqual(a, b, "dieselbe Kette, ein Name")
    }

    /// Eine Kette, ein Name, gleich wie die Bank sie schreibt.
    func test_mcdonaldsInAllenSchreibweisen() {
        let namen = Set(["00956 McDonalds//Freudenberg/DE", "00956 MCDONALDS", "McD 00956",
                         "McDonalds 27600956", "MCDONALDS"].map(name))
        XCTAssertEqual(namen, ["McDonalds"])
    }

    func test_nummerMitBindestrichFaelltWeg() {
        XCTAssertFalse(name("4008-11101 Dortmund//Dortmund/DE").contains("4008"))
        XCTAssertFalse(name("93000123 Berlin").contains("93000123"))
    }

    /// Hängt die Zahl am Wort, ist sie Teil des Namens.
    func test_zahlAmWortBleibt() {
        XCTAssertEqual(MerchantResolver.ohneFilialnummer("25hours Hotel"), "25hours Hotel")
        XCTAssertEqual(MerchantResolver.ohneFilialnummer("7eleven"), "7eleven")
        XCTAssertEqual(MerchantResolver.ohneFilialnummer("1&1 Telecom"), "1&1 Telecom")
    }

    /// Eine Marke, deren Name mit einer frei stehenden Zahl beginnt, behält sie.
    func test_markeMitZahlBleibt() {
        XCTAssertEqual(MerchantResolver.ohneFilialnummer("1822 direkt"), "1822 direkt")
    }

    /// Nur eine Zahl und sonst nichts: lieber die Zahl als gar kein Name.
    func test_nurEineZahlBleibt() {
        XCTAssertEqual(MerchantResolver.ohneFilialnummer("00956"), "00956")
    }

    // MARK: Stripe

    /// Kartenzahlung über Stripe: Der Laden steht im `ultimate`.
    func test_stripeKartenzahlungNimmtDenLetztlichenEmpfaenger() {
        let a = MerchantResolver.resolve(
            empfaenger: "Stripe", absender: "ISSUER",
            verwendungszweck: "2026-09-27T11:06      Debitk.34 2028-12",
            additionalInformation: "DIG. KARTE (APPLE PAY)",
            direction: .outgoing,
            empfaengerUltimate: "SMASHCALY.DE/SIEGEN/DE")
        XCTAssertEqual(a.effectiveMerchant.lowercased(), "smashcaly.de")
    }

    /// Auszahlung über Stripe: Der Auftraggeber steht im Verwendungszweck.
    func test_stripeAuszahlungNimmtDenVerwendungszweck() {
        let a = MerchantResolver.resolve(
            empfaenger: "MAIK KLOTZ", absender: "STRIPE",
            verwendungszweck: "GUMROAD",
            additionalInformation: "GUTSCHR. UEBERWEISUNG",
            direction: .incoming)
        XCTAssertEqual(a.effectiveMerchant, "Gumroad")
    }

    /// Steht nirgends etwas Brauchbares, bleibt es bei Stripe statt Kartendaten.
    func test_stripeOhneHinweisBleibtStripe() {
        let a = MerchantResolver.resolve(
            empfaenger: "Stripe", absender: nil,
            verwendungszweck: "2026-09-27T11:06      Debitk.34 2028-12",
            additionalInformation: nil, direction: .outgoing)
        XCTAssertEqual(a.effectiveMerchant, "Stripe")
    }

    // MARK: Rohdatensatz

    func test_rohdatensatzZeigtAlleFelder() {
        let tx = TransactionsResponse.Transaction(
            bookingDate: "2026-09-28", valueDate: "2026-09-28", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-30,26"),
            creditor: TransactionsResponse.Party(name: "Stripe", fullName: "Stripe", iban: nil, bic: "CITIDEFF"),
            debtor: nil, remittanceInformation: ["2026-09-27T11:06 Debitk.34 2028-12"],
            additionalInformation: "DIG. KARTE (APPLE PAY)", purposeCode: "IDCP")
        let roh = tx.rohdatensatz
        XCTAssertTrue(roh.contains("\"name\" : \"Stripe\""), roh)
        XCTAssertTrue(roh.contains("Debitk.34"), roh)
        XCTAssertTrue(roh.contains("IDCP"), roh)
    }
}

import GRDB

// MARK: - Neuberechnung der gespeicherten Händlernamen

/// Bis 2.3.1 reichte die Neuberechnung die einzige IBAN-Spalte für Empfänger **und**
/// Absender durch. Bei einem Eingang ist das die eigene IBAN, und jeder Absender galt als
/// eigenes Konto: Gemessen am 27.11.2026 standen Überweisungen von Privatpersonen und
/// Kunden in der Spalte als „Sparkasse Siegen". CLI und MCP lesen diese Spalte.
final class HaendlerNeuberechnungTests: XCTestCase {

    private let eigeneIban = "DE83460500010001808336"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([(slotId: "spk", iban: eigeneIban, inhaber: "Maik Klotz")])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    func test_eingangBehaeltDenAbsender() throws {
        let queue = try DatabaseQueue()
        try TransactionsDatabase.migrator.migrate(queue)
        let roh = """
            {"bookingDate":"2026-10-01","valueDate":"2026-10-01","status":"booked",
             "amount":{"amount":"33,00","currency":"EUR"},
             "creditor":{"name":"Maik Klotz","iban":"\(eigeneIban)"},
             "debtor":{"name":"Jule Klotz","iban":"DE02120300000000202051"},
             "remittanceInformation":["Danke"]}
            """
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO transactions (tx_id, slot_id, datum, buchungsdatum, betrag, empfaenger,
                                          absender, iban, verwendungszweck, raw_json, updated_at)
                VALUES ('t1', 'spk', '2026-10-01', '2026-10-01', 33.0, 'Maik Klotz', 'Jule Klotz',
                        ?, 'Danke', ?, '2026-10-01')
                """, arguments: [eigeneIban, roh])
            try TransactionsDatabase.backfillMerchantColumns(db: db)
        }
        let name = try queue.read { db in
            try String.fetchOne(db, sql: "SELECT effective_merchant FROM transactions WHERE tx_id = 't1'")
        }
        XCTAssertEqual(name, "Jule Klotz")
    }
}
