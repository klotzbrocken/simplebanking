import XCTest
@testable import simplebanking

/// Dieselbe Frage, dieselbe Antwort: Balancebar, Kalender, Monatsbericht, Filter der Umsatzliste und „Abos & Verträge"
/// nennen für dasselbe Konto dieselben Summen. Alle Daten sind erfunden.
final class GleicheFrageTests: XCTestCase {

    private let ich = "Karl Mustermann", giro = "DE73460500010001234567", zweites = "DE65500240242345678912", broker = "DE74110101018912345678"
    private let kalender = Calendar.current

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: RecurringAssignments.storageKey)
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: giro, inhaber: ich), (slotId: "b", iban: zweites, inhaber: ich)])
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: RecurringAssignments.storageKey)
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private typealias Buchung = TransactionsResponse.Transaction

    /// Zwei Konten über sieben Monate: Gehalt, Verträge, Sparrate, Übertrag, Einkäufe. Beide haben dasselbe Abo.
    private var buchungen: [Buchung] {
        let heute = kalender.startOfDay(for: Date())
        func reihe(_ konto: String, tag: Int, _ fest: Double, _ name: String, iban: String, zweck: String,
                   einkauf: [(tag: Int, betrag: Double)] = []) -> [Buchung] {
            (-6...0).compactMap { m in
                let (tag, betrag) = einkauf.isEmpty ? (tag, fest) : einkauf[m + 6]
                let datum = kalender.termin(tag, monate: m, nach: heute)
                guard datum < heute else { return nil }
                let partei = TransactionsResponse.Party(name: name, fullName: name, iban: iban, bic: nil)
                let selbst = TransactionsResponse.Party(name: ich, fullName: ich, iban: konto == "a" ? giro : zweites, bic: nil)
                var t = Buchung(
                    bookingDate: AbosForecast.dayKey(datum), valueDate: AbosForecast.dayKey(datum), status: "booked", endToEndId: nil,
                    amount: .init(currency: "EUR", amount: String(format: "%.2f", betrag)),
                    creditor: betrag < 0 ? partei : selbst, debtor: betrag > 0 ? partei : selbst,
                    remittanceInformation: [zweck], additionalInformation: nil, purposeCode: nil)
                t.slotId = konto
                t.dbTxId = TransactionRecord.fingerprint(for: t)
                return t
            }
        }
        return reihe("a", tag: 1, 3000, "Beispiel GmbH", iban: "DE02120300000000202051", zweck: "Gehalt")
            + reihe("a", tag: 2, -800, ich, iban: zweites, zweck: "Haushaltsgeld")
            + reihe("b", tag: 2, 800, ich, iban: giro, zweck: "Haushaltsgeld")
            + reihe("a", tag: 3, -100, ich, iban: broker, zweck: "BISON App")
            + reihe("a", tag: 4, -13.99, "Netflix", iban: "DE02500105170137075030", zweck: "Netflix Abo")
            + reihe("b", tag: 4, -13.99, "Netflix", iban: "DE02500105170137075030", zweck: "Netflix Abo")
            + reihe("a", tag: 5, -82, "Stadtwerke Muster", iban: "DE02500105170137075030", zweck: "Strom Abschlag")
            + reihe("a", tag: 0, 0, "Markthalle Muster", iban: "DE02120300000000202051", zweck: "Einkauf",
                    einkauf: [(9, -41.10), (27, -87.65), (3, -12.30), (22, -140), (12, -23.95), (19, -61.40), (6, -35.05)])
            + reihe("b", tag: 0, 0, "Kino Muster", iban: "DE02120300000000202051", zweck: "Karten",
                    einkauf: [(24, -31), (2, -9.50), (18, -58.25), (11, -17), (28, -44.90), (7, -23.75), (15, -12)])
    }

    /// Der letzte volle Monat.
    private let monat = ReportMonth.current.previous

    private func cent(_ betrag: Double) -> Int { Int((betrag * 100).rounded()) }
    private func cent(_ betrag: Decimal) -> Int { cent(NSDecimalNumber(decimal: betrag).doubleValue) }

    /// Ein Konto und „Alle Konten“, je mit seinen Buchungen.
    private var sichten: [(name: String, txs: [Buchung], alle: Bool)] {
        [("Konto a", buchungen.filter { $0.slotId == "a" }, false), ("Konto b", buchungen.filter { $0.slotId == "b" }, false),
         ("Alle Konten", buchungen, true)]
    }

    private func bericht(_ s: (name: String, txs: [Buchung], alle: Bool)) -> MonthlyReport {
        MonthlyReportBuilder().build(
            slot: BankSlot(id: "test", iban: "", displayName: "Testkonto", logoId: nil), month: monat,
            transactions: monat.filter(s.txs), previousMonth: monat.previous.filter(s.txs), allTransactions: s.txs, ohneUmbuchungen: s.alle)
    }

    /// „Was habe ich im letzten Monat eingenommen und ausgegeben?“
    func test_monatssumme() throws {
        let zuordnung = RecurringAssignments.current()
        var ausgaben: [Int] = []
        for s in sichten {
            let sparen = EinAusDaten.sparKennungen(liste: Verpflichtungen.jeKonto(s.txs, zuordnung: zuordnung).flatMap { $0 }, zuordnung: zuordnung)
            let bar = try XCTUnwrap(EinAusDaten.monate(buchungen: s.txs, sparKennungen: sparen, ohneUmbuchungen: s.alle, anzahl: 2).first)
            let imKalender = CalendarHeatmapView.ladung(s.txs, ohneUmbuchungen: s.alle).records.filter { $0.buchungsdatum.hasPrefix(monat.id) }.map(\.betrag)
            let b = bericht(s)
            XCTAssertEqual(cent(imKalender.filter { $0 > 0 }.reduce(0, +)), cent(bar.einnahmen), s.name)
            XCTAssertEqual(cent(-imKalender.filter { $0 < 0 }.reduce(0, +)), cent(bar.ausgaben), s.name)
            XCTAssertEqual([cent(b.summary.incomeTotal), cent(-b.summary.expenseTotal)], [cent(bar.einnahmen), cent(bar.ausgaben)], s.name)
            XCTAssertEqual(cent(b.categories.reduce(0) { $0 + $1.amount }), cent(bar.ausgaben), s.name)
            // `sb summary` und die KI-Anbindung lassen weg, was der Schnappschuss der App nennt.
            let grund = MCPSchnappschuss.nichtGezaehlt(s.txs, sparKennungen: sparen)
            let cli = s.txs.filter { ($0.bookingDate ?? "").hasPrefix(monat.id) }.filter { tx in
                tx.dbTxId.flatMap { grund[$0] }.map { $0 == "own_transfer" && !s.alle } ?? true
            }.map(\.parsedAmount)
            XCTAssertEqual([cent(cli.filter { $0 > 0 }.reduce(0, +)), cent(-cli.filter { $0 < 0 }.reduce(0, +))],
                           [cent(bar.einnahmen), cent(bar.ausgaben)], s.name)
            ausgaben.append(cent(bar.ausgaben))
        }
        // Ohne Gespartes. Dazu zählt der monatliche Übertrag aufs eigene Konto, in „Abos & Verträge“ steht er unter „Sparen“.
        XCTAssertEqual(ausgaben, [1399 + 8200 + 6140, 1399 + 2375, 1399 + 8200 + 6140 + 1399 + 2375])
    }

    /// „Was haben mich meine Verträge im letzten Monat gekostet?“
    func test_fixkostenImMonat() {
        let zuordnung = RecurringAssignments.current()
        for (s, soll) in zip(sichten, [1399 + 8200, 1399, 1399 + 8200 + 1399]) {
            let b = bericht(s), ladung = CalendarHeatmapView.ladung(s.txs, ohneUmbuchungen: s.alle)
            let filter = TransactionsViewModel.vertragsbuchungen(s.txs)
            let ausListe = s.txs.filter {
                ($0.bookingDate ?? "").hasPrefix(monat.id)
                    && filter[TransactionRecord.fingerprint(for: $0)].map(Verpflichtungen.fixkostenReiter.contains) == true
            }
            let aboKalender = AbosForecast.charges(Verpflichtungen.jeKonto(s.txs, zuordnung: zuordnung), zuordnung: zuordnung)
                .filter { !$0.isForecast && !$0.sparen && AbosForecast.dayKey($0.date).hasPrefix(monat.id) }
            XCTAssertEqual(cent(b.recurring.reduce(0) { $0 + $1.amount }), soll, "Bericht, \(s.name)")
            XCTAssertEqual(cent(-ladung.records.filter { ladung.fixkosten.contains($0.txID) && $0.buchungsdatum.hasPrefix(monat.id) }
                .reduce(0) { $0 + $1.betrag }), soll, "Kalender, \(s.name)")
            XCTAssertEqual(cent(-ausListe.reduce(0) { $0 + $1.parsedAmount }), soll, "Filter, \(s.name)")
            XCTAssertEqual(cent(-aboKalender.reduce(0) { $0 + $1.amount }), soll, "Abo-Kalender, \(s.name)")
        }
    }

    /// „Was geht bis zum Gehalt noch ab?“ Der Kalender in „Abos & Verträge“ zeigt dieselben Termine wie „Fixkosten offen“.
    func test_offeneFixkosten() {
        let zuordnung = RecurringAssignments.current(), heute = Date()
        let listen = Verpflichtungen.jeKonto(buchungen, zuordnung: zuordnung)
        for tage in [10, 20, 31] {
            let gehalt = kalender.startOfDay(for: heute.addingTimeInterval(Double(tage) * 86400))
            let offen = listen.map { LeftToPayCalculator.offen(kandidaten: $0, zuordnung: zuordnung, gehaltAm: gehalt, heute: heute) }
            let kommt = AbosForecast.charges(listen, zuordnung: zuordnung, heute: heute).filter { $0.isForecast && $0.date < gehalt }
            XCTAssertEqual(cent(-kommt.filter { !$0.sparen }.reduce(0) { $0 + $1.amount }), cent(offen.reduce(0) { $0 + $1.kosten }), "\(tage) Tage")
        }
    }

    /// Mit Vorgemerktem: Es ist erwartet, nicht gebucht, und steht nur einmal im Kalender. Der Bericht sagt, dass es fehlt.
    func test_vorgemerktes() throws {
        let heute = Date(), zuordnung = RecurringAssignments.current()
        var strom = try XCTUnwrap(buchungen.last { $0.creditor?.name == "Stadtwerke Muster" })
        strom = Buchung(bookingDate: AbosForecast.dayKey(heute), valueDate: AbosForecast.dayKey(heute), status: "pending", endToEndId: nil,
                        amount: strom.amount, creditor: strom.creditor, debtor: strom.debtor, remittanceInformation: ["Kartenzahlung"],
                        additionalInformation: nil, purposeCode: nil)
        strom.slotId = "a"
        let txs = buchungen.filter { $0.slotId == "a" } + [strom]
        let charges = AbosForecast.charges(Verpflichtungen.jeKonto(txs, zuordnung: zuordnung), zuordnung: zuordnung, heute: heute)
        XCTAssertFalse(charges.contains { !$0.isForecast && kalender.isDate($0.date, inSameDayAs: heute) })
        let dieser = ReportMonth.current
        let b = MonthlyReportBuilder().build(
            slot: BankSlot(id: "test", iban: "", displayName: "Testkonto", logoId: nil), month: dieser,
            transactions: dieser.filter(txs), previousMonth: dieser.previous.filter(txs), allTransactions: txs)
        XCTAssertTrue(b.narrative.lines.contains("1 vorgemerkte Buchung ist noch nicht dabei."), "\(b.narrative.lines)")
    }

    /// Der Chat beantwortet solche Fragen am Mac selbst. Bis 2.5.2 zählte er jeden Händler mit zwei Buchungen zu den Fixkosten.
    func test_chatNenntDieselbenZahlen() async throws {
        try? TransactionsDatabase.deleteDatabaseFileIfExists()
        let schluessel = "simplebanking.cachedBalance.a"
        UserDefaults.standard.set(1234.56, forKey: schluessel)
        defer {
            try? TransactionsDatabase.deleteDatabaseFileIfExists()
            UserDefaults.standard.removeObject(forKey: schluessel)
        }
        try TransactionsDatabase.upsert(transactions: buchungen.filter { $0.slotId == "a" }, slotId: "a")
        func antwort(_ frage: String) async throws -> String {
            try await LLMService.ask(question: frage, apiKey: "hier geht nichts ins Netz", slotId: "a").answerText.replacingOccurrences(of: "\u{A0}", with: " ")
        }
        let fix = try await antwort("Wie hoch waren meine Fixkosten im letzten Monat?")
        XCTAssertTrue(fix.contains("82,00 €") && fix.contains("13,99 €") && fix.contains("95,99 €"), fix)
        XCTAssertFalse(fix.contains("Markthalle"), fix)
        let abos = try await antwort("Was kosten meine Abos im letzten Monat?")
        XCTAssertTrue(abos.contains("13,99 €") && !abos.contains("82,00 €"), abos)
        let ausgaben = try await antwort("Wie viel habe ich im letzten Monat ausgegeben?")
        XCTAssertTrue(ausgaben.contains("157,39 €"), ausgaben)
        let stand = try await antwort("Wie ist mein Kontostand?")
        XCTAssertTrue(stand.contains("1.234,56 €"), stand)
    }

    /// „Wie viel Geld habe ich?“ Belegkonten haben keinen Kontostand, und Währungen werden nie zusammengezählt.
    @MainActor func test_summeAllerKonten() {
        var dollar = BankSlot.makeNew(iban: "", displayName: "Dollar", logoId: nil)
        dollar.currency = "USD"
        let konten = [BankSlot.makeNew(iban: giro, displayName: "Giro", logoId: nil), BankSlot.makeNew(iban: zweites, displayName: "Zweites", logoId: nil),
                      BankSlot.makeREWE(), dollar, BankSlot.makePayPal()]
        let saldo: [String: Double] = ["Giro": 1000, "Zweites": -50.5, "REWE": 38.2, "Dollar": 70]
        XCTAssertEqual(Glatt.summe(konten) { saldo[$0.displayName] }, ["EUR": 949.5, "USD": 70])
    }

    /// Was man in „Abos & Verträge“ ausblendet, verschwindet überall.
    func test_ausgeblendetGiltUeberall() throws {
        let netflix = try XCTUnwrap(Verpflichtungen.jeKonto(buchungen, zuordnung: .current()).joined().first { $0.displayName == "Netflix" })
        let gemeldet = expectation(forNotification: .slotSettingsChanged, object: nil)
        RecurringAssignments.current().setting(netflix.id) { $0.state = .excluded }.save()
        wait(for: [gemeldet], timeout: 1)

        for s in sichten {
            XCTAssertFalse(bericht(s).recurring.contains { $0.merchant == "Netflix" }, s.name)
            let filter = TransactionsViewModel.vertragsbuchungen(s.txs), ladung = CalendarHeatmapView.ladung(s.txs, ohneUmbuchungen: s.alle)
            for t in s.txs where t.creditor?.name == "Netflix" {
                XCTAssertNil(filter[TransactionRecord.fingerprint(for: t)], s.name)
                XCTAssertFalse(ladung.fixkosten.contains(TransactionRecord.fingerprint(for: t)), s.name)
            }
        }
    }
}
