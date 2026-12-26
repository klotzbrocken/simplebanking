import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide.

/// Was in den eigenen Buchungen auffällt, gemessen nur an der eigenen Vergangenheit. In ganzen Cent.
enum Hinweisregeln {
    /// Eine Abbuchung eines Vertrags, ohne Vorzeichen.
    struct Rate: Equatable, Sendable { let datum: Date, cent: Int }

    // MARK: - Teurer geworden

    struct Preis: Equatable, Sendable {
        let alt: Int, neu: Int
        /// Die erste Rate zum neuen Preis.
        let seit: Date
        /// Zweimal so abgebucht. Davor heißt es nur „diesmal mehr“: Im Test blieb jede dritte erste Erhöhung nicht.
        let bestaetigt: Bool
        /// Der Unterschied in einem Jahr, negativ, wenn es billiger wurde.
        let imJahr: Int
        var teurer: Bool { neu > alt }
    }

    /// Der Preis, der jetzt gilt, und der davor. Den alten muss es zweimal nacheinander gegeben haben, sonst war er keiner,
    /// außer die Umsätze beginnen erst dort. Unter 50 Cent im Monat ist es Rundung. `raten`: älteste zuerst.
    static func preis(_ raten: [Rate], proJahr: Int) -> Preis? {
        guard raten.count >= 3, let neu = raten.last?.cent, let vorher = raten.lastIndex(where: { $0.cent != neu }) else { return nil }
        let fest = vorher == 0 ? 0 : (1...vorher).last { raten[$0].cent == raten[$0 - 1].cent }, bestaetigt = raten.count - vorher > 2
        guard let alt = fest.map({ raten[$0].cent }), bestaetigt || neu > alt, abs(neu - alt) * proJahr >= 50 * 12 else { return nil }
        return Preis(alt: alt, neu: neu, seit: raten[vorher + 1].datum, bestaetigt: bestaetigt, imJahr: (neu - alt) * proJahr)
    }

    // MARK: - Verlauf eines Vertrags

    struct Verlauf: Equatable, Sendable {
        let seit: Date
        /// Die Umsätze beginnen erst kurz davor, der Vertrag kann älter sein.
        let mindestens: Bool
        /// Was zuletzt abging, als es ein Jahr her war.
        let vorEinemJahr: Int?
    }

    /// `nil`, solange kein ganzes Jahr Umsätze da ist. `beginn`: ab wann alle da sind.
    static func verlauf(_ raten: [Rate], proJahr: Int, beginn: Date, heute: Date, _ kalender: Calendar) -> Verlauf? {
        guard proJahr > 0, let erste = raten.first?.datum, let vorJahr = kalender.date(byAdding: .year, value: -1, to: heute), beginn <= vorJahr else { return nil }
        // So weit liegen zwei Raten höchstens auseinander.
        let abstand = 365 / proJahr + 15
        return Verlauf(seit: erste, mindestens: kalender.tage(von: beginn, bis: erste) < abstand,
                       vorEinemJahr: raten.last { $0.datum <= vorJahr }.flatMap { kalender.tage(von: $0.datum, bis: vorJahr) < abstand ? $0.cent : nil })
    }

    // MARK: - Doppelt abgebucht

    /// Gleicher Tag, Händler, Betrag und Text, ab 10 €. Je Fund die Stellen in `buchungen`, ohne eigene Überträge aufrufen.
    /// Kein Fund ist, was schon zurückkam, und was auch an einem anderen Tag doppelt kam: Das sind zwei Verträge.
    static func doppelt(_ buchungen: [Regelbuchung], _ kalender: Calendar) -> [[Int]] {
        struct Schluessel: Hashable { let name: String, cent: Int; var tag: Date?, text = "" }
        let erstattet = Set(Erstattungen.finde(buchungen, kalender).paare.map(\.zahlung))
        var jeTag: [Schluessel: [Int]] = [:], zurueck: [Schluessel: [Date]] = [:]
        for (i, b) in buchungen.enumerated() {
            guard let datum = b.datum, let name = b.name, abs(b.cent) >= 10_00 else { continue }
            if b.cent > 0 { zurueck[.init(name: name, cent: b.cent), default: []].append(datum); continue }
            let text = Regeltext.klein(b.zweck ?? "")
            // Zweimal am Automaten sind zwei Abhebungen. Ohne Text ist nichts belegt.
            guard !erstattet.contains(i), !text.isEmpty, Zahlungsart(b) != .bargeld else { continue }
            jeTag[.init(name: name, cent: -b.cent, tag: kalender.startOfDay(for: datum), text: text), default: []].append(i)
        }
        let funde = jeTag.filter { $0.value.count > 1 }
        let tage = Dictionary(grouping: funde.keys) { Schluessel(name: $0.name, cent: $0.cent) }.mapValues { Set($0.map(\.tag)).count }
        return funde.filter { s, _ in
            let art = Schluessel(name: s.name, cent: s.cent)
            return tage[art] == 1 && !(zurueck[art] ?? []).contains { $0 >= s.tag ?? .distantFuture }
        }
        .values.sorted { $0[0] < $1[0] }
    }

