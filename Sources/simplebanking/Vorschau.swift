import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide und `Tests/Rechenfaelle.json` dazu. Sonst sagt eine App „Reicht“ und die andere „Knapp“.

/// Reicht das Geld? Nein, wenn es im erwarteten Verlauf ausgeht, den auch die Kurve zeigt. Ja, wenn es für das obere Ende der Spanne
/// reicht: was gleich lange Zeiträume des letzten halben Jahres wirklich gekostet haben. Dazwischen ist es knapp.
/// In ganzen Cent und mit Rängen statt Zwischenwerten: So kommen beide Apps auf den Cent zum selben Ergebnis.
struct Vorschau: Equatable, Sendable {
    enum Urteil: String, Codable, Sendable { case reicht, knapp, reichtNicht }

    struct Zahlung: Equatable, Sendable {
        let datum: Date
        /// Wo es nur um Ausgaben geht, positiv.
        let cent: Int
        /// Der Empfänger, damit eine monatliche Abrechnung nicht als selten gilt.
        var wer = ""
    }

    /// Was an einem Tag ab heute (0) ansteht, positiv.
    struct Posten: Equatable, Sendable { let tag: Int, cent: Int }

    /// So viele Tage muss das Geld reichen, heute mitgezählt.
    let tage: Int
    /// So viele Tage Umsätze liegen der Vorschau zugrunde.
    let rueckblick: Int
    /// Ohne Vorgemerktes, Puffer und Dispo.
    let verfuegbar: Int
    /// Alle festen Posten in diesem Zeitraum.
    let fest: Int
    /// Was im erwarteten Verlauf hereinkommt.
    let kommt: Int
    /// Was jeder vergleichbare Zeitraum gebraucht hätte, feste Posten eingerechnet, aufsteigend.
    let bedarf: [Int]
    /// Der übliche Alltag in 30 Tagen.
    let monat: Int
    /// Selten und groß, darum nicht eingerechnet. Neueste zuerst.
    let grosse: [Zahlung]
    /// Der Tag mit dem wenigsten Geld im erwarteten Verlauf, der Tiefpunkt der Kurve. 0 ist heute.
    let engster: Int
    /// So viel braucht es bis dahin. Mit weniger Geld reicht es voraussichtlich nicht.
    let grenze: Int
    /// Dasselbe, wenn nur das Geld kommt, auf das Verlass ist.
    let grenzeSicher: Int
    /// Was bis zum Gehalt für ein „Reicht“ nötig ist (`genug`), wenn dieser Zeitraum darüber hinausgeht.
    private let davor: Int
    /// Die Bank verrät nicht, was im Kontostand steckt. Dann verbietet sich ein „Reicht“.
    let unsicher: Bool

    /// Aus zwei Monaten war im Rücktest auf einem Konto fast jedes vierte „Reicht“ falsch, darum mindestens ein Vierteljahr.
    static func mindestens(_ tage: Int) -> Int { max(90, 4 * tage) }

    /// So viele Tage Umsätze fehlen noch für ein Urteil.
    static func fehlen(tage: Int, beginn: Date, heute: Date, _ kalender: Calendar) -> Int {
        max(0, mindestens(tage) - kalender.tage(von: beginn, bis: heute))
    }

