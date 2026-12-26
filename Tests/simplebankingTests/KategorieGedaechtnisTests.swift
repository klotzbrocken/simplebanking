import XCTest
@testable import simplebanking

/// Eine Korrektur gilt für den Händler, und keine von Hand gesetzte Kategorie ändert sich dabei. Die Schlüssel prüft `FragerundeTests`.
final class KategorieGedaechtnisTests: XCTestCase {
    private let slot = "test-gedaechtnis"
    private var regeln: Data?

    override func setUp() {
        regeln = UserDefaults.standard.data(forKey: AssignmentRules.storageKey)
        AssignmentRules.save([])
    }

    override func tearDown() {
        UserDefaults.standard.set(regeln, forKey: AssignmentRules.storageKey)
        for k in ["gemerkteKategorien", "gemerkteKategorien.demo", "haendlerOhneAntwort", "haendlerOhneAntwort.demo", TransactionCategorizer.overridesStorageKey] {
            TransactionCategorizer.defaults.removeObject(forKey: k)
        }
    }

    /// Mit Karte bei einem Laden, den keine Liste kennt: vermutet „Essen & Alltag“.
    private func einkauf(_ e2e: String, bei name: String = "Kramsladen Fabelow", betrag: String = "-12.30", text: String = "Kartenzahlung") -> TransactionsResponse.Transaction {
        var tx = TransactionsResponse.Transaction(
            bookingDate: "2026-11-0\(e2e.count)", valueDate: nil, status: "booked", endToEndId: e2e,
            amount: .init(currency: "EUR", amount: betrag),
            creditor: .init(name: name, iban: nil, bic: nil), debtor: nil,
            remittanceInformation: ["Einkauf"], additionalInformation: text, purposeCode: nil)
        tx.slotId = slot
        return tx
    }

    private func einordnung(_ tx: TransactionsResponse.Transaction) -> TransactionCategorizer.Einordnung { TransactionCategorizer.einordnung(tx) }
    private func waehle(_ k: TransactionCategory, _ tx: TransactionsResponse.Transaction, immer: Bool = true, vorher: TransactionCategory? = nil) {
        TransactionCategorizer.waehle(k, fuer: tx, immer: immer, vorher: vorher)
    }

    func test_eineWahlGiltFuerAlleBuchungenDesHaendlers() {
        let a = einkauf("a"), b = einkauf("bb", betrag: "-99.00")
        XCTAssertEqual(einordnung(a), .init(kategorie: .essenAlltag, beleg: .vermutet))
        waehle(.shopping, a)
        XCTAssertEqual(einordnung(a), .init(kategorie: .shopping, beleg: .gemerkt))
        XCTAssertEqual(einordnung(b), .init(kategorie: .shopping, beleg: .gemerkt))
        XCTAssertFalse(TransactionCategorizer.hasOverride(txID: a.anreicherungsSchluessel, slotId: slot))
        XCTAssertEqual(einordnung(einkauf("ccc", bei: "Wollstube Fabelow")).beleg, .vermutet, "andere Händler nicht")
        TransactionCategorizer.zurueck(b)
        XCTAssertEqual(einordnung(a).beleg, .vermutet)
        XCTAssertTrue(TransactionCategorizer.gemerkte.isEmpty)
    }

    /// Die Abnahme der Stufe: Was von Hand gesetzt ist, bleibt.
    func test_keineGesetzteKategorieAendertSich() {
        let einzeln = einkauf("a"), mitRegel = einkauf("bb"), sonst = einkauf("ccc")
        waehle(.gesundheit, einzeln, immer: false)
        waehle(.shopping, sonst)
        XCTAssertEqual(einordnung(einzeln), .init(kategorie: .gesundheit, beleg: .gewaehlt))
        XCTAssertEqual(einordnung(sonst).kategorie, .shopping)
        AssignmentRules.save([AssignmentRules.make(conditions: [.init(field: .empfaenger, op: .contains, value: "kramsladen")], setCategory: .freizeit, recurring: nil)])
        XCTAssertEqual(einordnung(einzeln).kategorie, .gesundheit, "die Wahl für diese Buchung schlägt auch die Regel")
        XCTAssertEqual(einordnung(mitRegel), .init(kategorie: .freizeit, beleg: .gewaehlt), "die Regel schlägt den gemerkten Händler")
    }