    // MARK: - Mehr als sonst

    /// Das Übliche, wenn `jetzt` deutlich darüber liegt, mindestens 30 % und 50 €. Üblich ist der mittlere der Monate davor, ab drei.
    static func ueblich(_ jetzt: Int, davor: [Int]) -> Int? {
        guard davor.count >= 3 else { return nil }
        let sonst = davor.sorted()[davor.count / 2]
        return jetzt >= sonst + 50_00 && jetzt * 10 >= sonst * 13 ? sonst : nil
    }

    // MARK: - Neue Abbucher

    /// Wer seit `ab` zum ersten Mal per Lastschrift abbucht, je Fund die Stelle in `buchungen`. Verglichen wird mit der ganzen
    /// Historie. In den ersten 90 Tagen wäre fast jeder neu, darum schweigt die Regel dann.
    static func neueAbbucher(_ buchungen: [Regelbuchung], ab: Date, beginn: Date, _ kalender: Calendar) -> [Int] {
        guard let genug = kalender.date(byAdding: .day, value: 90, to: beginn) else { return [] }
        let abgaenge = buchungen.enumerated().compactMap { i, b in b.abgang ? b.datum.map { (stelle: i, datum: $0, b: b) } : nil }
        func lastschrift(_ b: Regelbuchung) -> Bool { [.lastschrift, .firmenlastschrift].contains(Zahlungsart(b)) }
        return abgaenge.filter { $0.datum >= max(ab, genug) && lastschrift($0.b) }.filter { neu in
            !abgaenge.contains { alt in
                (alt.datum, alt.stelle) < (neu.datum, neu.stelle) && selberEmpfaenger(alt.b, neu.b) && lastschrift(alt.b)
            }
        }.map(\.stelle)
    }

    /// Die Gläubiger-ID, wenn beide eine haben. Eine IBAN gehört oft einem Dienst, der für viele einzieht.
    private static func selberEmpfaenger(_ a: Regelbuchung, _ b: Regelbuchung) -> Bool {
        if let x = Haendlerschluessel.glaeubiger(a.glaeubigerID), let y = Haendlerschluessel.glaeubiger(b.glaeubigerID) { return x == y }
        return a.name?.isEmpty == false && a.name == b.name || a.iban?.isEmpty == false && a.iban == b.iban
    }

    // MARK: - Zurückgegangen

    struct Rueckgabe: Equatable, Sendable {
        /// Die Gutschrift und die Zahlung, die zurückging, wenn sie eindeutig ist. Beides Stellen in der Liste.
        let eingang: Int, zahlung: Int?
        /// Was die Bank dafür nahm, in Cent.
        let entgelt: Int
    }

    /// Lastschriften, die seit `ab` zurückgingen und wohl noch offen sind: Seither ging an diesen Empfänger nichts in der Höhe.
    /// Wer selbst widersprochen hat, weiß Bescheid.
    static func zurueckgegangen(_ buchungen: [Regelbuchung], ab: Date, _ kalender: Calendar) -> [Rueckgabe] {
        let eingaenge = buchungen.indices.filter { i in
            let b = buchungen[i]
            return b.cent > 0 && b.datum.map { $0 >= ab } == true && Zahlungsart(b) == .ruecklaeufer && !widerspruch.trifft(text(b))
        }
        guard !eingaenge.isEmpty else { return [] }
        let zahlungen = Dictionary(Erstattungen.finde(buchungen, kalender).paare.map { ($0.eingang, $0.zahlung) }) { a, _ in a }
        return eingaenge.compactMap { i in
            let zahlung = zahlungen[i], wer = buchungen[zahlung ?? i]
            guard let am = buchungen[i].datum else { return nil }
            func seither(_ b: Regelbuchung) -> Int? { b.abgang ? b.datum.map { kalender.tage(von: am, bis: $0) } : nil }
            // Ohne die alte Zahlung ist am selben Tag offen, welche von beiden sie ist.
            let bezahlt = buchungen.indices.contains { j in
                j != zahlung && buchungen[j].cent <= -buchungen[i].cent && seither(buchungen[j]).map { $0 >= (zahlung == nil ? 1 : 0) } == true
                    && selberEmpfaenger(buchungen[j], wer)
            }
            return bezahlt ? nil : Rueckgabe(eingang: i, zahlung: zahlung, entgelt: buchungen.filter { b in
                !b.mitMandat && -b.cent <= 15_00 && seither(b).map { 0...7 ~= $0 } == true && Muster.ruecklaeufer.trifft(text(b))
            }.reduce(0) { $0 - $1.cent })
        }
    }

