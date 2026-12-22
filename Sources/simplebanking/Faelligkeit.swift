import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide und `Tests/Rechenfaelle.json` dazu. Sonst nennen die Apps verschiedene Zahlen.

/// Wann eine feste Zahlung wieder fällig ist und wie viel bis zum Gehalt frei bleibt.
enum Faelligkeit {
    /// So lange zählt ein verstrichener Termin noch als offen, etwa nach einem Wochenende.
    /// Gemessen an 4.116 Buchungen: Was fünf Tage überfällig ist, kommt nur noch in jedem sechsten Fall.
    /// Seltenere Zahlungen schwanken stärker.
    static func verzug(monate: Int) -> Int { monate == 1 ? 5 : 15 }

    /// Der nächste offene Termin nach der letzten Buchung. `nil`: Er ist so lange vorbei, dass nichts mehr kommt.
    /// Termine vor `beginn` können gebucht sein, ohne dass wir es sehen. Sie werden übersprungen.
    static func naechster(nach letzte: Date, tag: Int, monate: Int, heute: Date, beginn: Date = .distantPast,
                          _ kalender: Calendar) -> Date? {
        var n = monate
        var t = kalender.folgetermin(tag, monate: n, nach: letzte)
        while t < beginn {
            n += monate
            t = kalender.folgetermin(tag, monate: n, nach: letzte)
        }
        return kalender.tage(von: t, bis: heute) <= verzug(monate: monate) ? t : nil
    }

    /// `erster` und jeder weitere Termin vor `ende`. Was am Gehaltstag abgeht, bezahlt schon das neue Gehalt.
    static func alle(ab erster: Date, tag: Int, monate: Int, vor ende: Date, _ kalender: Calendar) -> [Date] {
        var termine: [Date] = [], t = erster
        while t < ende {
            termine.append(t)
            t = kalender.termin(tag, monate: monate * termine.count, nach: erster)
        }
        return termine
    }

    /// Der nächste Gehaltstag nach heute. Vor einem Wochenende kommt das Gehalt früher:
    /// Ist es in den fünf Tagen davor schon da, zählt der Termin danach.
    static func gehalt(tag: Int, heute: Date, letzterEingang: Date?, _ kalender: Calendar) -> Date {
        func danach(_ d: Date) -> Date {
            let t = kalender.termin(tag, monate: 0, nach: d)
            return t > d ? t : kalender.termin(tag, monate: 1, nach: d)
        }
        let t = danach(kalender.startOfDay(for: heute))
        guard let letzterEingang, kalender.tage(von: letzterEingang, bis: t) <= 5 else { return t }
        return danach(t)
    }

    /// Auf den Cent abgerundet, damit es für alle Tage reicht.
    static func proTag(_ frei: Double, _ tage: Int) -> Double {
        frei > 0 ? Double(Int((frei * 100).rounded()) / max(tage, 1)) / 100 : 0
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

    /// `monate` nach dem Termin, zu dem diese Buchung gehört. Der 31. kann am 2. gebucht worden sein.
    func folgetermin(_ tag: Int, monate: Int, nach buchung: Date) -> Date {
        termin(tag, monate: abstand(tag, buchung).monat + monate, nach: buchung)
    }

    /// Der Termin dieses Tages, der einer Buchung am nächsten liegt.
    private func abstand(_ tag: Int, _ buchung: Date) -> (monat: Int, tage: Int) {
        [0, -1, 1].map { (monat: $0, tage: abs(self.tage(von: termin(tag, monate: $0, nach: buchung), bis: buchung))) }
            .min { $0.tage < $1.tage } ?? (0, 0)
    }

    /// Der vereinbarte Tag aus den Buchungen, älteste zuerst: der, der die letzten drei am besten erklärt.
    /// Fällt er auf ein Wochenende, wird am Montag gebucht, und am Monatsletzten kann er später liegen.
    /// shortcut: kennt keine Feiertage. Erst nötig, wenn einer den Tag zweimal in drei Monaten verschiebt.
    func stichtag(_ daten: [Date], sonst: Int? = nil) -> Int {
        guard let letzter = daten.last else { return sonst ?? 1 }
        let tag = component(.day, from: letzter)
        // Tage, für die eine Buchung stehen kann, je mit der Länge ihres Monats.
        let moegliche: [[(tag: Int, laenge: Int)]] = daten.suffix(3).map { b in
            (0...(component(.weekday, from: b) == 2 ? 2 : 0)).compactMap { date(byAdding: .day, value: -$0, to: b) }
                .map { (component(.day, from: $0), range(of: .day, in: .month, for: $0)?.count ?? 31) }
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
