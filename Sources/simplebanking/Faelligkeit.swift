import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide und `Tests/Rechenfaelle.json` dazu. Sonst nennen die Apps verschiedene Zahlen.

/// Wann eine feste Zahlung wieder fällig ist und wie viel bis zum Gehalt frei bleibt.
enum Faelligkeit {
    /// So lange zählt ein verstrichener Termin noch als offen, etwa nach einem Wochenende.
    /// Gemessen an 4.116 Buchungen: Was fünf Tage überfällig ist, kommt nur noch in jedem sechsten Fall.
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

    /// `erster` und jeder weitere Termin vor `ende`. Was am Gehaltstag abgeht, bezahlt schon das neue Gehalt.
    static func alle(ab erster: Date, tag: Int, monate: Int, vor ende: Date, _ kalender: Calendar) -> [Date] {
        var termine: [Date] = [], t = erster
        while t < ende {
            termine.append(t)
            t = kalender.termin(tag, takt: monate, mal: termine.count, nach: erster)
        }
        return termine
    }

    /// Der nächste Gehaltstag nach heute. Vor einem Wochenende kommt das Gehalt früher:
    /// Ist es in den fünf Tagen davor schon da, zählt der Termin danach. Ist es fällig und noch nicht da, bleibt es
    /// bis zu fünf Tage bei diesem Termin.
    static func gehalt(tag: Int, heute: Date, letzterEingang: Date?, _ kalender: Calendar) -> Date {
        func danach(_ d: Date) -> Date {
            let t = kalender.termin(tag, monate: 0, nach: d)
            return t > d ? t : kalender.termin(tag, monate: 1, nach: d)
        }
        let h = kalender.startOfDay(for: heute), t = danach(h)
        guard let letzterEingang else { return t }
        if kalender.tage(von: letzterEingang, bis: t) <= 5 { return danach(t) }
        let faellig = kalender.termin(tag, monate: -1, nach: t)
        let fehlt = kalender.folgetermin(tag, monate: 0, nach: letzterEingang) < faellig
            && kalender.tage(von: faellig, bis: h) <= 5 && kalender.tage(von: letzterEingang, bis: h) <= 62
        return fehlt ? faellig : t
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