    /// Erst versehentlich für alle, dann doch nur für diese: Was vorher für den Händler galt, gilt wieder.
    func test_nurDieseStelltDieFruehereWahlWiederHer() {
        let a = einkauf("a"), b = einkauf("bb")
        waehle(.shopping, b)
        let vorher = TransactionCategorizer.gemerkt(a)
        waehle(.freizeit, a, vorher: vorher)
        XCTAssertEqual(einordnung(b).kategorie, .freizeit)
        waehle(.freizeit, a, immer: false, vorher: vorher)
        XCTAssertEqual(einordnung(a), .init(kategorie: .freizeit, beleg: .gewaehlt))
        XCTAssertEqual(einordnung(b).kategorie, .shopping)
        // Der Weg zurück nimmt erst die Wahl für diese Buchung, dann die für den Händler.
        TransactionCategorizer.zurueck(a)
        XCTAssertEqual(einordnung(a).kategorie, .shopping)
        TransactionCategorizer.zurueck(a)
        XCTAssertEqual(einordnung(a).beleg, .vermutet)
    }

    /// „Stimmt so“: dieselbe Kategorie, aber ohne Fragezeichen.
    func test_bestaetigteVermutung() {
        let a = einkauf("a"), b = einkauf("bb")
        waehle(.essenAlltag, a, immer: false)
        XCTAssertEqual(einordnung(a).beleg, .gewaehlt)
        XCTAssertEqual(einordnung(b).beleg, .vermutet)
        waehle(.essenAlltag, a)
        XCTAssertEqual(einordnung(b).beleg, .gemerkt)
    }

    /// Was die Automatik sicher weiß, muss sich die App nicht merken. Sonst gälte es noch, wenn die Liste besser wird.
    func test_zurueckZurAutomatikDurchWahl() {
        let rewe = einkauf("a", bei: "REWE Markt")
        XCTAssertEqual(einordnung(rewe), .init(kategorie: .essenAlltag, beleg: .erkannt))
        waehle(.freizeit, rewe)
        XCTAssertEqual(einordnung(rewe).beleg, .gemerkt)
        waehle(.essenAlltag, rewe)
        XCTAssertEqual(einordnung(rewe).beleg, .erkannt)
        XCTAssertTrue(TransactionCategorizer.gemerkte.isEmpty)
    }

    /// Ohne Händler gilt jede Wahl nur für diese Buchung.
    func test_ohneHaendlerWirdNichtsGemerkt() {
        let a = einkauf("a", bei: "PayPal Europe"), b = einkauf("bb", bei: "PayPal Europe")
        XCTAssertNil(TransactionCategorizer.haendlerschluessel(a))
        waehle(.freizeit, a)
        XCTAssertTrue(TransactionCategorizer.gemerkte.isEmpty)
        XCTAssertEqual(einordnung(a), .init(kategorie: .freizeit, beleg: .gewaehlt))
        XCTAssertNotEqual(einordnung(b).kategorie, .freizeit)
    }

    func test_bargeldGiltFuerAlleAutomaten() {
        waehle(.freizeit, einkauf("a", bei: "Musterbank", text: "Bargeldauszahlung"))
        XCTAssertEqual(einordnung(einkauf("bb", bei: "Beispielkasse", text: "Bargeldauszahlung")), .init(kategorie: .freizeit, beleg: .gemerkt))
        XCTAssertEqual(einordnung(einkauf("ccc", bei: "Musterbank")).beleg, .vermutet)
    }

    func test_eigeneKategorieUmbenanntUndGeloescht() {
        XCTAssertNil(Eigenkategorien.anlegen(name: "Hund", symbol: "pawprint"))
        defer { Eigenkategorien.loeschen(name: "Haustier") }
        let a = einkauf("a")
        waehle(TransactionCategory(rawValue: "Hund"), a)
        XCTAssertNil(Eigenkategorien.umbenennen(eigene: "Hund", auf: "Haustier"))
        XCTAssertEqual(einordnung(a).kategorie.rawValue, "Haustier")
        Eigenkategorien.loeschen(name: "Haustier")
        XCTAssertEqual(einordnung(a).beleg, .vermutet, "ohne die Kategorie gilt wieder die Automatik")
    }

