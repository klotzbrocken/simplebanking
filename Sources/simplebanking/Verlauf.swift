import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide. Sonst zeigen die Apps verschiedene Kurven.

/// Der Finanzausblick, Tag für Tag: 30 Tage, mindestens aber bis zum Gehalt.
/// K[t] = K[t-1] + feste Einnahmen + Fixkosten (beide mit Vorzeichen) - ein normaler Tag. Geld ohne festen Termin zählt erst, wenn es da ist.
/// `Vorschau` liest das Urteil am Tiefpunkt dieser Kurve ab. Was an festen Tagen kommt und geht, sammelt jede App selbst.
/// shortcut: nur Einzelkonto, kein Wochentagsprofil, keine Szenarien.
enum Prognose {
    /// Heute und die 29 Tage danach.
    static let horizont = 30

    struct Ereignis: Equatable {
        let tag: Int
        let name: String
        /// Mit Vorzeichen: Einnahmen positiv.
        let cent: Int
        var gehalt = false
        var sparen = false
        /// Schon auf dem Weg, aber im Kontostand noch nicht abgezogen.
        var vorgemerkt = false
    }

    struct Tag: Equatable {
        let tag: Int
        let datum: Date
        /// Tagesendstand.
        let stand: Int
        /// Der Alltag dieses Tages, positiv.
        let variabel: Int
        let ereignisse: [Ereignis]
    }

    /// Wie belastbar die Alltagsausgaben sind, nach der Länge der Historie (Lastenheft 4.4).
    enum Basis: Equatable { case voll, mittel, knapp, keine }

    struct Rate: Equatable {
        /// Vollständige Tage Historie.
        let tage: Int
        /// Der Alltag an einem normalen Tag (`Vorschau.Alltag`). `nil` unter 14 Tagen.
        let amTag: Int?
        var basis: Basis {
            switch tage {
            case 90...: .voll
            case 30...: .mittel
            case 14...: .knapp
            default: .keine
            }
        }
    }

    /// Gehalt nur, wenn schon eins kam: Seine Höhe wird fortgeschrieben, keine erfunden.
    enum Lohn: Equatable { case geplant, keins, ausgeschaltet, ausgeblieben(seit: Date) }

    struct Verspaetet: Equatable { let name: String, datum: Date }

    struct Ergebnis: Equatable {
        let tage: [Tag]
        let rate: Rate
        let lohn: Lohn
        /// Regelmäßige Einnahmen, die schon da sein müssten. Eingeplant werden sie erst wieder zum nächsten Termin.
        var verspaetet: [Verspaetet] = []
        /// Das nächste Gehalt. Ein überfälliges liegt nicht in der Zukunft.
        var gehaltAm: Date?
        /// Geteilt wie das Blatt „Bis zum Gehalt“: Der erste Teil nennt dieselben Beträge, der zweite beginnt mit dem Gehalt.
        /// Kommt in dieser Zeit keins, bleibt es ein Teil.
        var abschnitte: [Ergebnis] {
            let n = gehaltAm.map { g in max(1, tage.prefix { $0.datum < g }.count) } ?? tage.count
            return [tage.prefix(n), tage.dropFirst(n)].filter { !$0.isEmpty }.map { Ergebnis(tage: Array($0), rate: rate, lohn: lohn, gehaltAm: gehaltAm) }
        }
        var ende: Tag { tage[tage.count - 1] }
        var tief: Tag { tage.tief }
        /// Nur das Gehalt.
        var einnahmen: Int { tage.flatMap(\.ereignisse).filter(\.gehalt).reduce(0) { $0 + $1.cent } }
        /// Andere Einnahmen mit festem Termin.
        var regelmaessig: Int { tage.flatMap(\.ereignisse).filter { $0.cent > 0 && !$0.gehalt }.reduce(0) { $0 + $1.cent } }
        var alltag: Int { tage.reduce(0) { $0 + $1.variabel } }
        var fixkosten: Int { tage.flatMap(\.ereignisse).filter { $0.cent < 0 && !$0.sparen && !$0.vorgemerkt }.reduce(0) { $0 - $1.cent } }
        var vorgemerkt: Int { tage.flatMap(\.ereignisse).filter(\.vorgemerkt).reduce(0) { $0 - $1.cent } }
        var sparraten: Int { tage.flatMap(\.ereignisse).filter { $0.cent < 0 && $0.sparen }.reduce(0) { $0 - $1.cent } }
        /// Kontostand jetzt, vor dem, was heute noch fällig ist.
        var start: Int { anfang(tage[0]) }
        /// Was nach allem Festen bleibt. Ohne Puffer ist es die Zahl, die in der App „frei“ heißt.
        var frei: Int { start - fixkosten - sparraten - vorgemerkt }
        /// Stand zu Beginn eines Tages, damit das Tagesdetail nachrechenbar ist.
        func anfang(_ t: Tag) -> Int { t.stand - t.ereignisse.reduce(0) { $0 + $1.cent } + t.variabel }
        /// Erster Tag unter null.
        var minus: Tag? { unter(0) }
        func unter(_ grenze: Int) -> Tag? { tage.first { $0.stand < grenze } }
    }

    // MARK: - Verlauf

    /// Tag 0 ist heute und zählt ganz, so wie in „frei pro Tag“.
    static func verlauf(_ tage: Int = horizont, start: Int, amTag: Int = 0, ereignisse: [Ereignis], heute: Date, kalender: Calendar = .current) -> [Tag] {
        var stand = start
        return (0..<tage).map { t in
            let heutige = ereignisse.filter { $0.tag == t }
            stand += heutige.reduce(0) { $0 + $1.cent } - amTag
            return Tag(tag: t, datum: kalender.date(byAdding: .day, value: t, to: heute) ?? heute, stand: stand, variabel: amTag, ereignisse: heutige)
        }
    }

    // MARK: - Beschriftung

    /// Welche Tage im Diagramm einen Namen bekommen (Lastenheft 6.3): ab R = max(50 €, 5 % des
    /// Startstands), Gehalt und größte Belastung zuerst, höchstens vier. Rechnet nichts, beschriftet nur.
    static func beschriftet(_ e: Ergebnis) -> [Int] {
        let r = max(5_000, abs(e.tage[0].stand) / 20)
        let kandidaten = e.tage.filter { t in abs(t.ereignisse.reduce(0) { $0 + $1.cent }) >= r }
        let sortiert = kandidaten.sorted { a, b in
            let ga = a.ereignisse.contains(where: \.gehalt), gb = b.ereignisse.contains(where: \.gehalt)
            if ga != gb { return ga }
            return abs(a.ereignisse.reduce(0) { $0 + $1.cent }) > abs(b.ereignisse.reduce(0) { $0 + $1.cent })
        }
        // Mindestens vier Tage Abstand, sonst überlagern sich die Namen. Der wichtigere bleibt.
        var gewaehlt: [Int] = []
        for t in sortiert where gewaehlt.count < 4 && gewaehlt.allSatisfy({ abs($0 - t.tag) >= 4 }) { gewaehlt.append(t.tag) }
        return gewaehlt.sorted()
    }
}

extension [Prognose.Tag] {
    /// Der tiefste Tagesendstand, bei Gleichstand der früheste.
    var tief: Prognose.Tag { reduce(self[0]) { $1.stand < $0.stand ? $1 : $0 } }
}