    /// Die SEPA-Gründe MD01, MD06 und MS02 kommen vom Zahler selbst.
    private static let widerspruch = Muster("widerspr|\\bmd0[16]\\b|\\bms02\\b")

    // MARK: - Geld, das fehlt

    /// Zahler, deren Geld ausblieb: viermal nacheinander kam es jeden Monat, und seit dem Termin sind drei Banktage vorbei.
    /// Gemessen an 119 Terminen echter Konten: kein Fehlalarm. `stand`: der Tag des letzten Abrufs, ohne eigene Überträge aufrufen.
    static func ausgeblieben(_ e: [Eingaenge.Eingang], stand: Date, _ kalender: Calendar) -> [Eingaenge.Reihe] {
        let h = kalender.startOfDay(for: stand)
        return Eingaenge.reihen(e, heute: h, kalender).filter { r in
            let letzte = e[r.letzte], grenze = (0..<3).reduce(r.termin) { t, _ in kalender.banktag(nach: t) }
            return r.mal >= 4 && r.alle.last == r.letzte && h > grenze && kalender.tage(von: r.termin, bis: h) <= 31
                // Kommt das Gehalt jetzt von jemand anderem, fehlt keins.
                && !(letzte.gehalt && e.contains { $0.gehalt && kalender.tage(von: letzte.datum, bis: $0.datum) > 10 })
        }
    }

    /// So lange hat ein Händler nach dem Widerruf Zeit. Er darf aber auf die Ware warten.
    /// Quelle: § 357 BGB, gelesen am 26.12.2026.
    static let erstattungstage = 14

    /// Die Gutschrift zu einem Kauf, für den der Nutzer Geld erwartet: von demselben Händler, seit er ihn vorgemerkt hat.
    /// Davor zählt sie nur auf den Cent genau, sonst gehört sie zu etwas anderem.
    static func gutschrift(zu kauf: Regelbuchung, vorgemerkt: Date, in buchungen: [Regelbuchung]) -> Int? {
        guard let am = kauf.datum else { return nil }
        let wer = Set(Haendlerschluessel(kauf).alle.map { $0.dropFirst() })
        return buchungen.indices.first { i in
            let b = buchungen[i]
            guard b.cent > 0, let d = b.datum, d >= am, d >= vorgemerkt || b.cent == -kauf.cent else { return false }
            return !wer.isDisjoint(with: Haendlerschluessel(b).alle.map { $0.dropFirst() })
        }
    }

    // MARK: - Dauerhaft im Dispo

    /// Sechs Monate ohne Pause im Minus, im Schnitt mit mehr als drei Vierteln des Dispos. `staende`: am Ende jedes Tages.
    /// Quelle: § 504a BGB, gelesen am 26.12.2026.
    static func dauerhaftImDispo(_ staende: [Int], dispo: Int) -> Bool {
        let halbesJahr = staende.suffix(184)
        return dispo > 0 && halbesJahr.count == 184 && halbesJahr.allSatisfy { $0 < 0 } && -4 * halbesJahr.reduce(0, +) > 3 * dispo * 184
    }

    // MARK: - Heikel

    /// Verrät diese Buchung etwas über Gesundheit, Glauben, Partei oder Gewerkschaft? Dann gibt es Hinweise nur auf Wunsch und nie
    /// als Mitteilung. Die Kategorie „Gesundheit“ kennt nur die App.
    static func heikel(_ b: Regelbuchung) -> Bool { heikles.trifft(text(b)) }

    private static let heikles = Muster(
        "kirche\\b|gewerkschaft|\\b(kirch(geld|en(steuer|gemeinde|kreis|amt|beitrag))|(erz)?bistum|dio(e)?zese|pfarr(ei|amt|gemeinde)|moschee|synagoge",
        "(ju(e)?dische|islamische|evangelische|katholische) (gemeinde|gemeinschaft)|church\\b|iglesia\\b|igreja\\b|cami(i|si)\\b",
        "partei(en)?\\b|partei(beitrag|spende)|(cdu|csu|spd|fdp|afd)\\b|bu(e)?ndnis 90|die (gru(e)?nen|linke)\\b|partido\\b",
        "ver\\.di\\b|ig (metall|bau|bce)\\b|igbce\\b|trade union|sindicato\\b|sendika)")

    private static func text(_ b: Regelbuchung) -> String {
        [b.gegenseite, b.name, b.buchungstext, b.zweck].map { Regeltext.klein($0 ?? "") }.joined(separator: " ")
    }
}
