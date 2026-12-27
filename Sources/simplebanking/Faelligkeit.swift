import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide und `Tests/Rechenfaelle.json` dazu. Sonst nennen die Apps verschiedene Zahlen.

/// Wann eine feste Zahlung wieder fällig ist und wie viel bis zum Gehalt frei bleibt.
enum Faelligkeit {
    /// So lange zählt ein verstrichener Termin noch als offen, etwa nach einem Wochenende.
    /// Was fünf Tage überfällig ist, kommt meist nicht mehr.
    /// Seltenere Zahlungen schwanken stärker. Überall hier heißt ein negativer Takt Tage: -7 ist wöchentlich.
    static func verzug(monate: Int) -> Int { monate < 0 ? 3 : monate == 1 ? 5 : 15 }

    /// Der nächste offene Termin nach der letzten Buchung. `nil`: Er ist so lange vorbei, dass nichts mehr kommt.
    /// Termine vor `beginn` können gebucht sein, ohne dass wir es sehen. Sie werden übersprungen.
    /// Tage-Takte nennt nur die Bank selbst: Der Auftrag läuft auch weiter, wenn eine Woche fehlt.
    static func naechster(nach letzte: Date, tag: Int, monate: Int, heute: Date, beginn: Date = .distantPast,
                          _ kalender: Calendar) -> Date? {
        func termin(_ n: Int) -> Date {
            monate < 0 ? kalender.termin(tag, takt: monate, mal: n, nach: letzte) : kalender.folgetermin(tag, monate: monate * n, nach: letzte)
        }
        func offen(_ t: Date) -> Bool { kalender.tage(von: t, bis: heute) <= verzug(monate: monate) }
        var n = 1, t = termin(1)
        while t < beginn || monate < 0 && !offen(t) {
            n += 1
            t = termin(n)
        }
        return offen(t) ? t : nil
    }

    /// Der Termin, an dem eine Abbuchung ausblieb: länger her als `verzug`, höchstens zwei Monate, und der nächste kommt noch.
    /// Danach gilt sie als beendet. Nur wenn sie zuletzt dreimal pünktlich kam. `gebucht`: älteste zuerst, `stand`: der Tag
    /// des letzten Abrufs.
    static func ueberfaellig(_ gebucht: [Date], tag: Int, monate: Int, stand: Date, _ kalender: Calendar) -> Date? {
        let zuletzt = gebucht.suffix(3)
        guard monate > 0, zuletzt.count == 3, let letzte = zuletzt.last, zip(zuletzt, zuletzt.dropFirst()).allSatisfy({
            abs(kalender.tage(von: kalender.folgetermin(tag, monate: monate, nach: $0), bis: $1)) <= verzug(monate: monate)
        }) else { return nil }
        let t = kalender.folgetermin(tag, monate: monate, nach: letzte), spaet = kalender.tage(von: t, bis: stand)
        return spaet > verzug(monate: monate) && spaet <= 60 && stand < kalender.folgetermin(tag, monate: 2 * monate, nach: letzte) ? t : nil
    }

    /// `erster` und jeder weitere vereinbarte Termin, der vor `ende` gebucht wird. Was am Gehaltstag abgeht, bezahlt schon
    /// das neue Gehalt.
    static func alle(ab erster: Date, tag: Int, monate: Int, vor ende: Date, amWochenende: Bool, _ kalender: Calendar) -> [Date] {
        var termine: [Date] = [], t = erster
        while buchungstag(t, amWochenende: amWochenende, kalender) < ende {
            termine.append(t)
            t = kalender.termin(tag, takt: monate, mal: termine.count, nach: erster)
        }
        return termine
    }

    /// Wann die Bank einen Termin bucht: Fällt er auf ein Wochenende oder einen Feiertag, am nächsten Banktag.
    /// `amWochenende`: Auf diesem Konto wurde schon ein Vertrag an einem solchen Tag gebucht, dann gilt der Kalendertag.
    static func buchungstag(_ t: Date, amWochenende: Bool, _ kalender: Calendar) -> Date {
        amWochenende ? t : kalender.banktag(ab: t)
    }

    // MARK: Gehalt

    /// Der Tag im Monat, auf den das Gehalt vereinbart ist: der späteste der letzten sechs Eingänge, älteste zuerst. Vor einem Wochenende
    /// oder Feiertag kam es früher. Was weiter als fünf Tage vom letzten Eingang liegt, war eine Sonderzahlung.
    /// `gewaehlt`: Gegen einen Tag, den jemand selbst gewählt hat, braucht es drei Eingänge. Ein einzelner kann der frühe gewesen sein.
    static func gehaltstag(_ eingaenge: [Date], gewaehlt: Bool = false, _ kalender: Calendar) -> Int? {
        guard let letzter = eingaenge.last else { return nil }
        let tag = kalender.component(.day, from: letzter)
        // Vom nächsten Termin aus gezählt, nicht nach der Zahl im Kalender: Der 30. gehört zum 1. danach.
        let tage = eingaenge.suffix(6).map { (spaeter: kalender.tage(von: kalender.folgetermin(tag, monate: 0, nach: $0), bis: $0), tag: kalender.component(.day, from: $0)) }
            .filter { abs($0.spaeter) <= 5 }
        return gewaehlt && tage.count < 3 ? nil : tage.max { $0 < $1 }?.tag
    }

