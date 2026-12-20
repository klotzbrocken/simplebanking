import GRDB
import XCTest
@testable import simplebanking

/// Die Fallnummern stehen im Lastenheft V2.2. Alle Namen sind erfunden.
@MainActor
final class HaendlernamenTests: XCTestCase {
    private typealias Buchung = TransactionsResponse.Transaction
    private let kurz = "CRV*Beispiel Stadtmet"
    private var ordner = URL(fileURLWithPath: "/")
    private var vorher: URL?
    private var alteRegeln: Any?

    override func setUpWithError() throws {
        ordner = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        vorher = CredentialsStore.baseDirectoryOverride
        CredentialsStore.baseDirectoryOverride = ordner
        alteRegeln = UserDefaults.standard.object(forKey: MerchantResolver.rulesStorageKey)
        UserDefaults.standard.removeObject(forKey: MerchantResolver.rulesStorageKey)
        Haendlernamen.verwerfen()
    }

    override func tearDown() {
        CredentialsStore.baseDirectoryOverride = vorher
        UserDefaults.standard.set(alteRegeln, forKey: MerchantResolver.rulesStorageKey)
        Haendlernamen.verwerfen()
        try? FileManager.default.removeItem(at: ordner)
    }

    private func buchung(_ roh: String, _ betrag: String = "-4,53", tag: String = "2026-12-01", status: String = "booked",
                         zweck: String = "Debitk. 1", code: String? = nil, mandat: String? = nil, storno: Bool? = nil,
                         ultimate: String? = nil) -> Buchung {
        var t = Buchung(bookingDate: tag, valueDate: tag, status: status, endToEndId: nil, amount: .init(currency: "EUR", amount: betrag),
                        creditor: .init(name: YaxiService.truncateName(roh), fullName: roh, iban: nil, bic: nil, ultimate: ultimate),
                        debtor: nil, remittanceInformation: [zweck], additionalInformation: nil, purposeCode: nil)
        (t.bankTransactionCode, t.mandateId, t.reversal) = (code, mandat, storno)
        return t
    }

    /// Schreibt wie ein Abruf und liefert die Zeilen aus der Datenbank, in derselben Reihenfolge.
    private func ablegen(_ b: Buchung..., konto: String = "a") throws -> [Buchung] {
        let ids = try TransactionsDatabase.upsert(transactions: b, slotId: konto)
        let alle = try TransactionsDatabase.loadUnifiedTransactions(slots: [konto], days: 3650)
        return try ids.map { id in try XCTUnwrap(alle.first { $0.dbTxId == id }) }
    }

    private func reichweite(_ name: String, _ t: Buchung) throws -> Haendlernamen.Reichweite {
        let s = Haendlernamen.stand(t.slotId ?? "")
        return s.reichweite(bis: try XCTUnwrap(s.geaendert(name, fuer: t, merken: true)), fuer: t, in: try Haendlernamen.passende(t))
    }

    private func merke(_ name: String, _ t: Buchung) throws {
        XCTAssertEqual(Haendlernamen.speichern(name, fuer: t, bestaetigt: try reichweite(name, t)), .gespeichert)
    }

    // A08 bis A10
    func testNurAusgehendeKartenzahlungen() {
        for t in [buchung(kurz), buchung(kurz, mandat: "NOTPROVIDED"), buchung("Muster Laden", zweck: "x", code: "ISO:PMNT/CCRD/POSD")] {
            XCTAssertTrue(t.istKartenkauf)
        }
        for t in [buchung(kurz, "4,53"), buchung(kurz, zweck: "Überweisung"), buchung(kurz, mandat: "M-1"), buchung(kurz, storno: true),
                  buchung(kurz, code: "ISO:PMNT/ICDT/ESCT"), buchung(kurz, code: "ISO:PMNT/CCRD/CWDL"), buchung("Muster Laden", zweck: "x")] {
            XCTAssertFalse(t.istKartenkauf)
        }
        var bunq = buchung("Beispiel Laden", zweck: "Beispiel Laden Berlin, DE")
        XCTAssertFalse(bunq.istKartenkauf)
        bunq = Buchung(bookingDate: bunq.bookingDate, valueDate: nil, status: "booked", endToEndId: nil, amount: bunq.amount, creditor: bunq.creditor,
                       debtor: .init(name: nil, iban: nil, bic: "BUNQNL2A"), remittanceInformation: bunq.remittanceInformation,
                       additionalInformation: nil, purposeCode: nil)
        XCTAssertEqual(bunq.haendlertext?.text, "Beispiel Laden")
    }

