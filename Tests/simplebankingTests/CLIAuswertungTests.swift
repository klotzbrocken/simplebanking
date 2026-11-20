import XCTest
@testable import simplebanking

/// `sb fixed` und `sb subs` lesen dieselbe Datei wie die MCP-Werkzeuge
/// ([[MCPSchnappschuss]]). Die CLI ist ein eigenes Ziel und lässt sich von hier nicht
/// importieren — geprüft wird deshalb der Vertrag, auf den sie sich verlässt: die
/// Felder, die sie liest, und der Pfad, unter dem sie sucht.
///
/// Bricht einer davon, fällt es sonst erst auf, wenn jemand den Befehl aufruft.
final class CLIAuswertungTests: XCTestCase {

    private var gesichert: Data?

    override func setUp() {
        super.setUp()
        gesichert = try? Data(contentsOf: MCPSchnappschuss.dateiURL)
    }

    override func tearDown() {
        if let gesichert {
            try? gesichert.write(to: MCPSchnappschuss.dateiURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: MCPSchnappschuss.dateiURL)
        }
        super.tearDown()
    }

    /// Vier Buchungen in drei Monaten, bestätigt.
    private func kandidat(_ name: String, betrag: Double) -> SubscriptionCandidate {
        let buchungen = ["2026-07-08", "2026-08-08", "2026-09-08", "2026-09-28"].map { tag in
            TransactionsResponse.Transaction(
                bookingDate: tag, valueDate: tag, status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "-10,00"),
                creditor: nil, debtor: nil, remittanceInformation: nil,
                additionalInformation: nil, purposeCode: nil)
        }
        return SubscriptionCandidate(id: name.lowercased(), displayName: name, averageAmount: betrag,
                                     lastAmount: betrag, lastDate: stichtag("2026-09-28"), cadence: .monthly,
                                     occurrences: 4, confidence: 12, hasCancellationLink: false,
                                     cancellationEntry: nil, category: .other, matchedTransactions: buchungen)
    }

    /// Der Pfad ist in drei Zielen getrennt hingeschrieben (App, MCP-Server, CLI) — es
    /// gibt keinen Compiler, der sie zusammenhält.
    func test_pfadIstDerVereinbarte() {
        XCTAssertEqual(MCPSchnappschuss.dateiURL.lastPathComponent, "auswertung.json")
        XCTAssertEqual(MCPSchnappschuss.dateiURL.deletingLastPathComponent().lastPathComponent,
                       "simplebanking")
    }

    /// Die Feldnamen, die CLI und MCP-Server erwarten. Eine Umbenennung in der App ohne
    /// die beiden anderen Ziele macht die Befehle wortlos leer.
    func test_dieGelesenenFelderSindDa() throws {
        try? FileManager.default.removeItem(at: MCPSchnappschuss.dateiURL)
        MCPSchnappschuss.schreibe(
            slotId: "s1", bankName: "Testbank", gehaltstag: 15,
            zyklusStart: Date(timeIntervalSince1970: 1_789_000_000),
            zyklusEnde: Date(timeIntervalSince1970: 1_791_600_000),
            liste: [kandidat("Netflix", betrag: 13.99)],
            offen: LeftToPayCalculator.Offen(), zuordnung: RecurringAssignments.decode(""))

        let daten = try Data(contentsOf: MCPSchnappschuss.dateiURL)
        let wurzel = try XCTUnwrap(try JSONSerialization.jsonObject(with: daten) as? [String: Any])
        let slots = try XCTUnwrap(wurzel["slots"] as? [String: Any])
        let konto = try XCTUnwrap(slots["s1"] as? [String: Any])

        for feld in ["bank_name", "updated_at", "salary_day", "cycle_start", "cycle_end",
                     "monthly_total_eur", "open_total_eur", "fixed_costs", "subscriptions"] {
            XCTAssertNotNil(konto[feld], "Feld \(feld) fehlt — CLI und MCP lesen es")
        }

        let posten = try XCTUnwrap((konto["fixed_costs"] as? [[String: Any]])?.first)
        for feld in ["merchant", "group_key", "amount_eur", "frequency",
                     "occurrences", "months", "confidence", "category",
                     "last_date", "next_due", "open_this_cycle"] {
            XCTAssertNotNil(posten[feld], "Posten-Feld \(feld) fehlt")
        }
    }

    /// Ganzzahlen müssen Ganzzahlen bleiben. Die CLI bringt Gleitkommawerte beim
    /// JSON-Ausgeben auf zwei Stellen; träfe das auch Monate und Vorkommen, stünde dort
    /// „4.0" statt „4".
    func test_ganzzahlenBleibenGanzzahlen() throws {
        try? FileManager.default.removeItem(at: MCPSchnappschuss.dateiURL)
        MCPSchnappschuss.schreibe(
            slotId: "s1", bankName: "T", gehaltstag: 15,
            zyklusStart: Date(), zyklusEnde: Date(),
            liste: [kandidat("A", betrag: 10)],
            offen: LeftToPayCalculator.Offen(), zuordnung: RecurringAssignments.decode(""))
        let text = try String(contentsOf: MCPSchnappschuss.dateiURL, encoding: .utf8)
        XCTAssertTrue(text.contains("\"months\" : 3"), text)
        XCTAssertTrue(text.contains("\"occurrences\" : 4"), text)
        XCTAssertTrue(text.contains("\"salary_day\" : 15"), text)
    }

    /// Der Schnappschuss speichert den Reiter mit Umlaut („Verträge"), Hilfe und
    /// Werkzeugbeschreibung nennen ihn „vertraege". Bis 2.3.1 verglichen CLI und MCP nur
    /// kleingeschrieben, und `--tab vertraege` fand nie etwas. Beide Ziele lassen sich
    /// von hier nicht importieren, also am Quelltext.
    func test_reiterfilterFaltetUmlauteInBeidenZielen() throws {
        XCTAssertEqual(SubscriptionTab.vertraege.rawValue, "Verträge", "Voraussetzung des Tests")
        for datei in ["Sources/simplebanking-cli/Auswertung.swift", "Sources/simplebanking-mcp/BankingTools.swift"] {
            let quelle = Quelltext.ohneKommentare(try Quelltext.quelle(datei))
            XCTAssertTrue(quelle.contains(#"replacingOccurrences(of: "ä", with: "ae")"#), "\(datei) faltet nicht")
            XCTAssertTrue(quelle.contains("map(reiterSchluessel)"), "\(datei) vergleicht ungefaltet")
            XCTAssertFalse(quelle.contains(#"(e["tab"] as? String)?.lowercased() =="#), "\(datei)")
            XCTAssertFalse(quelle.contains(#"($0["tab"] as? String)?.lowercased() =="#), "\(datei)")
        }
    }
}
