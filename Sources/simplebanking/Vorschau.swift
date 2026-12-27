import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide und `Tests/Rechenfaelle.json` dazu. Sonst sagt eine App „Reicht“ und die andere „Knapp“.

/// Reicht das Geld? Eine einzige Rechnung, dieselbe wie in der Kurve: Kontostand, feste Posten, feste Einnahmen und ein normaler Alltag.
/// Ja, wenn auch am engsten Tag noch eine Woche Alltag übrig ist. Nein, wenn schon das Feste nicht passt oder mehr als eine Woche fehlt.
/// Dazwischen ist es knapp. Gerechnet wird in ganzen Cent, so kommen beide Apps zum selben Ergebnis.
struct Vorschau: Equatable, Sendable {
    enum Urteil: String, Codable, Sendable { case reicht, knapp, reichtNicht }

    struct Zahlung: Equatable, Sendable {
        let datum: Date
        /// Wo es nur um Ausgaben geht, positiv.
        let cent: Int
        /// Der Empfänger, damit eine monatliche Abrechnung nicht als einmalig gilt.
        var wer = ""
    }

    /// Was an einem normalen Tag weggeht: alles außer festen Posten.
    struct Alltag: Equatable, Sendable {
        /// In ganzen Euro, hier als Cent.
        let amTag: Int
        /// Aus so vielen Tagen Umsätzen, höchstens 180.
        var tage = 180
        /// Einmalige Ausgaben, die darin fehlen. Neueste zuerst.
        var einmalige: [Zahlung] = []
    }

    /// So viele Tage muss das Geld reichen, heute mitgezählt.
    let tage: Int
    /// Der Kontostand ohne Puffer und Dispo.
    let verfuegbar: Int
    /// Was in dieser Zeit fest abgeht, auch Vorgemerktes, und was fest hereinkommt.
    let fest: Int, kommt: Int
    let alltag: Alltag
    /// Der Tag mit dem wenigsten Geld, der Tiefpunkt der Kurve. 0 ist heute.
    let engster: Int
    /// So viel braucht es bis dahin, und so viel bräuchten die festen Posten allein.
    let bedarf: Int, bedarfFest: Int
    /// Die Bank verrät nicht, was im Kontostand steckt. Dann verbietet sich ein „Reicht“.
    let unsicher: Bool

    /// So viele Tage Umsätze braucht ein Urteil. Aus zwei Monaten war im Rücktest auf einem Konto fast jedes vierte „Reicht“ falsch.
    static let mindestens = 90

    /// So viele Tage Umsätze fehlen noch für ein Urteil.
    static func fehlen(beginn: Date, heute: Date, _ kalender: Calendar) -> Int { max(0, mindestens - kalender.tage(von: beginn, bis: heute)) }

    /// `ereignisse`: was an festen Tagen abgeht und hereinkommt, dieselbe Liste wie für die Kurve. `nil`, solange Umsätze fehlen.
    init?(verfuegbar: Int, alltag: Alltag?, ereignisse: [Prognose.Ereignis], tage: Int, beginn: Date, heute: Date, unsicher: Bool = false, _ kalender: Calendar) {
        guard tage > 0, let alltag, Self.fehlen(beginn: beginn, heute: heute, kalender) == 0 else { return nil }
        func tief(_ amTag: Int) -> Prognose.Tag {
            Prognose.verlauf(tage, start: 0, amTag: amTag, ereignisse: ereignisse, heute: heute, kalender: kalender).tief
        }
        let mitAlltag = tief(alltag.amTag), dabei = ereignisse.filter { $0.tag < tage }
        (engster, bedarf, bedarfFest) = (mitAlltag.tag, -mitAlltag.stand, -tief(0).stand)
        (self.tage, self.verfuegbar, self.alltag, self.unsicher) = (tage, verfuegbar, alltag, unsicher)
        (fest, kommt) = (dabei.reduce(0) { $0 - min(0, $1.cent) }, dabei.reduce(0) { $0 + max(0, $1.cent) })
    }

    // MARK: - Urteil

    var urteil: Urteil { urteil(verfuegbar) }