    /// `alltag`: alle Ausgaben ohne feste Posten, eigene Überträge und voll erstattete Käufe. `eingaenge`: Geld, auf das ein „Reicht“
    /// bauen darf (`Eingaenge.verlaesslich`). `erwartet` und `sonstige`: was die Kurve einplant. `davor`: Was für 30 Tage reicht, muss
    /// auch bis zum Gehalt reichen, hier steht dessen `genug`. `nil`, solange Umsätze fehlen.
    init?(verfuegbar: Int, alltag: [Zahlung], fest: [Posten], eingaenge: [Posten] = [], erwartet: [Posten] = [], sonstige: [Zahlung] = [],
          davor: Int = 0, tage: Int, beginn: Date, heute: Date, unsicher: Bool = false, _ kalender: Calendar) {
        let vorhanden = kalender.tage(von: beginn, bis: heute)
        guard tage > 0, vorhanden >= Self.mindestens(tage) else { return nil }
        let n = min(vorhanden, max(180, 4 * tage))
        let (monat, grosse) = Self.ueblich(alltag, beginn: beginn, heute: heute, kalender) ?? (0, [])
        let sonst = Self.mittlererMonat(sonstige, beginn: beginn, heute: heute, kalender) ?? 0
        var jeTag = Self.jeTag(alltag, tage: n, heute: heute, kalender)
        for (t, cent) in Self.jeTag(grosse, tage: n, heute: heute, kalender).enumerated() { jeTag[t] -= cent }

        func plan(_ kommt: [Posten]) -> [Int] {
            var plan = [Int](repeating: 0, count: tage)
            for p in fest where p.tag < tage { plan[max(0, p.tag)] += p.cent }
            for p in kommt where p.tag < tage { plan[max(0, p.tag)] -= p.cent }
            return plan
        }
        /// Der Tag mit dem wenigsten Geld, und was bis dahin weg ist.
        func tiefster(_ plan: [Int], _ dazu: (Int) -> Int) -> (tag: Int, weg: Int) {
            var summe = 0, tief = (tag: 0, weg: Int.min)
            for t in plan.indices {
                summe += plan[t] + dazu(t)
                if summe > tief.weg { tief = (t, summe) }
            }
            return tief
        }
        let sicher = plan(eingaenge)
        bedarf = (0...(n - tage)).map { ab in tiefster(sicher) { jeTag[ab + $0] }.weg }.sorted()
        grenzeSicher = tiefster(sicher) { Self.anteil(monat, $0) }.weg
        (engster, grenze) = tiefster(plan(erwartet)) { Self.anteil(monat, $0) - Self.anteil(sonst, $0) }
        (self.monat, self.grosse, self.tage, rueckblick) = (monat, grosse, tage, n)
        (self.verfuegbar, self.unsicher, self.davor) = (verfuegbar, unsicher, davor)
        self.fest = fest.reduce(0) { $0 + ($1.tag < tage ? $1.cent : 0) }
        kommt = erwartet.reduce(sonst * tage / 30) { $0 + ($1.tag < tage ? $1.cent : 0) }
    }

    // MARK: - Ein üblicher Monat

    /// Was in 30 Tagen üblicherweise zusammenkommt: der mittlere aller 30-Tage-Zeiträume des letzten halben Jahres.
    /// Unter 30 Tagen Umsätzen hochgerechnet, unter 14 `nil`: Fehlende Umsätze sind keine sparsame Zeit.
    static func mittlererMonat(_ zahlungen: [Zahlung], beginn: Date, heute: Date, _ kalender: Calendar) -> Int? {
        let n = min(180, kalender.tage(von: beginn, bis: heute))
        guard n >= 14 else { return nil }
        let jeTag = jeTag(zahlungen, tage: n, heute: heute, kalender)
        guard n >= 30 else { return jeTag.reduce(0, +) * 30 / n }
        let monate = (0...(n - 30)).map { jeTag[$0..<($0 + 30)].reduce(0, +) }.sorted()
        return monate[(monate.count - 1) / 2]
    }

    /// Der übliche Alltag in 30 Tagen, für Urteil und Kurve. Ohne das, was selten und groß ist: über einem halben mittleren Monat auf
    /// einmal, und nicht in jedem zweiten Monat an denselben Empfänger wie eine Kreditkartenabrechnung.
    static func ueblich(_ alltag: [Zahlung], beginn: Date, heute: Date, _ kalender: Calendar) -> (monat: Int, grosse: [Zahlung])? {
        guard let mitte = mittlererMonat(alltag, beginn: beginn, heute: heute, kalender) else { return nil }
        let n = min(180, kalender.tage(von: beginn, bis: heute))
        func gross(_ z: Zahlung) -> Bool { 2 * z.cent > mitte && (1...n).contains(kalender.tage(von: z.datum, bis: heute)) }
        let oft = Set(Dictionary(grouping: alltag.filter(gross), by: \.wer).filter { _, z in
            Set(z.map { kalender.dateComponents([.year, .month], from: $0.datum) }).count >= max(2, n / 60)
        }.keys)
        let grosse = alltag.filter { gross($0) && !oft.contains($0.wer) }.sorted { ($0.datum, $0.cent) > ($1.datum, $1.cent) }
        let rest = alltag.filter { !gross($0) || oft.contains($0.wer) }
        return (mittlererMonat(rest, beginn: beginn, heute: heute, kalender) ?? 0, grosse)
    }

