import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide und `Tests/Rechenfaelle.json` dazu. Sonst sagt eine App „Reicht“ und die andere „Knapp“.

/// Reicht das Geld? Verglichen wird mit dem, was gleich lange Zeiträume des letzten halben Jahres wirklich gekostet haben.
/// In ganzen Cent und mit Rängen statt Zwischenwerten: So kommen beide Apps auf den Cent zum selben Ergebnis.
struct Vorschau: Equatable, Sendable {
    enum Urteil: String, Codable, Sendable { case reicht, knapp, reichtNicht }

    struct Zahlung: Equatable, Sendable {
        let datum: Date
        /// Wo es nur um Ausgaben geht, positiv.
        let cent: Int
    }

    /// Was an einem Tag ab heute (0) ansteht, positiv.
    struct Posten: Equatable, Sendable { let tag: Int, cent: Int }

    /// So viele Tage muss das Geld reichen.
    let tage: Int
    /// So viele Tage Umsätze liegen der Vorschau zugrunde.
    let rueckblick: Int
    /// Ohne Vorgemerktes, Puffer und Dispo.
    let verfuegbar: Int
    /// Was jeder vergleichbare Zeitraum gebraucht hätte, feste Posten eingerechnet, aufsteigend.
    let bedarf: [Int]
    /// Der Alltag eines mittleren Monats.
    let monat: Int
    /// Selten und groß, darum nicht eingerechnet. Neueste zuerst.
    let grosse: [Zahlung]
    /// Der Tag mit dem wenigsten Geld bei mittlerem Alltag. 0 ist heute.
    let engster: Int
    /// Die Bank verrät nicht, was im Kontostand steckt. Dann verbietet sich ein „Reicht“.
    let unsicher: Bool

    /// Aus zwei Monaten war im Rücktest auf einem Konto fast jedes vierte „Reicht“ falsch, darum mindestens ein Vierteljahr.
    static func mindestens(_ tage: Int) -> Int { max(90, 4 * tage) }

    /// So viele Tage Umsätze fehlen noch für ein Urteil.
    static func fehlen(tage: Int, beginn: Date, heute: Date, _ kalender: Calendar) -> Int {
        max(0, mindestens(tage) - kalender.tage(von: beginn, bis: heute))
    }

    /// `alltag`: alle Ausgaben ohne feste Posten, eigene Überträge und voll erstattete Käufe. Kommt bis dahin sicher Geld
    /// (`eingaenge`), zählt der tiefste Punkt. `nil`, solange Umsätze fehlen.
    init?(verfuegbar: Int, alltag: [Zahlung], fest: [Posten], eingaenge: [Posten] = [], tage: Int, beginn: Date, heute: Date,
          unsicher: Bool = false, _ kalender: Calendar) {
        let vorhanden = kalender.tage(von: beginn, bis: heute)
        guard tage > 0, vorhanden >= Self.mindestens(tage) else { return nil }
        let n = min(vorhanden, max(180, 4 * tage))
        let zahlungen = alltag.map { (tag: n - kalender.tage(von: $0.datum, bis: heute), zahlung: $0) }.filter { (0..<n).contains($0.tag) }
        var jeTag = [Int](repeating: 0, count: n)
        for z in zahlungen { jeTag[z.tag] += z.zahlung.cent }
        // Das Doppelte des mittleren Monats entscheidet, was selten und groß ist. Eine einzelne Zahlung verschiebt ihn kaum.
        let monate = (0...(n - 30)).map { jeTag[$0..<($0 + 30)].reduce(0, +) }.sorted(), monat = monate[(monate.count - 1) / 2]
        let grosse = zahlungen.filter { 2 * $0.zahlung.cent > monat }
        for z in grosse { jeTag[z.tag] -= z.zahlung.cent }

        var plan = [Int](repeating: 0, count: tage)
        for p in fest where p.tag < tage { plan[max(0, p.tag)] += p.cent }
        for p in eingaenge where p.tag < tage { plan[max(0, p.tag)] -= p.cent }
        self.bedarf = (0...(n - tage)).map { ab in
            var summe = 0, hoechstens = 0
            for t in 0..<tage {
                summe += plan[t] + jeTag[ab + t]
                hoechstens = max(hoechstens, summe)
            }
            return hoechstens
        }.sorted()
        var bisher = 0, tiefster = (tag: 0, weg: 0)
        for t in 0..<tage {
            bisher += plan[t]
            let weg = bisher + monat * (t + 1) / 30
            if weg > tiefster.weg { tiefster = (t, weg) }
        }
        (self.monat, engster) = (monat, tiefster.tag)
        self.grosse = grosse.map(\.zahlung).sorted { ($0.datum, $0.cent) > ($1.datum, $1.cent) }
        (self.tage, rueckblick, self.verfuegbar, self.unsicher) = (tage, n, verfuegbar, unsicher)
    }

