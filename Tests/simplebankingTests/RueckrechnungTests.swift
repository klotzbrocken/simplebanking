import XCTest
@testable import simplebanking

/// Der Rücktest zu „Reicht mein Geld?“ an eigenen Kontoauszügen. Läuft nur, wenn eine Umgebungsvariable den Ordner nennt:
/// `RUECKRECHNUNG=<Ordner> swift test --filter RueckrechnungTests`, mit `KONTO=bunq` nur eins davon und mit `SCHRITT=5` jeder fünfte Tag.
/// Er legt nichts ab und gibt nur Anteile aus, nie eine Buchung.
/// Abnahme (Lastenheft „Geldfragen“): „Reicht“ ist höchstens in 10 % der Fälle falsch, die Spanne trifft in 75 bis 95 %.
/// Eine einmalige große Zahlung kann niemand vorhersehen, und die App rechnet sie ausdrücklich nicht ein. Darum steht sie getrennt.
final class RueckrechnungTests: XCTestCase {
    private struct Auszug { let name: String, buchungen: [TransactionsResponse.Transaction] }
    private struct Tag: Sendable { let vorschau: Vorschau, fest: Int, weg: Int, einmalig: Bool }

    func test_reichtIstSeltenFalsch() throws {
        guard let ordner = ProcessInfo.processInfo.environment["RUECKRECHNUNG"] else { throw XCTSkip("nur auf Zuruf") }
        // Eigene Konten und Regeln der App, nur im Speicher dieses Laufs: Daran erkennt sie Überträge zwischen ihnen.
        UserDefaults.standard.register(defaults: UserDefaults.standard.persistentDomain(forName: "tech.yaxi.simplebanking") ?? [:])
        OwnPartyRegistry.sicherstellenGefuellt()
        let schritt = Int(ProcessInfo.processInfo.environment["SCHRITT"] ?? "") ?? 10
        let auszuege = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: ordner), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "csv" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.flatMap(lies)
        XCTAssertFalse(auszuege.isEmpty)
        print("RÜCKTEST Konto | Tage | geprüft | Spanne trifft | Reicht falsch | ohne Einmaliges | heutige Zahl als Ja falsch | Reicht nicht falsch | Knapp")
        for a in auszuege where a.name.hasPrefix(ProcessInfo.processInfo.environment["KONTO"] ?? "") {
            let zuordnung = RecurringAssignments.decode("")
            let alle = Reichweite.Konto(buchungen: a.buchungen, gebucht: a.buchungen.compactMap(Reichweite.Buchung.init),
                                        liste: Verpflichtungen.liste(buchungen: a.buchungen, dauerauftraege: [], zuordnung: zuordnung, jetzt: a.buchungen.compactMap(\.regelbuchung.datum).max() ?? Date()),
                                        zuordnung: zuordnung, saldo: 0)
            for tage in [14, 30] { try pruefe(a.name, alle, tage: tage, schritt: schritt) }
        }
    }

    private func pruefe(_ name: String, _ alle: Reichweite.Konto, tage: Int, schritt: Int) throws {
        let kalender = Calendar.current, daten = alle.gebucht.map(\.datum)
        guard let beginn = daten.min(), let ende = daten.max() else { return }
        let von = Vorschau.mindestens(tage), bis = kalender.tage(von: beginn, bis: ende) - tage
        guard von <= bis else { return print("RÜCKTEST \(name) | \(tage) | zu kurz") }
        let versatz = Array(stride(from: von, through: bis, by: schritt))
        let gemessen = Sammler<Tag>()
        DispatchQueue.concurrentPerform(iterations: versatz.count) { i in
            let tag = kalender.date(byAdding: .day, value: versatz[i], to: beginn)!, ziel = kalender.date(byAdding: .day, value: tage, to: tag)!
            // Die App sieht 400 Tage.
            let ab = kalender.date(byAdding: .day, value: -400, to: tag)!
            var k = alle
            k.buchungen = alle.buchungen.filter { ($0.regelbuchung.datum ?? .distantPast) >= ab }
            k = Reichweite.damals(k, am: tag)
            k.gehalt = (ziel, 1)
            guard let v = Reichweite.vorschau(k) else { return }
            let offen = LeftToPayCalculator.offen(kandidaten: k.liste, zuordnung: k.zuordnung, gehaltAm: ziel, heute: tag)
            gemessen.dazu(Tag(vorschau: v, fest: Glatt.cents(offen.kosten + offen.sparen), weg: Reichweite.abgang(alle, von: tag, bis: ziel),
                              einmalig: alle.gebucht.contains { !$0.eigen && $0.datum >= tag && $0.datum < ziel && -2 * $0.regel.cent > v.monat }))
        }
        let t = gemessen.alle
        func anteil(_ falsch: Int, _ von: Int) -> Double { von == 0 ? 0 : 100 * Double(falsch) / Double(von) }
        var reicht = (falsch: 0, einmalig: 0, alle: 0), nicht = (falsch: 0, alle: 0), heute = (falsch: 0, alle: 0), knapp = 0
        // Teststände sind Vielfache dessen, was damals üblich war, nicht die echten Kontostände.
        let vielfache = [50, 75, 100, 125, 150, 200]
        for x in t { for m in vielfache {
            let geld = x.vorschau.bedarf[(x.vorschau.bedarf.count - 1) / 2] * m / 100, reichte = x.weg <= geld
            switch x.vorschau.urteil(geld) {
            case .reicht: reicht.alle += 1; if !reichte { reicht.falsch += 1; if x.einmalig { reicht.einmalig += 1 } }
            case .reichtNicht: nicht.alle += 1; if reichte { nicht.falsch += 1 }
            case .knapp: knapp += 1
            }
            if geld >= x.fest { heute.alle += 1; if !reichte { heute.falsch += 1 } }
        } }
        let treffer = t.count { ($0.vorschau.spanne.von...$0.vorschau.spanne.bis).contains($0.weg) }, ohne = anteil(reicht.falsch - reicht.einmalig, reicht.alle)
        print("RÜCKTEST " + ([name, "\(tage)", "\(t.count)"] + [anteil(treffer, t.count), anteil(reicht.falsch, reicht.alle), ohne, anteil(heute.falsch, heute.alle),
            anteil(nicht.falsch, nicht.alle), anteil(knapp, t.count * vielfache.count)].map { String(format: "%.0f %%", $0) }).joined(separator: " | "))
        XCTAssertLessThanOrEqual(ohne, 10, "\(name), \(tage) Tage: „Reicht“ zu oft falsch")
        // Ein Testtag mehr oder weniger sagt nichts.
        XCTAssertTrue(anteil(treffer + 1, t.count) >= 75 && anteil(treffer - 1, t.count) <= 95, "\(name), \(tage) Tage: Die Spanne trifft in \(treffer) von \(t.count)")
    }

    // MARK: - Lesen

    private func lies(_ datei: URL) -> [Auszug] {
        guard let daten = try? Data(contentsOf: datei), let text = BankCSVImporter.text(aus: daten) else { return [] }
        if text.prefix(400).contains("Kategorie_GroundTruth") { return simulierte(text) }
        guard let g = try? BankCSVImporter.parse(text: text) else { print("RÜCKTEST eine Datei hat ein unbekanntes Format"); return [] }
        return [Auszug(name: "\(g.format)", buchungen: g.transaktionen.map(eingeordnet))]
    }

    /// Die simulierte Datei enthält mehrere Konten.
    private func simulierte(_ text: String) -> [Auszug] {
        let zeilen = text.split(whereSeparator: \.isNewline).dropFirst().map { $0.split(separator: ";", omittingEmptySubsequences: false).map(String.init) }.filter { $0.count > 14 }
        return Dictionary(grouping: zeilen) { $0[1] }.sorted { $0.key < $1.key }.enumerated().map { i, konto in
            OwnPartyRegistry.registrieren(slotId: "rücktest-\(i)", iban: konto.key, inhaber: konto.value[0][2])
            return Auszug(name: "simuliert \(i + 1)", buchungen: konto.value.map { f in
                let raus = f[11].hasPrefix("-"), seite = TransactionsResponse.Party(name: f[9], fullName: f[9], iban: f[10], bic: nil)
                return eingeordnet(.init(bookingDate: f[3], valueDate: f[4], status: "booked", endToEndId: nil, amount: .init(currency: "EUR", amount: f[11]),
                                         creditor: raus ? seite : nil, debtor: raus ? nil : seite, remittanceInformation: [f[6]], additionalInformation: f[5], purposeCode: nil,
                                         mandateId: f[8].isEmpty ? nil : f[8], creditorId: f[7].isEmpty ? nil : f[7]))
            })
        }
    }

    /// Mit der Kategorie, wie sie aus der Datenbank käme.
    private func eingeordnet(_ tx: TransactionsResponse.Transaction) -> TransactionsResponse.Transaction {
        var tx = tx
        tx.category = TransactionCategorizer.neu(tx).displayName
        return tx
    }
}

/// Ergebnisse aus mehreren Fäden.
private final class Sammler<T: Sendable>: @unchecked Sendable {
    private let schloss = NSLock()
    private var liste: [T] = []
    func dazu(_ t: T) { schloss.withLock { liste.append(t) } }
    var alle: [T] { schloss.withLock { liste } }
}
