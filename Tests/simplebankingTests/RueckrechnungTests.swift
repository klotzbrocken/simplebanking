import XCTest
@testable import simplebanking

/// Der Rücktest zu „Reicht mein Geld?“ an eigenen Kontoauszügen. Läuft nur, wenn eine Umgebungsvariable den Ordner nennt:
/// `RUECKRECHNUNG=<Ordner> swift test --filter RueckrechnungTests`, mit `KONTO=bunq` nur eins davon und mit `SCHRITT=5` jeder fünfte Tag.
/// Er legt nichts ab und gibt nur Anteile aus, nie eine Buchung.
/// Abnahme: „Reicht“ ist höchstens in 10 % der Fälle falsch, „Reicht nicht“ höchstens in 25 %.
/// Eine einmalige große Ausgabe kann niemand vorhersehen, und die App rechnet sie ausdrücklich nicht ein. Darum steht sie getrennt.
final class RueckrechnungTests: XCTestCase {
    private struct Auszug { let name: String, buchungen: [TransactionsResponse.Transaction] }
    private struct Fall: Sendable { let vorschau: Vorschau, weg: Int, einmalig: Bool }

    func test_reichtIstSeltenFalsch() throws {
        guard let ordner = ProcessInfo.processInfo.environment["RUECKRECHNUNG"] else { throw XCTSkip("nur auf Zuruf") }
        // Eigene Konten und Regeln der App, nur im Speicher dieses Laufs: Daran erkennt sie Überträge zwischen ihnen.
        UserDefaults.standard.register(defaults: UserDefaults.standard.persistentDomain(forName: "tech.yaxi.simplebanking") ?? [:])
        OwnPartyRegistry.sicherstellenGefuellt()
        let schritt = Int(ProcessInfo.processInfo.environment["SCHRITT"] ?? "") ?? 10
        let auszuege = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: ordner), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "csv" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.flatMap(lies)
        XCTAssertFalse(auszuege.isEmpty)
        print("RÜCKTEST Konto | Tage | geprüft | Reicht falsch | ohne Einmaliges | Reicht nicht falsch | Knapp")
        for a in auszuege where a.name.hasPrefix(ProcessInfo.processInfo.environment["KONTO"] ?? "") { pruefe(a, schritt: schritt) }
    }

    private func pruefe(_ a: Auszug, schritt: Int) {
        let kalender = Calendar.current, zuordnung = RecurringAssignments.decode("")
        // Geprüft werden die Ausgaben. Einnahmen fehlen auf beiden Seiten, nur Erstattungen bleiben.
        let gebucht = a.buchungen.compactMap(Reichweite.Buchung.init), erstattet = Set(Erstattungen.finde(gebucht.map(\.regel), kalender).paare.map(\.eingang))
        let dabei = gebucht.indices.filter { gebucht[$0].regel.cent < 0 || erstattet.contains($0) }.map { gebucht[$0] }, schluessel = Set(dabei.map(\.schluessel))
        guard let beginn = dabei.map(\.datum).min(), let ende = dabei.map(\.datum).max() else { return }
        let buchungen = a.buchungen.filter { schluessel.contains($0.anreicherungsSchluessel) }
        @Sendable func konto(_ b: [TransactionsResponse.Transaction], _ g: [Reichweite.Buchung], am tag: Date) -> Reichweite.Konto {
            .init(buchungen: b, gebucht: g, liste: Verpflichtungen.liste(buchungen: b, dauerauftraege: [], zuordnung: zuordnung, jetzt: tag), zuordnung: zuordnung, saldo: 0, heute: tag)
        }
        // Ein Übertrag aufs eigene Konto zählt, wenn er zu einem festen Posten gehört.
        let fest = Set(konto(buchungen, dabei, am: ende).liste.flatMap(\.matchedTransactions).map(\.anreicherungsSchluessel))
        let ausgaben = Reichweite.ausgaben(dabei).filter { !$0.eigen || fest.contains($0.schluessel) }
        let zeitraeume = [3, 7, 14, 30], tage = kalender.tage(von: beginn, bis: ende), versatz = Array(stride(from: Vorschau.mindestens, through: tage, by: schritt))
        let faelle = Sammler<Fall>()
        DispatchQueue.concurrentPerform(iterations: versatz.count) { i in
            // Das Konto, wie es an diesem Tag aussah. Die App sieht 400 Tage.
            let tag = kalender.date(byAdding: .day, value: versatz[i], to: beginn)!, ab = kalender.date(byAdding: .day, value: -400, to: tag)!
            var k = konto(buchungen.filter { (ab..<tag).contains($0.regelbuchung.datum ?? .distantPast) }, dabei.filter { (ab..<tag).contains($0.datum) }, am: tag)
            for n in zeitraeume where versatz[i] + n <= tage {
                let ziel = kalender.date(byAdding: .day, value: n, to: tag)!
                k.gehalt = (ziel, 1)
                guard let v = Reichweite.vorschau(k) else { continue }
                let danach = ausgaben.filter { (tag..<ziel).contains($0.datum) }
                faelle.dazu(Fall(vorschau: v, weg: danach.reduce(0) { $0 - $1.regel.cent },
                                 einmalig: danach.contains { !fest.contains($0.schluessel) && -$0.regel.cent > 7 * v.alltag.amTag }))
            }
        }
        func anteil(_ falsch: Int, _ von: Int) -> Double { von == 0 ? 0 : 100 * Double(falsch) / Double(von) }
        for n in zeitraeume {
            let t = faelle.alle.filter { $0.vorschau.tage == n }
            var reicht = (falsch: 0, einmalig: 0, alle: 0), nicht = (falsch: 0, alle: 0), knapp = 0
            // Teststände sind Vielfache dessen, was die Rechnung erwartet, nicht die echten Kontostände.
            let vielfache = [50, 75, 100, 125, 150, 200]
            for x in t { for m in vielfache {
                let geld = x.vorschau.bedarf * m / 100, reichte = x.weg <= geld
                switch x.vorschau.urteil(geld) {
                case .reicht: reicht.alle += 1; if !reichte { reicht.falsch += 1; if x.einmalig { reicht.einmalig += 1 } }
                case .reichtNicht: nicht.alle += 1; if reichte { nicht.falsch += 1 }
                case .knapp: knapp += 1
                }
            } }
            let ohne = anteil(reicht.falsch - reicht.einmalig, reicht.alle)
            print("RÜCKTEST " + ([a.name, "\(n)", "\(t.count)"] + [anteil(reicht.falsch, reicht.alle), ohne, anteil(nicht.falsch, nicht.alle), anteil(knapp, t.count * vielfache.count)]
                .map { String(format: "%.0f %%", $0) }).joined(separator: " | "))
            XCTAssertLessThanOrEqual(ohne, 10, "\(a.name), \(n) Tage: „Reicht“ zu oft falsch")
            XCTAssertLessThanOrEqual(anteil(nicht.falsch, nicht.alle), 25, "\(a.name), \(n) Tage: „Reicht nicht“ zu oft falsch")
        }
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
