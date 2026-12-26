import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide.

/// „Zehn Händler“: Bei wem geht am häufigsten Geld ab, ohne dass die App die Kategorie kennt? Eine Antwort ordnet alle seine
/// Buchungen ein, auch die künftigen.
enum Fragerunde {
    /// Eine Ausgabe mit dem, was gerade gilt. `kategorie` heißt, wie die App sie nennt.
    struct Ausgabe: Sendable { let buchung: Regelbuchung, kategorie: String, fraglich: Bool }

    struct Frage: Equatable, Sendable {
        /// `Haendlerschluessel.name`. Unter ihm merken sich die Apps auch „weiß ich nicht“.
        let haendler: String
        /// Stellen der Buchungen ohne sichere Kategorie, die jüngste zuerst.
        let buchungen: [Int]
        /// Drei Kategorien, die wahrscheinlichste zuerst.
        let vorschlaege: [String]
    }

    /// Höchstens zehn. Wer nur einmal vorkam, wird nicht gefragt. Unter fünf Händlern lohnt die Runde nicht.
    /// `liste` übersetzt die Schlüssel der Händlerliste in die Kategorien der App.
    static func fragen(_ ausgaben: [Ausgabe], ohne unbekannt: Set<String> = [], liste: (String) -> String = { $0 }) -> [Frage] {
        struct Haendler { var offen: [Int] = [], muster = 0, cent: [Int] = [], kategorien: [String: Int] = [:] }
        var alle: [String: Haendler] = [:]
        let umbuchung = liste("umbuchung"), sonstiges = liste("sonstiges")
        for (i, a) in ausgaben.enumerated() where a.buchung.abgang && a.kategorie != umbuchung {
            guard let name = Haendlerschluessel(a.buchung).name else { continue }
            var h = alle[name] ?? .init()
            h.cent.append(-a.buchung.cent)
            h.muster = gruppe(a.buchung)
            if a.fraglich { h.offen.append(i) } else { h.kategorien[a.kategorie, default: 0] += 1 }
            alle[name] = h
        }
        func mitte(_ h: Haendler) -> Double { Double(max(h.cent.sorted()[h.cent.count / 2], 1)) }
        // Sortiert, damit die Summen unten jedes Mal gleich gerundet sind.
        let bekannt = alle.sorted { $0.key < $1.key }.map(\.value).filter(\.offen.isEmpty).compactMap { h in
            h.kategorien.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { (kategorie: $0.key, muster: h.muster, cent: mitte(h)) }
        }
        let offen = alle.filter { $0.value.offen.count > 1 && !unbekannt.contains($0.key) }
        guard offen.count >= 5 else { return [] }
        return offen.sorted { ($0.value.offen.count, $0.value.cent.reduce(0, +), $1.key) > ($1.value.offen.count, $1.value.cent.reduce(0, +), $0.key) }.prefix(10).map { name, h in
            // Was kosten andere Händler, die genauso bezahlt werden? Im Test an echten Konten war in vier von fünf Fällen die
            // richtige Kategorie dabei, mit immer denselben drei Vorschlägen nur in zwei von fünf.
            var punkte = Dictionary(uniqueKeysWithValues: ueblich[h.muster].enumerated().map { (liste($1), 0.01 / Double($0 + 1)) })
            for b in bekannt where b.kategorie != sonstiges {
                punkte[b.kategorie, default: 0] += min(b.cent, mitte(h)) / max(b.cent, mitte(h)) * (b.muster == h.muster ? 1 : 0.05)
            }
            let beste = punkte.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3).map(\.key)
            return Frage(haendler: name, buchungen: h.offen.sorted { (ausgaben[$0].buchung.datum ?? .distantPast, $1) > (ausgaben[$1].buchung.datum ?? .distantPast, $0) },
                         vorschlaege: beste)
        }
    }

    /// Einkauf, Lastschrift, alles andere.
    private static func gruppe(_ b: Regelbuchung) -> Int {
        let z = Zahlungsart(b)
        return z.istEinkauf ? 0 : z.istEinzug ? 1 : 2
    }
    /// Solange die App kaum Händler kennt, je `gruppe`.
    private static let ueblich = [["essen_alltag", "gastronomie", "shopping"], ["abos_digital", "versicherungen", "wohnen_kredit"], ["shopping", "wohnen_kredit", "freizeit"]]
}