    // A05, A06, A17 bis A19, A38, A35
    func testNurDieseBuchung() throws {
        let b = try ablegen(buchung("Restaurant"), buchung("Restaurant", "-9,00"), buchung("PayPal Europe", "-8,00"),
                            buchung(kurz, "-2,00"), buchung(kurz, "-2,00"), buchung(kurz, "-3,00", status: "pending"))
        for t in b[3...] {
            XCTAssertEqual(Haendlernamen.lage(t)?.aenderbar, false)
            XCTAssertEqual(Haendlernamen.speichern("Theke", fuer: t, bestaetigt: nil), .fehler)
        }
        for t in b[...2] {
            XCTAssertEqual(Haendlernamen.lage(t)?.aenderbar, true)
            XCTAssertEqual(Haendlernamen.lage(t)?.merkbar, false)
            XCTAssertNil(Haendlernamen.stand("a").geaendert("Theke", fuer: t, merken: true))
        }
        XCTAssertEqual(Haendlernamen.speichern(" Theke ", fuer: b[0], bestaetigt: nil), .gespeichert)
        XCTAssertEqual(b.map(Haendlernamen.name), ["Theke", nil, nil, nil, nil, nil])
        XCTAssertTrue(Haendlernamen.stand("a").gemerkt.isEmpty, "Einzelnes wird nie von selbst zur Regel")
        // Ein neuer Abruf derselben Buchung lässt den Namen stehen.
        _ = try TransactionsDatabase.upsert(transactions: [buchung("Restaurant")], slotId: "a")
        XCTAssertEqual(Haendlernamen.name(b[0]), "Theke")
        XCTAssertTrue(Haendlernamen.zuruecknehmen(b[0]))
        XCTAssertEqual(Haendlernamen.stand("a").einzeln, [:])
    }

    func testAeltereImporteSchreibenDenStatusGross() throws {
        let b = try ablegen(buchung(kurz, status: "Booked"), buchung(kurz, "-2,00", status: "Pending"))
        XCTAssertEqual(b.map { Haendlernamen.lage($0)?.aenderbar }, [true, false])
        XCTAssertFalse(buchung(kurz, status: "canceled").istKartenkauf)
    }

    // A25 bis A28, A33 bis A37
    func testKontoregelUndReichweite() throws {
        let b = try ablegen(buchung(kurz, "-1,00"), buchung(kurz, "-2,00"), buchung(kurz, "-3,00"), buchung(kurz, "-4,00"), buchung("CRV*Beispiel Stadtmetzgerei"))
        let fremd = try ablegen(buchung(kurz, "-1,00"), konto: "b")[0]
        XCTAssertEqual(try reichweite("Metzger", b[0]), .init(diese: true, weitere: 3))
        XCTAssertEqual(Haendlernamen.speichern("Ausnahme", fuer: b[2], bestaetigt: nil), .gespeichert)
        XCTAssertEqual(try reichweite("Metzger", b[0]), .init(diese: true, weitere: 2))
        XCTAssertEqual(try reichweite("Metzger", b[2]), .init(diese: true, weitere: 3), "die offene Ausnahme zieht mit")
        try merke("Metzger", b[0])
        Haendlernamen.verwerfen()
        XCTAssertEqual((b + [fremd]).map(Haendlernamen.name), ["Metzger", "Metzger", "Ausnahme", "Metzger", nil, nil])
        let neu = try ablegen(buchung(kurz, "-5,00", tag: "2026-12-05"), buchung(kurz, "-6,00", tag: "2026-12-06", status: "pending"))
        XCTAssertEqual(neu.map(Haendlernamen.name), ["Metzger", "Metzger"])
        XCTAssertEqual(Haendlernamen.lage(b[2])?.danach, "Metzger")
        XCTAssertTrue(Haendlernamen.vergessen(try XCTUnwrap(b[0].haendlertext?.key), konto: "a"))
        XCTAssertEqual(b.map(Haendlernamen.name), [nil, nil, "Ausnahme", nil, nil])
        try merke("Metzger", b[0])
        XCTAssertTrue(Haendlernamen.vergessen(konto: "a"))
        XCTAssertEqual(b.map(Haendlernamen.name), [nil, nil, "Ausnahme", nil, nil])
    }

    // A19, E07
    func testDoppelteZaehlenNicht() throws {
        let b = try ablegen(buchung(kurz), buchung(kurz, "-2,00"), buchung(kurz, "-2,00"))
        XCTAssertEqual(try reichweite("Metzger", b[0]), .init(diese: true, weitere: 0))
        try merke("Metzger", b[0])
        XCTAssertEqual(b.map(Haendlernamen.name), ["Metzger", nil, nil])
    }

