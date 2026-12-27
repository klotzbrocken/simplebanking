import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide. Sonst rechnet eine App bis zum Gehalt und die andere bis zum Nebenjob.

/// Auf welches Geld Verlass ist.
enum Eingaenge {
    /// Was die Regeln von einem Eingang wissen müssen. Jede App füllt es aus ihrer eigenen Buchung.
    struct Eingang: Equatable, Sendable {
        /// Der Zahler, so wie die Liste ihn zeigt.
        let name: String
        let datum: Date
        let cent: Int
        var gehalt = false
    }

    // MARK: - Gehalt

    /// Die Gehälter, nach denen sich „bis zum Gehalt“ richtet, als Stellen in `e`. Zahlen mehrere, ist es der mit dem höchsten
    /// der letzten 41 Tage (ein Monat, fünf Tage zu früh, fünf zu spät). Fing jemand erst 20 Tage nach dessen letztem an, ist es
    /// der neue Arbeitgeber.
    static func gehaelter(_ e: [Eingang], heute: Date) -> [Int] {
        let alle = e.indices.filter { e[$0].gehalt }
        let jeder = Dictionary(grouping: alle) { e[$0].name }.mapValues { $0.map { e[$0].datum } }
        func abgeloest(_ name: String) -> Bool {
            guard let zuletzt = jeder[name]?.max() else { return false }
            return jeder.values.contains { $0.min().map { $0 > zuletzt.addingTimeInterval(20 * 86400) } ?? false }
        }
        let laufend = alle.filter { e[$0].datum > heute.addingTimeInterval(-41 * 86400) && !abgeloest(e[$0].name) }
        let wer = laufend.max { e[$0].cent < e[$1].cent } ?? alle.max { e[$0].datum < e[$1].datum }
        return alle.filter { e[$0].name == wer.map { e[$0].name } }
    }

    // MARK: - Reihen

    /// Ein Zahler, der jeden Monat etwa gleich viel schickt.
    struct Reihe: Equatable, Sendable {
        /// Die letzte Zahlung der Reihe und alles von diesem Zahler, als Stellen in der Liste.
        let letzte: Int, alle: [Int]
        /// So viele Monate nacheinander kam das Geld, mindestens drei.
        let mal: Int
        let tag: Int, termin: Date
        /// Der Termin ist so lange her, dass nichts mehr kommt.
        let vorbei: Bool
    }

    /// Wer drei Monate nacheinander um denselben Tag herum (fünf Tage) etwa gleich viel (25 %) gezahlt hat, zahlt wieder.
    /// Zahlt er dazwischen noch mehrmals mindestens halb so viel, kommt sein Geld öfter, und der gleiche Tag war Zufall.
    /// Immer mit der ganzen Historie: Fiele der Anfang einer ausgefallenen Reihe heraus, zählte der Rest als etwas Neues.
    /// shortcut: höchstens eine Reihe je Zahler, zwei brauchen eine Zuordnung wie bei Verträgen.
    static func reihen(_ e: [Eingang], heute: Date, _ kalender: Calendar) -> [Reihe] {
        Dictionary(grouping: e.indices) { e[$0].name }.values.compactMap { gruppe in
            let alle = gruppe.sorted { e[$0].datum < e[$1].datum }
            for letzte in alle.reversed() {
                let betrag = e[letzte].cent
                var kette = [letzte]
                while let davor = kalender.date(byAdding: .month, value: -1, to: e[kette[0]].datum), let u = alle.filter({ u in
                    abs(e[u].datum.timeIntervalSince(davor)) < 5.5 * 86400 && 4 * abs(e[u].cent - betrag) <= max(e[u].cent, betrag)
                }).min(by: { abs(e[$0].cent - betrag) < abs(e[$1].cent - betrag) }) { kette.insert(u, at: 0) }
                guard kette.count >= 3 else { continue }
                let seit = e[kette[kette.count - 3]].datum
                let dazwischen = alle.filter { u in
                    e[u].datum > seit && 2 * e[u].cent >= betrag && !kette.contains { abs(e[$0].datum.timeIntervalSince(e[u].datum)) < 5.5 * 86400 }
                }
                guard dazwischen.count < 2 else { continue }
                let tag = kalender.stichtag(kette.suffix(3).map { e[$0].datum })
                let termin = kalender.folgetermin(tag, monate: 1, nach: e[letzte].datum)
                let vorbei = kalender.tage(von: termin, bis: heute) > Faelligkeit.verzug(monate: 1)
                // Kam danach noch etwas, zahlt jemand anders als bisher.
                if vorbei, alle.last != letzte { return nil }
                return Reihe(letzte: letzte, alle: alle, mal: kette.count, tag: tag, termin: termin, vorbei: vorbei)
            }
            return nil
        }.sorted { ($0.termin, $0.letzte) < ($1.termin, $1.letzte) }
    }
}