    /// Ein gewählter Tag bis zu fünf Tage neben dem erkannten meint dasselbe Gehalt, und der erkannte ist genauer.
    static func gehaltstag(gewaehlt: Int, erkannt: Int?) -> Int {
        guard let erkannt else { return gewaehlt }
        let daneben = abs(erkannt - gewaehlt)
        return min(daneben, 31 - daneben) <= 5 ? erkannt : gewaehlt
    }

    /// Wann das nächste Gehalt nach heute erwartet wird. Fällt der Tag auf ein Wochenende oder einen Feiertag, am Banktag davor.
    /// Ist es in den fünf Tagen davor schon da, zählt der Termin danach. Ist es fällig und noch nicht da, bleibt es
    /// bis zu fünf Tage bei diesem Termin.
    static func gehalt(tag: Int, heute: Date, letzterEingang: Date?, _ kalender: Calendar) -> Date {
        let h = kalender.startOfDay(for: heute)
        func vereinbart(_ n: Int) -> Date { kalender.termin(tag, monate: n, nach: h) }
        func erwartet(_ n: Int) -> Date { kalender.banktag(bis: vereinbart(n)) }
        // Für den 1. Januar kommt es am 31. Dezember, dann ist erst der übernächste Monat dran.
        let n = (0...2).first { erwartet($0) > h } ?? 2, t = erwartet(n)
        guard let letzterEingang else { return t }
        if kalender.tage(von: letzterEingang, bis: t) <= 5 { return erwartet(n + 1) }
        let faellig = erwartet(n - 1), gehoertZu = kalender.folgetermin(tag, monate: 0, nach: letzterEingang)
        // Kommt das Geld sonst um den 15. und eingestellt ist der 1., fehlt am 2. nichts.
        let fehlt = gehoertZu < vereinbart(n - 1) && abs(kalender.tage(von: gehoertZu, bis: letzterEingang)) <= 5
            && kalender.tage(von: faellig, bis: h) <= 5 && kalender.tage(von: letzterEingang, bis: h) <= 62
        return fehlt ? faellig : t
    }

    /// Dieses Gehalt und jedes weitere vor `ende`.
    static func gehaelter(ab erstes: Date, tag: Int, vor ende: Date, _ kalender: Calendar) -> [Date] {
        var alle: [Date] = [], t = erstes
        while t < ende {
            alle.append(t)
            t = kalender.banktag(bis: kalender.folgetermin(tag, monate: alle.count, nach: erstes))
        }
        return alle
    }

    /// Bis wann offene Posten vom jetzigen Geld abgehen: bis zum Gehalt. Ist das überfällig, zählt auch, was heute abgeht.
    static func bis(_ gehaltAm: Date, heute: Date, _ kalender: Calendar) -> Date {
        let h = kalender.startOfDay(for: heute)
        return gehaltAm < h ? kalender.date(byAdding: .day, value: 1, to: h) ?? h : gehaltAm
    }

    /// Auf den Cent abgerundet, damit es für alle Tage reicht. 0 Tage heißt, das Gehalt ist überfällig:
    /// Wie lange das Geld reichen muss, weiß dann niemand, also gibt es keinen Betrag pro Tag.
    static func proTag(_ frei: Double, _ tage: Int) -> Double {
        frei > 0 && tage > 0 ? Double(Int((frei * 100).rounded()) / tage) / 100 : 0
    }
}

extension Calendar {
    func tage(von a: Date, bis b: Date) -> Int {
        dateComponents([.day], from: startOfDay(for: a), to: startOfDay(for: b)).day ?? 0
    }

    /// Dieser Tag im Monat, `monate` nach dem von `datum`. Aus dem 31. wird im Februar der 28.
    func termin(_ tag: Int, monate: Int, nach datum: Date) -> Date {
        guard let erster = date(from: dateComponents([.year, .month], from: datum)),
              let monat = date(byAdding: .month, value: monate, to: erster),
              let laenge = range(of: .day, in: .month, for: monat)?.count,
              let d = date(byAdding: .day, value: min(tag, laenge) - 1, to: monat) else { return .distantFuture }
        return d
    }

    /// Der `n`-te Termin nach `datum`. Ein negativer Takt zählt Tage.
    func termin(_ tag: Int, takt: Int, mal n: Int, nach datum: Date) -> Date {
        takt < 0 ? date(byAdding: .day, value: -takt * n, to: datum) ?? .distantFuture : termin(tag, monate: takt * n, nach: datum)
    }