    /// Dieselbe Rechnung mit mehr oder weniger Geld, für „Kann ich mir das leisten?“.
    func urteil(_ geld: Int) -> Urteil { geld < grenze ? .reichtNicht : unsicher || geld < genug ? .knapp : .reicht }

    /// So viel muss für ein „Reicht“ übrig bleiben, und so viel darf für ein „Knapp“ fehlen.
    private var woche: Int { 7 * alltag.amTag }

    /// Mit weniger Geld reicht es voraussichtlich nicht.
    var grenze: Int { max(bedarfFest, bedarf - woche) }

    /// Ab so viel Geld heißt es „Reicht“.
    var genug: Int { bedarf + woche }

    /// So viel fehlt zu einem „Reicht“, auf 10 € aufgerundet. 0, wenn es reicht.
    var luecke: Int { (max(0, genug - verfuegbar) + 999) / 1000 * 1000 }

    // MARK: - Woraus das Urteil folgt

    /// Was nach allem Festen bleibt. Bis zum Gehalt ist es die Zahl, die in der App „frei“ heißt.
    var frei: Int { verfuegbar - fest }

    /// Der Stand am engsten Tag, der Tiefpunkt der Kurve. Der Puffer liegt mit auf dem Konto.
    func tief(puffer: Int) -> Int { puffer + verfuegbar - bedarf }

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

extension Vorschau.Alltag {
    /// Ein normaler Monat, geteilt durch 30: der mittlere aller 30-Tage-Zeiträume des letzten halben Jahres. Ein teurer Monat zieht ihn
    /// nicht hoch, einen Durchschnitt schon. Unter 30 Tagen Umsätzen gilt der Durchschnitt, unter 14 gibt es nichts: Fehlende Umsätze sind
    /// keine sparsame Zeit.
    /// Einmalig ist, was mehr kostet als eine Woche davon und an niemanden geht, der mindestens jeden zweiten Monat ähnlich viel bekommt,
    /// also wenigstens die Hälfte. Höchstens eine Ausgabe je 30 Tage: Wer öfter groß einkauft, bei dem ist das Alltag.
    init?(_ ausgaben: [Vorschau.Zahlung], beginn: Date, heute: Date, _ kalender: Calendar) {
        let n = min(180, kalender.tage(von: beginn, bis: heute)), monat = min(30, n)
        guard n >= 14 else { return nil }
        let alle = ausgaben.map { (zahlung: $0, her: kalender.tage(von: $0.datum, bis: heute)) }.filter { (1...n).contains($0.her) }
        let jeEmpfaenger = Dictionary(grouping: alle, by: \.zahlung.wer)
        func kehrtWieder(_ z: Vorschau.Zahlung) -> Bool {
            Set(jeEmpfaenger[z.wer, default: []].filter { 2 * $0.zahlung.cent >= z.cent }.map { kalender.dateComponents([.year, .month], from: $0.zahlung.datum) })
                .count >= max(2, n / 60)
        }
        var einmalig: Set<Int> = []
        // Ohne sie ist eine Woche billiger, und die nächste kann einmalig sein.
        while true {
            var jeTag = [Int](repeating: 0, count: n)
            for i in alle.indices where !einmalig.contains(i) { jeTag[alle[i].her - 1] += alle[i].zahlung.cent }
            let monate = (0...(n - monat)).map { jeTag[$0..<($0 + monat)].reduce(0, +) }.sorted()
            let amTag = (monate[(monate.count - 1) / 2] + 50 * monat) / (100 * monat) * 100
            let neu = alle.indices.filter { alle[$0].zahlung.cent > 7 * amTag && !einmalig.contains($0) && !kehrtWieder(alle[$0].zahlung) }
                .sorted { (alle[$0].zahlung.cent, alle[$0].zahlung.datum) > (alle[$1].zahlung.cent, alle[$1].zahlung.datum) }
                .prefix(max(1, n / 30) - einmalig.count)
            guard !neu.isEmpty else {
                self.init(amTag: amTag, tage: n, einmalige: einmalig.map { alle[$0].zahlung }.sorted { ($0.datum, $0.cent) > ($1.datum, $1.cent) })
                return
            }
            einmalig.formUnion(neu)
        }
    }
}
