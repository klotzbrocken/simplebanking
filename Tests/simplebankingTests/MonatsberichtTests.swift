import XCTest
@testable import simplebanking

/// simple.report: was mitzählt und womit verglichen wird.
final class MonatsberichtTests: XCTestCase {

    private let ich = "Erika Beispiel", giro = "DE02120300000000202051", spar = "DE02500105170137075030"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.leeren()
        OwnPartyRegistry.ersetzen([(slotId: "giro", iban: giro, inhaber: ich), (slotId: "spar", iban: spar, inhaber: ich)])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func buchung(_ datum: String, _ betrag: Double, _ name: String, iban: String? = nil) -> TransactionsResponse.Transaction {
        let partei = TransactionsResponse.Party(name: name, fullName: name, iban: iban, bic: nil)
        return TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: "\(name)-\(datum)-\(betrag)",
            amount: .init(currency: "EUR", amount: String(format: "%.2f", betrag)),
            creditor: betrag < 0 ? partei : nil, debtor: betrag > 0 ? partei : nil,
            remittanceInformation: ["Beleg \(datum)"], additionalInformation: nil, purposeCode: nil)
    }

    private func tag(_ s: String) throws -> Date { try XCTUnwrap(AbosForecast.parseDate(s)) }

    private func bericht(_ monat: Int, _ buchungen: [TransactionsResponse.Transaction], alleKonten: Bool = true, heute: String) throws -> MonthlyReport {
        let m = ReportMonth(year: 2026, month: monat)
        return MonthlyReportBuilder().build(
            slot: BankSlot(id: "test", iban: "", displayName: "Testkonto", logoId: nil), month: m,
            transactions: m.filter(buchungen), previousMonth: m.previous.filter(buchungen), allTransactions: buchungen,
            ohneUmbuchungen: alleKonten, heute: try tag(heute))
    }

    // MARK: Eigene Überträge

    private var september: [TransactionsResponse.Transaction] {
        [buchung("2026-09-03", 3000, "Beispiel GmbH"), buchung("2026-09-05", -60, "Markthalle Muster"),
         buchung("2026-09-07", -500, ich, iban: spar), buchung("2026-09-07", 500, ich, iban: giro)]
    }

    /// 500 Euro vom Giro- aufs Sparkonto standen bei „Alle Konten“ einmal als Ausgabe und einmal als Einnahme da.
    func test_alleKonten_eigeneUebertraegeZaehlenNicht() throws {
        let b = try bericht(9, september, heute: "2026-11-30")
        XCTAssertEqual(b.summary.incomeTotal, 3000)
        XCTAssertEqual(b.summary.expenseTotal, -60)
        XCTAssertEqual(b.categories.reduce(0) { $0 + $1.amount }, 60)
        XCTAssertEqual(b.highlights.count, 2)
        XCTAssertTrue(b.narrative.lines.contains("2 Überträge zwischen eigenen Konten sind nicht mitgezählt."), "\(b.narrative.lines)")
        XCTAssertEqual(b.allTransactions.count, 4, "die Liste bleibt vollständig")
        XCTAssertEqual(b.summary.transactionCount, 4)
    }

    /// Beim einzelnen Konto zählen sie, wie in der Balancebar (Entscheidung vom 22.11.2026).
    func test_einzelnesKonto_uebertragZaehlt() throws {
        let b = try bericht(9, september, alleKonten: false, heute: "2026-11-30")
        XCTAssertEqual(b.summary.incomeTotal, 3500)
        XCTAssertEqual(b.summary.expenseTotal, -560)
        XCTAssertFalse(b.narrative.lines.contains { $0.contains("eigenen Konten") })
    }

    // MARK: Vergleich mit dem Vormonat

    private var oktoberUndNovember: [TransactionsResponse.Transaction] {
        [buchung("2026-10-08", -100, "Markthalle Muster"), buchung("2026-10-20", -900, "Reisebüro Muster"),
         buchung("2026-11-09", -120, "Markthalle Muster")]
    }

    /// Zehn Tage November gegen den ganzen Oktober hieß immer „niedriger“.
    func test_laufenderMonatGegenDieselbenTage() throws {
        let zeilen = try bericht(11, oktoberUndNovember, heute: "2026-11-10").narrative.lines
        XCTAssertTrue(zeilen.contains("Die Gesamtausgaben lagen 20% höher als im Vormonat bis zum gleichen Tag."), "\(zeilen)")
    }

    func test_fertigerMonatGegenDenGanzenVormonat() throws {
        for heute in ["2026-11-30", "2026-12-05"] {
            let zeilen = try bericht(11, oktoberUndNovember, heute: heute).narrative.lines
            XCTAssertTrue(zeilen.contains("Die Gesamtausgaben lagen 88% niedriger als im Vormonat."), "\(heute): \(zeilen)")
        }
    }

    /// Seite 1 sagte „50% höher“, die Tabelle auf Seite 2 zum selben Anstieg „↑33%“. Und die Kategorie heißt wie in der Umsatzliste.
    func test_kategorienWieInDerUmsatzliste() throws {
        let b = try bericht(11, [buchung("2026-10-08", -100, "Tankstelle Muster"), buchung("2026-11-09", -150, "Tankstelle Muster")], heute: "2026-11-30")
        let zeile = try XCTUnwrap(b.categories.first)
        XCTAssertEqual(zeile.category, "Mobilität")
        XCTAssertEqual(zeile.veraenderung, 50)
        XCTAssertTrue(b.narrative.lines.contains("Die Gesamtausgaben lagen 50% höher als im Vormonat."), "\(b.narrative.lines)")
    }

    // MARK: Wie weit geladen wird

    /// 90 Tage reichten nicht bis zum Anfang des Vormonats, der Vergleich lief gegen einen halben Monat. Und was nur im
    /// Quartal abbucht, fehlte in den Fixkosten, obwohl es in „Abos & Verträge" stand.
    func test_ladetageReichenBisZumVormonat() throws {
        XCTAssertEqual(ReportMonth(year: 2025, month: 9).ladetage(heute: try tag("2026-11-30")), 487, "ab 1. August 2025")
        XCTAssertEqual(ReportMonth(year: 2026, month: 11).ladetage(heute: try tag("2026-11-10")), 400, "wie in „Abos & Verträge“")
        let export = Quelltext.abschnitt(Quelltext.ohneKommentare(try Quelltext.datei("TransactionsPanelView.swift")),
                                         von: "private func exportSimpleReport(", bis: "MonthlyReportPDFRenderer()")
        XCTAssertTrue(export.contains("days: month.ladetage()"))
        XCTAssertTrue(export.contains("ohneUmbuchungen: vm.isUnifiedMode"))
    }
}
