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
        for k in ["gemerkteKategorien", "gemerkteKategorien.demo", "haendlerOhneAntwort", "haendlerOhneAntwort.demo", "kiKategorien", "kiKategorien.demo", TransactionCategorizer.overridesStorageKey] {
            TransactionCategorizer.defaults.removeObject(forKey: k)
        }
        UserDefaults.standard.removeObject(forKey: AICategorizationService.enabledKey)
    }

    /// Mit Karte bei einem Laden, den keine Liste kennt: vermutet „Essen & Alltag“.
    private func einkauf(_ e2e: String, bei name: String = "Kramsladen Fabelow", betrag: String = "-12.30", text: String = "Kartenzahlung", zweck: String = "Einkauf") -> TransactionsResponse.Transaction {
        var tx = TransactionsResponse.Transaction(
            bookingDate: "2026-11-0\(e2e.count)", valueDate: nil, status: "booked", endToEndId: e2e,
            amount: .init(currency: "EUR", amount: betrag),
            creditor: .init(name: name, iban: nil, bic: nil), debtor: nil,
            remittanceInformation: [zweck], additionalInformation: text, purposeCode: nil)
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

    // MARK: - KI-Anbieter, wenn der Nutzer ihn einschaltet

    /// Steht für den Anbieter und merkt sich, was hinausging.
    private actor Anbieter {
        private(set) var fragen: [String] = []
        let antwort: @Sendable (Int) throws -> String
        init(_ antwort: @escaping @Sendable (Int) throws -> String) { self.antwort = antwort }
        func frage(_ text: String) throws -> String {
            fragen.append(text)
            return try antwort(fragen.count)
        }
    }

    private func schalteKI(_ an: Bool = true) { UserDefaults.standard.set(an, forKey: AICategorizationService.enabledKey) }

    private func frageKI(_ buchungen: [TransactionsResponse.Transaction], _ anbieter: Anbieter) async -> Int {
        await AICategorizationService.einordnen({ buchungen }) { try await anbieter.frage($0) }
    }

    func test_kiFragtNurWennEingeschaltet() async {
        let a = einkauf("a"), anbieter = Anbieter { _ in #"[{"id": 0, "category": "Freizeit"}]"# }
        var beantwortet = await frageKI([a], anbieter)
        XCTAssertEqual(beantwortet, 0)
        let demo = UserDefaults.standard.object(forKey: "demoMode")
        defer { UserDefaults.standard.set(demo, forKey: "demoMode") }
        schalteKI()
        UserDefaults.standard.set(true, forKey: "demoMode")
        beantwortet = await frageKI([a], anbieter)
        XCTAssertEqual(beantwortet, 0, "erfundene Buchungen gehen nicht hinaus")
        let fragen = await anbieter.fragen
        XCTAssertTrue(fragen.isEmpty)
    }

    func test_kiAntwortBleibtEineVermutung() async throws {
        schalteKI()
        let a = einkauf("a", zweck: "Kauf 4711 DE89 3704 0044 0532 0130 00"), b = einkauf("bb", betrag: "-99.00")
        let anbieter = Anbieter { _ in #"[{"id": 0, "category": "Freizeit"}]"# }
        let beantwortet = await frageKI([a, b, einkauf("ccc", bei: "REWE Markt"), einkauf("dddd", betrag: "20.00")], anbieter)
        XCTAssertEqual(beantwortet, 1, "ein Händler, nur Ausgaben, nur was die App nicht kennt")
        let gefragt = await anbieter.fragen
        let frage = try XCTUnwrap(gefragt.first)
        XCTAssertTrue(frage.contains("Kramsladen Fabelow"), frage)
        XCTAssertFalse(frage.contains("0532"), frage)
        XCTAssertFalse(frage.contains("REWE"), frage)

        for tx in [a, b] { XCTAssertEqual(einordnung(tx), .init(kategorie: .freizeit, beleg: .vermutet)) }
        // Die Fragerunde beginnt erst bei fünf Händlern.
        let weitere = (1...4).flatMap { i in ["a", "bb"].map { einkauf($0, bei: "Laden \(i) Fabelow") } }
        let runde = TransactionCategorizer.offeneHaendler([a, b] + weitere)
        XCTAssertEqual(runde.first { $0.buchung.creditor?.name == "Kramsladen Fabelow" }?.vorschlaege.first, .freizeit)
        _ = await frageKI([a, b], anbieter)
        let anzahl = await anbieter.fragen.count
        XCTAssertEqual(anzahl, 1, "je Händler nur einmal")

        schalteKI(false)
        XCTAssertEqual(einordnung(a), .init(kategorie: .essenAlltag, beleg: .vermutet), "aus heißt: wieder die Automatik")
        schalteKI()
        XCTAssertEqual(einordnung(a).kategorie, .freizeit)
        AssignmentRules.save([AssignmentRules.make(conditions: [.init(field: .empfaenger, op: .contains, value: "kramsladen")], setCategory: .gesundheit, recurring: nil)])
        XCTAssertEqual(einordnung(a), .init(kategorie: .gesundheit, beleg: .gewaehlt))
        AssignmentRules.save([])
        waehle(.shopping, a)
        XCTAssertEqual(einordnung(b), .init(kategorie: .shopping, beleg: .gemerkt), "die eigene Wahl geht vor")
    }

    /// Eine Kategorie, die es nicht gibt oder die keine Ausgabe sein kann, ändert nichts, und gefragt wird auch dann nur einmal.
    func test_kiErfindetKeineKategorie() async {
        schalteKI()
        let alle = ["a", "bb", "ccc"].map { einkauf($0, bei: "Laden \($0) Fabelow") }
        let anbieter = Anbieter { _ in #"[{"id": 0, "category": "Raumfahrt"}, {"id": 1, "category": "Gehalt"}, {"id": 2, "category": "unbekannt"}]"# }
        _ = await frageKI(alle, anbieter)
        for tx in alle { XCTAssertEqual(einordnung(tx), .init(kategorie: .essenAlltag, beleg: .vermutet)) }
        _ = await frageKI(alle, anbieter)
        let anzahl = await anbieter.fragen.count
        XCTAssertEqual(anzahl, 1)
    }

    /// Nach einem Fehler ist Schluss, das Beantwortete bleibt, und der nächste Abruf macht mit dem Rest weiter.
    func test_kiFehlerBrichtAb() async {
        schalteKI()
        struct Fehler: Error {}
        let alle = (10..<55).map { einkauf("a", bei: "Laden \($0) Fabelow") }
        let anbieter = Anbieter { nr in
            if nr == 2 { throw Fehler() }
            return #"[{"id": 0, "category": "Freizeit"}]"#
        }
        var beantwortet = await frageKI(alle, anbieter)
        XCTAssertEqual(beantwortet, 20)
        var anzahl = await anbieter.fragen.count
        XCTAssertEqual(anzahl, 2)
        beantwortet = await frageKI(alle, anbieter)
        XCTAssertEqual(beantwortet, 25)
        anzahl = await anbieter.fragen.count
        XCTAssertEqual(anzahl, 4)
    }

    func test_kiAntwortLesen() {
        XCTAssertEqual(AICategorizationService.antworten("```json\n[{\"id\": \"1\", \"category\": \"Freizeit\"}, {\"id\": 7, \"category\": \"Shopping\"}]\n```", anzahl: 2), ["", TransactionCategory.freizeit.rawValue])
        for unlesbar in ["", "Das weiß ich nicht.", "[]", "[1, 2]", "][", #"[{"id": 9, "category": "Freizeit"}]"#] { XCTAssertNil(AICategorizationService.antworten(unlesbar, anzahl: 2), unlesbar) }
    }

    func test_kiKenntDieUmbenannteKategorie() async {
        schalteKI()
        XCTAssertNil(Eigenkategorien.anlegen(name: "Hund", symbol: "pawprint"))
        defer { Eigenkategorien.loeschen(name: "Haustier") }
        XCTAssertTrue(AICategorizationService.auftrag.contains("\"Hund\""))
        let a = einkauf("a")
        _ = await frageKI([a], Anbieter { _ in #"[{"id": 0, "category": "Hund"}]"# })
        XCTAssertEqual(einordnung(a).kategorie.rawValue, "Hund")
        XCTAssertNil(Eigenkategorien.umbenennen(eigene: "Hund", auf: "Haustier"))
        XCTAssertEqual(einordnung(a).kategorie.rawValue, "Haustier")
    }

    // MARK: - Zusagen am Quelltext

    /// Die Automatik kommt ohne Netz aus. Einen KI-Anbieter fragt nur `AICategorizationService`, und nur auf Wunsch.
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