    // A30
    func testNeueBuchungWaehrendDerVorschau() throws {
        let b = try ablegen(buchung(kurz))[0], gesehen = try reichweite("Metzger", b)
        _ = try ablegen(buchung(kurz, "-7,00"))
        XCTAssertEqual(Haendlernamen.speichern("Metzger", fuer: b, bestaetigt: gesehen), .reichweiteGeaendert)
        XCTAssertNil(Haendlernamen.name(b))
    }

    // A32: Was du bisher über „Regeln verwalten“ oder einzeln korrigiert hast, gilt weiter.
    func testBisherigeRegelnGehenVor() throws {
        let b = try ablegen(buchung(kurz, "-1,00"), buchung(kurz, "-2,00"))
        try merke("Metzger", b[0])
        MerchantResolver.saveOverride(txID: try XCTUnwrap(b[1].dbTxId), slotId: "a", merchant: "Alte Korrektur")
        defer { MerchantResolver.removeOverride(txID: b[1].dbTxId ?? "", slotId: "a") }
        XCTAssertNil(Haendlernamen.name(b[1]))
        XCTAssertEqual(Haendlernamen.lage(b[1])?.name, "Alte Korrektur")
        XCTAssertEqual(Haendlernamen.speichern("Neu", fuer: b[1], bestaetigt: nil), .gespeichert)
        XCTAssertEqual(Haendlernamen.name(b[1]), "Neu")
        XCTAssertNotNil(MerchantResolver.saveRule(pattern: "Stadtmet", merchant: "Regelname", scope: .empfaenger))
        XCTAssertNil(Haendlernamen.name(b[0]))
        XCTAssertEqual(Haendlernamen.lage(b[0])?.eigeneRegel, true)
        XCTAssertEqual(Haendlernamen.lage(b[0])?.merkbar, false)
    }

    // A57, A59
    func testNurAnzeigeUndSucheAendernSich() throws {
        let b = try ablegen(buchung("CRV*REWE Markt"))[0]
        func zeile() throws -> Row? {
            try TransactionsDatabase.makeQueue().read { try Row.fetchOne($0, sql: "SELECT effective_merchant, normalized_merchant, kategorie, search_text, raw_json FROM transactions") }
        }
        let alt = try zeile(), abo = FixedCostsAnalyzer.merchantName(for: b)
        XCTAssertFalse(TransactionsViewModel.computeSearchIndexText(b).contains("markthalle"))
        try merke("Markthalle", b)
        for wort in ["markthalle", "rewe", "crv*rewe markt"] { XCTAssertTrue(TransactionsViewModel.computeSearchIndexText(b).contains(wort), wort) }
        XCTAssertEqual(try zeile(), alt)
        XCTAssertEqual(FixedCostsAnalyzer.merchantName(for: b), abo)
        XCTAssertTrue(Haendlernamen.vergessen(konto: "a"))
        XCTAssertFalse(TransactionsViewModel.computeSearchIndexText(b).contains("markthalle"))
    }

    // A53, A54
    func testUnlesbaresBleibtUndLoeschenLoescht() throws {
        let b = try ablegen(buchung(kurz))[0]
        func inhalt() throws -> Data? { try TransactionsDatabase.makeQueue().read { try Data.fetchOne($0, sql: "SELECT content FROM merchant_names") } }
        let kaputt = Data("kein JSON".utf8)
        try TransactionsDatabase.makeQueue().write { try $0.execute(sql: "INSERT INTO merchant_names VALUES ('a', ?)", arguments: [kaputt]) }
        Haendlernamen.verwerfen()
        XCTAssertEqual(Haendlernamen.lage(b)?.merkbar, false)
        XCTAssertEqual(Haendlernamen.speichern("Metzger", fuer: b, bestaetigt: .init(diese: true, weitere: 0)), .fehler)
        XCTAssertEqual(Haendlernamen.speichern("Metzger", fuer: b, bestaetigt: nil), .gespeichert)
        _ = try ablegen(buchung(kurz, "-9,00"))
        XCTAssertEqual(try inhalt(), kaputt)
        XCTAssertTrue(Haendlernamen.vergessen(konto: "a"))
        XCTAssertNil(try inhalt())
        XCTAssertEqual(Haendlernamen.name(b), "Metzger")
        try merke("Metzger", b)
        try TransactionsDatabase.deleteTransactions(forSlotId: "a")
        XCTAssertNil(try inhalt())
        XCTAssertNil(Haendlernamen.name(try ablegen(buchung(kurz))[0]))
        XCTAssertEqual(Haendlernamen.speichern("Weg", fuer: { var t = b; t.dbTxId = "fehlt"; return t }(), bestaetigt: nil), .fehler)
    }
}
