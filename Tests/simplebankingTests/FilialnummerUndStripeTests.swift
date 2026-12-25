import XCTest
@testable import simplebanking

// MARK: - Nummern vor dem Namen, Stripe als Abwickler, Rohdatensatz
//
// Gemeldet am 27.11.2026. Die Beispiele sind erfunden, nur der Aufbau ist der der Banken:
// - „01234 McDonalds//Musterstadt/DE": Filialnummer vorn, Ort hinten. Derselbe Laden hieß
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
        let a = name("01234 McDonalds//Musterstadt/DE")
        let b = name("05678 McDonalds//Beispielort/DE")
        XCTAssertFalse(a.contains("01234"), a)
        XCTAssertFalse(a.contains("Musterstadt"), a)
        XCTAssertEqual(a, b, "dieselbe Kette, ein Name")
    }

    /// Eine Kette, ein Name, gleich wie die Bank sie schreibt.
    func test_mcdonaldsInAllenSchreibweisen() {
        let namen = Set(["01234 McDonalds//Musterstadt/DE", "01234 MCDONALDS", "McD 01234",
                         "McDonalds 12345678", "MCDONALDS"].map(name))
        XCTAssertEqual(namen, ["McDonalds"])
    }

    func test_nummerMitBindestrichFaelltWeg() {
        XCTAssertFalse(name("1234-56789 Musterstadt//Musterstadt/DE").contains("1234"))
        XCTAssertFalse(name("12345678 Beispielort").contains("12345678"))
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
        XCTAssertEqual(MerchantResolver.ohneFilialnummer("01234"), "01234")
    }

    // MARK: Stripe

    /// Kartenzahlung über Stripe: Der Laden steht im `ultimate`.
    func test_stripeKartenzahlungNimmtDenLetztlichenEmpfaenger() {
        let a = MerchantResolver.resolve(
            empfaenger: "Stripe", absender: "ISSUER",
            verwendungszweck: "2026-01-05T10:00      Debitk.1 2030-01",
            additionalInformation: "DIG. KARTE (APPLE PAY)",
            direction: .outgoing,
            empfaengerUltimate: "MUSTERBURGER.DE/MUSTERSTADT/DE")
        XCTAssertEqual(a.effectiveMerchant.lowercased(), "musterburger.de")
    }

    /// Auszahlung über Stripe: Der Auftraggeber steht im Verwendungszweck.
    func test_stripeAuszahlungNimmtDenVerwendungszweck() {
        let a = MerchantResolver.resolve(
            empfaenger: "KARL MUSTERMANN", absender: "STRIPE",
            verwendungszweck: "MUSTERSHOP",
            additionalInformation: "GUTSCHR. UEBERWEISUNG",
            direction: .incoming)
        XCTAssertEqual(a.effectiveMerchant, "Mustershop")
    }

    /// Steht nirgends etwas Brauchbares, bleibt es bei Stripe statt Kartendaten.
    func test_stripeOhneHinweisBleibtStripe() {
        let a = MerchantResolver.resolve(
            empfaenger: "Stripe", absender: nil,
            verwendungszweck: "2026-01-05T10:00      Debitk.1 2030-01",
            additionalInformation: nil, direction: .outgoing)
        XCTAssertEqual(a.effectiveMerchant, "Stripe")
    }

    // MARK: Rohdatensatz

    func test_rohdatensatzZeigtAlleFelder() {
        let tx = TransactionsResponse.Transaction(
            bookingDate: "2026-01-05", valueDate: "2026-01-05", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-12,34"),
            creditor: TransactionsResponse.Party(name: "Stripe", fullName: "Stripe", iban: nil, bic: "CITIDEFF"),
            debtor: nil, remittanceInformation: ["2026-01-05T10:00 Debitk.1 2030-01"],
            additionalInformation: "DIG. KARTE (APPLE PAY)", purposeCode: "IDCP")
        let roh = tx.rohdatensatz
        XCTAssertTrue(roh.contains("\"name\" : \"Stripe\""), roh)
        XCTAssertTrue(roh.contains("Debitk.1"), roh)
        XCTAssertTrue(roh.contains("IDCP"), roh)
    }
}

import GRDB

// MARK: - Neuberechnung der gespeicherten Händlernamen

/// Bis 2.3.1 reichte die Neuberechnung die einzige IBAN-Spalte für Empfänger **und**
/// Absender durch. Bei einem Eingang ist das die eigene IBAN, und jeder Absender galt als
/// eigenes Konto: Überweisungen von anderen standen in der Spalte unter dem Namen der
/// eigenen Bank. CLI und MCP lesen diese Spalte.
final class HaendlerNeuberechnungTests: XCTestCase {

    private let eigeneIban = "DE73460500010001234567"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([(slotId: "spk", iban: eigeneIban, inhaber: "Karl Mustermann")])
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
             "amount":{"amount":"12,34","currency":"EUR"},
             "creditor":{"name":"Karl Mustermann","iban":"\(eigeneIban)"},
             "debtor":{"name":"Erika Mustermann","iban":"DE02120300000000202051"},
             "remittanceInformation":["Danke"]}
            """
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO transactions (tx_id, slot_id, datum, buchungsdatum, betrag, empfaenger,
                                          absender, iban, verwendungszweck, raw_json, updated_at)
                VALUES ('t1', 'spk', '2026-10-01', '2026-10-01', 12.34, 'Karl Mustermann', 'Erika Mustermann',
                        ?, 'Danke', ?, '2026-10-01')
                """, arguments: [eigeneIban, roh])
            try TransactionsDatabase.backfillMerchantColumns(db: db)
        }
        let name = try queue.read { db in
            try String.fetchOne(db, sql: "SELECT effective_merchant FROM transactions WHERE tx_id = 't1'")
        }
        XCTAssertEqual(name, "Erika Mustermann")
    }
}