    /// Was von einem Monat auf Tag `t` entfällt. Heute ist Tag 0 und zählt ganz, alle 30 ergeben genau den Monat.
    static func anteil(_ monat: Int, _ t: Int) -> Int { monat * (t + 1) / 30 - monat * t / 30 }

    /// Die Summe jedes der letzten `tage` Tage bis gestern, ältester zuerst.
    private static func jeTag(_ zahlungen: [Zahlung], tage: Int, heute: Date, _ kalender: Calendar) -> [Int] {
        var jeTag = [Int](repeating: 0, count: tage)
        for z in zahlungen {
            let t = tage - kalender.tage(von: z.datum, bis: heute)
            if jeTag.indices.contains(t) { jeTag[t] += z.cent }
        }
        return jeTag
    }

    // MARK: - Urteil

    var urteil: Urteil { urteil(verfuegbar) }

    /// Dieselbe Rechnung mit mehr oder weniger Geld, für „Kann ich mir das leisten?“.
    func urteil(_ geld: Int) -> Urteil { geld < grenze ? .reichtNicht : unsicher || geld < genug ? .knapp : .reicht }

    /// Ab so viel Geld heißt es „Reicht“: Es deckt auch das obere Ende der Spanne, und zwar so gerundet, wie es dasteht.
    var genug: Int { fest + alltag.bis }

    /// So viel fehlt zu einem „Reicht“, auf 10 € aufgerundet. 0, wenn es reicht.
    var luecke: Int { Self.auf10(max(0, genug - verfuegbar)) }

    /// So viel brauchte es zuletzt, von einem billigen bis zu einem teuren Zeitraum, der mittlere Alltag immer mit drin. Ab einem Neuntel
    /// des Rückblicks (19 von 180 Tagen) sind das der billigste und der teuerste, vorher fallen die äußersten weg.
    var spanne: (von: Int, bis: Int) {
        let n = bedarf.count, r = 10 * rueckblick
        let oben = min(n - 1, (9 * (rueckblick + tage) * n + r - 1) / r - 1)
        return (min(bedarf[n - 1 - oben], grenzeSicher), max(bedarf[oben], grenzeSicher, davor))
    }

    /// In so vielen von zehn vergleichbaren Zeiträumen hätte es gereicht, abgerundet. Alle zehn nur, wenn es auch jetzt reicht.
    /// `nil`, wenn es meistens gereicht hätte und jetzt trotzdem voraussichtlich nicht: Beides nebeneinander wären zwei Antworten.
    var vonZehn: Int? {
        let n = min(verfuegbar < genug ? 9 : 10, 10 * bedarf.count { $0 <= verfuegbar } / bedarf.count)
        return urteil == .reichtNicht && n >= 5 ? nil : n
    }

    // MARK: - Woraus das Urteil folgt

    /// Was nach allem Festen bleibt. Bis zum Gehalt ist es die Zahl, die in der App „frei“ heißt.
    var frei: Int { verfuegbar - fest }

    /// Was der Alltag in so einem billigen und so einem teuren Zeitraum kostete, auf 10 € nach außen gerundet.
    var alltag: (von: Int, bis: Int) { (-Self.auf10(fest - spanne.von), Self.auf10(spanne.bis - fest)) }

    /// Was der Alltag im Mittel kostet. Damit rechnet auch die Kurve.
    var mittel: Int { monat * tage / 30 }

    /// Der Tiefpunkt der Kurve und die Stände, zwischen denen er wohl liegt, auf 10 € nach außen gerundet. Der Puffer liegt mit auf
    /// dem Konto. Es reicht, wenn `von` nicht darunter fällt.
    func tief(puffer: Int) -> (stand: Int, von: Int, bis: Int) {
        (puffer + verfuegbar - grenze, puffer - Self.auf10(genug - verfuegbar), puffer + Self.auf10(verfuegbar - min(spanne.von, grenze)))
    }

    /// Auf 10 € aufgerundet, auch unter null.
    private static func auf10(_ cent: Int) -> Int { (cent > 0 ? cent + 999 : cent) / 1000 * 1000 }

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