    /// Ein neuer Name für den Händler verliert die Kategorie nicht.
    func test_umbenannterHaendlerBehaeltSeineKategorie() {
        let a = einkauf("a")
        waehle(.shopping, a)
        let regel = MerchantResolver.saveRule(pattern: "kramsladen", merchant: "Lieblingsladen", scope: .empfaenger, matchType: .contains)
        defer { _ = regel; for r in MerchantResolver.userRules() where r.merchant == "Lieblingsladen" { _ = MerchantResolver.removeRule(id: r.id) } }
        XCTAssertEqual(MerchantResolver.resolve(transaction: a).effectiveMerchant, "Lieblingsladen")
        XCTAssertEqual(einordnung(a), .init(kategorie: .shopping, beleg: .gemerkt))
        TransactionCategorizer.zurueck(a)
        XCTAssertEqual(einordnung(a).beleg, .vermutet, "auch unter dem alten Namen vergessen")
    }

    // MARK: - Zehn Händler

    func test_antwortenDerFragerunde() throws {
        let alle = (1...6).flatMap { i in ["a", "bb"].map { einkauf($0, bei: "Laden \(i) Fabelow", betrag: "-\(i).50") } }
        let fragen = TransactionCategorizer.offeneHaendler(alle + [einkauf("a", bei: "REWE Markt")])
        XCTAssertEqual(fragen.count, 6)
        let erste = try XCTUnwrap(fragen.first)
        XCTAssertEqual(erste.anzahl, 2)
        XCTAssertEqual(erste.buchung.bookingDate, "2026-11-02")
        XCTAssertEqual(erste.vorschlaege.first, .essenAlltag)

        TransactionCategorizer.antworte(erste, .kategorie(.freizeit))
        XCTAssertEqual(alle.count { einordnung($0).kategorie == .freizeit }, 2)
        XCTAssertEqual(TransactionCategorizer.offeneHaendler(alle).count, 5)
        TransactionCategorizer.antworte(erste, .unbekannt)
        XCTAssertEqual(alle.count { einordnung($0).kategorie == .freizeit }, 0)
        XCTAssertFalse(TransactionCategorizer.offeneHaendler(alle).contains { $0.id == erste.id }, "fragt nie wieder")
        TransactionCategorizer.antworte(erste, nil)
        XCTAssertEqual(TransactionCategorizer.offeneHaendler(alle).count, 6)
    }

    // MARK: - Zusagen am Quelltext

    /// Kategorien entstehen auf dem Mac. Bis 2.5.2 konnte ein KI-Anbieter sie vergeben.
    func test_einordnenBrauchtKeinNetz() throws {
        for datei in ["Zahlungsart", "Kategorieregeln", "Haendlerschluessel", "Fragerunde", "Erstattungen", "Faelligkeit", "MerchantNames", "Saldoauswahl", "Vorschau", "Eingaenge", "Hinweisregeln",
                      "TransactionCategorizer", "Fragerundenblatt"] {
            let quelle = Quelltext.ohneKommentare(try Quelltext.datei("\(datei).swift"))
            for wort in ["URLSession", "URLRequest", "NWConnection", "AIProvider"] { XCTAssertFalse(quelle.contains(wort), "\(datei): \(wort)") }
        }
        // Und niemand sonst schreibt eine Kategorie aus einer KI-Antwort in die Datenbank.
        for datei in try FileManager.default.subpathsOfDirectory(atPath: Quelltext.verzeichnis.path) where datei.hasSuffix(".swift") {
            let quelle = Quelltext.ohneKommentare(try Quelltext.datei(datei))
            XCTAssertFalse(quelle.contains("AIProviderService.complete") && quelle.contains("updateKategorie"), datei)
        }
    }
}
