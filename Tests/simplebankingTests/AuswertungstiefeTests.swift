import XCTest
@testable import simplebanking

// MARK: - Auswertungen lesen tiefer als die Liste
//
// Die Umsatzliste liest das Fenster des Kontos (`displayDays`, ab Werk 60 Tage). Für
// eine Liste ist das richtig. Für jede Auswertung über Zeit ist es zu kurz: In 60 Tagen
// kommt eine **monatliche** Zahlung höchstens zweimal vor, und drei Vorkommen braucht
// jede Erkennung, die aus Abständen auf einen Rhythmus schließt.
//
// Gemeldet am 19.11.2026: Eine Kreditrate von 687,42 EUR, sechsmal in der Datenbank,
// war in den Abos nicht zu finden. Gemessen am selben Konto:
//
//   60 Tage  → 11 Buchungen, 2x die Rate → kein Treffer
//   90 Tage  → 16 Buchungen, 3x die Rate → Treffer
//
// Kein Typ kann festhalten, aus welcher Quelle das Dashboard gefüttert wird. Also
// dieser Test.

final class AuswertungstiefeTests: XCTestCase {

    func test_dashboardWirdNichtAusDerListeGefuettert() throws {
        let quelle = Quelltext.ohneKommentare(try Quelltext.datei("BalanceBar.swift"))

        XCTAssertTrue(quelle.contains("auswertungsBuchungen"), """
            Die tiefere Lesequelle für die Auswertungen ist verschwunden.
            """)

        for aufruf in ["dashboardPanel?.show(tab:", "dashboardPanel?.refresh(transactions:"] {
            guard let start = quelle.range(of: aufruf) else { continue }
            let ende = quelle.index(start.lowerBound, offsetBy: 320, limitedBy: quelle.endIndex)
                ?? quelle.endIndex
            let abschnitt = String(quelle[start.lowerBound..<ende])
            XCTAssertFalse(abschnitt.contains("txVM.transactions"), """
                \(aufruf) füttert das Dashboard wieder aus der Umsatzliste. \
                Dann sieht jede Auswertung nur das Lesefenster des Kontos \
                (ab Werk 60 Tage), und eine monatliche Zahlung kommt darin \
                höchstens zweimal vor.
                """)
        }
    }

    /// Drei Vorkommen sind die Untergrenze für einen erkannten Rhythmus. Daraus folgt
    /// die Mindesttiefe: drei Monatsabstände plus Puffer für verschobene Buchungstage.
    func test_tiefeReichtFuerDreiMonatsbuchungen() throws {
        let quelle = try Quelltext.datei("BalanceBar.swift")
        let zeile = try XCTUnwrap(
            quelle.split(separator: "\n").first { $0.contains("let tiefe =") },
            "Die Lesetiefe steht nicht mehr als benannter Wert in BalanceBar.")
        let ziffern = zeile.filter(\.isNumber)
        let tiefe = Int(ziffern) ?? 0
        XCTAssertGreaterThanOrEqual(tiefe, 100,
                                    "unter ~100 Tagen ist eine monatliche Zahlung nicht sicher dreimal enthalten")
    }

    /// Gefunden am 20.11.2026: Die tiefe Lesung geht an die echte Datenbank, und weil die
    /// größere Liste gewinnt, zeigte das Multi-Demo-Dashboard echte Buchungen. Für
    /// Vorführungen, Videos und Screenshots ist das ein Datenleck. Der Demo-Fall muss
    /// deshalb **vor** jedem Datenbankzugriff abzweigen.
    func test_demoLiestNieDieEchteDatenbank() throws {
        let quelle = Quelltext.ohneKommentare(try Quelltext.datei("BalanceBar.swift"))
        let rumpf = Quelltext.abschnitt(quelle, von: "private var auswertungsBuchungen", bis: "private func openDashboard")
        XCTAssertFalse(rumpf.isEmpty, "auswertungsBuchungen nicht gefunden")

        guard let demo = rumpf.range(of: "if demoMode { return txVM.transactions }"),
              let datenbank = rumpf.range(of: "TransactionsDatabase.") else {
            return XCTFail("Demo-Abzweig oder Datenbankzugriff fehlt in auswertungsBuchungen")
        }
        XCTAssertLessThan(demo.lowerBound, datenbank.lowerBound,
                          "der Demo-Fall muss vor dem ersten Datenbankzugriff stehen")
    }

    /// `slots: nil` hieße alle Slots der Datenbank, auch Reste gelöschter Konten. Die
    /// Auswertung liest dieselben Konten wie die Umsatzliste.
    func test_auswertungLiestNurBekannteKonten() throws {
        let quelle = Quelltext.ohneKommentare(try Quelltext.datei("BalanceBar.swift"))
        let rumpf = Quelltext.abschnitt(quelle, von: "private var auswertungsBuchungen", bis: "private func openDashboard")
        XCTAssertFalse(rumpf.contains("slots: nil"))
    }
}