    // MARK: - Urteil

    var urteil: Urteil { urteil(verfuegbar) }

    /// Dieselbe Rechnung mit mehr oder weniger Geld, für „Kann ich mir das leisten?“.
    func urteil(_ geld: Int) -> Urteil {
        let zuTeuer = bedarf.count { $0 > geld }
        if zuTeuer <= ausreisser { return unsicher ? .knapp : .reicht }
        return bedarf.count - zuTeuer <= ausreisser ? .reichtNicht : .knapp
    }

    /// So viele Zeiträume dürfen gegen ein klares Urteil sprechen: höchstens jeder fünfte, bei kurzem Rückblick weniger.
    /// Gelöst nach k: 5 · (k · Rückblick + Zeiträume · Tage) ≤ Zeiträume · (Rückblick + Tage).
    private var ausreisser: Int { bedarf.count * (rueckblick - 4 * tage) / (5 * rueckblick) }

    /// Mit weniger Geld reicht es voraussichtlich nicht.
    var grenze: Int { bedarf[ausreisser] }

    /// So viel fehlt zu einem „Reicht“. 0, wenn es reicht.
    var luecke: Int { max(0, bedarf[bedarf.count - 1 - ausreisser] - verfuegbar) }

    /// Was üblicherweise weggeht.
    var spanne: (von: Int, bis: Int) {
        let n = bedarf.count, r = 10 * rueckblick
        let oben = min(n - 1, (9 * (rueckblick + tage) * n + r - 1) / r - 1)
        return (bedarf[n - 1 - oben], bedarf[oben])
    }

    /// Die Spanne in Euro, auf 10 € gerundet, oben immer aufgerundet.
    var gerundet: (von: Int, bis: Int) {
        let s = spanne
        return ((s.von + 500) / 1000 * 10, (s.bis + 999) / 1000 * 10)
    }

    /// In so vielen von zehn vergleichbaren Zeiträumen hätte es gereicht, abgerundet.
    var vonZehn: Int { 10 * bedarf.count { $0 <= verfuegbar } / bedarf.count }

    // MARK: - Früher

    /// Die Stände am Ende jedes der letzten `tage` Tage bis gestern, älteste zuerst: der gebuchte Stand von jetzt ohne alles,
    /// was danach kam. Buchungen mit Vorzeichen.
    static func tagesstaende(jetzt: Int, _ buchungen: [Zahlung], tage: Int, heute: Date, _ kalender: Calendar) -> [Int] {
        guard tage > 0 else { return [] }
        var jeTag = [Int](repeating: 0, count: tage + 1)
        for b in buchungen { jeTag[max(0, min(tage, tage - kalender.tage(von: b.datum, bis: heute)))] += b.cent }
        var staende = [Int](repeating: 0, count: tage), stand = jetzt
        for i in stride(from: tage - 1, through: 0, by: -1) {
            stand -= jeTag[i + 1]
            staende[i] = stand
        }
        return staende
    }

    /// Wie tief das Konto im Monat üblicherweise geht: der mittlere der niedrigsten Stände der letzten sechs vollen Monate.
    /// `nil` unter drei Monaten.
    static func tiefststand(_ tagesstaende: [Int], heute: Date, _ kalender: Calendar) -> Int? {
        func index(_ monat: Int) -> Int { tagesstaende.count - kalender.tage(von: kalender.termin(1, monate: monat, nach: heute), bis: heute) }
        let tiefste = (1...6).compactMap { m in index(-m) < 0 ? nil : tagesstaende[index(-m)..<index(1 - m)].min() }.sorted()
        return tiefste.count < 3 ? nil : tiefste[(tiefste.count - 1) / 2]
    }
}