    /// `monate` nach dem Termin, zu dem diese Buchung gehört. Der 31. kann am 2. gebucht worden sein.
    func folgetermin(_ tag: Int, monate: Int, nach buchung: Date) -> Date {
        termin(tag, monate: abstand(tag, buchung).monat + monate, nach: buchung)
    }

    /// Der Termin dieses Tages, der einer Buchung am nächsten liegt.
    private func abstand(_ tag: Int, _ buchung: Date) -> (monat: Int, tage: Int) {
        [0, -1, 1].map { (monat: $0, tage: abs(self.tage(von: termin(tag, monate: $0, nach: buchung), bis: buchung))) }
            .min { $0.tage < $1.tage } ?? (0, 0)
    }

    // MARK: Bankkalender

    /// Samstag, Sonntag, 1.1., Karfreitag, Ostermontag, 1.5., 25. und 26.12. bucht keine Bank.
    /// Quelle: TARGET-Kalender der EZB und § 675n BGB, Stand 12/2026. Örtliche Feiertage zählen nicht.
    func istBanktag(_ d: Date) -> Bool {
        var k = Calendar(identifier: .gregorian)
        k.timeZone = timeZone
        let t = k.dateComponents([.year, .month, .day, .weekday], from: d)
        guard let jahr = t.year, let monat = t.month, let tag = t.day, t.weekday != 1, t.weekday != 7,
              ![[1, 1], [5, 1], [12, 25], [12, 26]].contains([monat, tag]) else { return false }
        guard monat == 3 || monat == 4, let ostern = k.date(from: Self.ostersonntag(jahr)) else { return true }
        return ![-2, 1].contains(k.tage(von: ostern, bis: d))
    }

    /// `d` selbst, wenn die Bank dann bucht, sonst der nächste Tag, an dem sie es tut.
    func banktag(ab d: Date) -> Date {
        var t = d
        while !istBanktag(t) { t = date(byAdding: .day, value: 1, to: startOfDay(for: t)) ?? .distantFuture }
        return t
    }

    /// `d` selbst, wenn die Bank dann bucht, sonst der letzte Tag davor, an dem sie es tut.
    func banktag(bis d: Date) -> Date {
        var t = startOfDay(for: d)
        while !istBanktag(t) { t = date(byAdding: .day, value: -1, to: t) ?? .distantPast }
        return t
    }

    /// Der nächste Banktag nach `d`.
    func banktag(nach d: Date) -> Date { banktag(ab: date(byAdding: .day, value: 1, to: startOfDay(for: d)) ?? d) }

    /// Nach Butcher, gilt für jedes Jahr des gregorianischen Kalenders.
    private static func ostersonntag(_ j: Int) -> DateComponents {
        let a = j % 19, b = j / 100, c = j % 100
        let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
        let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7
        let s = h + l - 7 * ((a + 11 * h + 22 * l) / 451) + 114
        return DateComponents(year: j, month: s / 31, day: s % 31 + 1)
    }

    // MARK: Stichtag

    /// Der vereinbarte Tag aus den Buchungen, älteste zuerst: der, der die letzten drei am besten erklärt.
    /// Fällt er auf ein Wochenende oder einen Feiertag, wird danach gebucht, und am Monatsletzten kann er später liegen.
    func stichtag(_ daten: [Date], sonst: Int? = nil) -> Int {
        guard let letzter = daten.last else { return sonst ?? 1 }
        let tag = component(.day, from: letzter)
        // Tage, für die eine Buchung stehen kann, je mit der Länge ihres Monats: ihr eigener und die geschlossenen direkt davor.
        let moegliche: [[(tag: Int, laenge: Int)]] = daten.suffix(3).map { b in
            var tage = [b]
            while istBanktag(b), let davor = date(byAdding: .day, value: -tage.count, to: b), !istBanktag(davor) { tage.append(davor) }
            return tage.map { (component(.day, from: $0), range(of: .day, in: .month, for: $0)?.count ?? 31) }
        }
        func erklaert(_ t: Int, _ b: [(tag: Int, laenge: Int)]) -> Bool { b.contains { $0.tag == min(t, $0.laenge) } }
        func treffer(_ t: Int) -> Int { moegliche.filter { erklaert(t, $0) }.count }
        // Bei Gleichstand der bisher bekannte Tag, wenn er passt, sonst der letzte.
        func rang(_ t: Int) -> Int { t == sonst && moegliche.last.map { erklaert(t, $0) } == true ? 2 : t == tag ? 1 : 0 }
        let kandidaten = Set(moegliche.joined().map(\.tag) + [sonst].compactMap(\.self))
            .filter { (1...31).contains($0) && ($0 == tag || abstand($0, letzter).tage <= 4) }
        return kandidaten.max { (treffer($0), rang($0), $0) < (treffer($1), rang($1), $1) } ?? tag
    }
}
