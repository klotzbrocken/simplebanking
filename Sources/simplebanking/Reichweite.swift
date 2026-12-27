import Foundation

/// „Reicht mein Geld?“: füllt die gemeinsame Rechnung (`Vorschau`) aus den Buchungen eines Kontos. Das Gegenstück auf dem
/// iPhone heißt `App/Reichweite.swift`. Beide zählen dieselben Zahlungen, geprüft in `Tests/Rechenfaelle.json`.
enum Reichweite {
    /// Eine gebuchte Zahlung.
    struct Buchung: Sendable {
        let regel: Regelbuchung
        let datum: Date
        let kategorie: TransactionCategory
        let schluessel: String
        /// Zwischen eigenen Konten: nicht ausgegeben und nicht verdient.
        var eigen: Bool { kategorie == .umbuchung }

        init?(_ tx: TransactionsResponse.Transaction) {
            var b = tx.regelbuchung
            guard !tx.istVorgemerkt, let datum = b.datum else { return nil }
            schluessel = tx.anreicherungsSchluessel
            b.name = MerchantResolver.resolve(transaction: tx, ohneNutzer: true).effectiveMerchant
            (regel, self.datum, kategorie) = (b, datum, TransactionCategorizer.category(for: tx))
        }

        var eingang: Eingaenge.Eingang { .init(name: regel.name ?? "", datum: datum, cent: regel.cent, gehalt: Zahlungsart(regel) == .gehalt) }
    }

    /// Was die Rechnung über ein Konto wissen muss.
    struct Konto {
        /// Alle Buchungen, auch vorgemerkte, und davon die gebuchten.
        var buchungen: [TransactionsResponse.Transaction]
        var gebucht: [Buchung]
        /// „Abos & Verträge“ (`Verpflichtungen.liste`).
        var liste: [SubscriptionCandidate]
        let zuordnung: RecurringAssignments
        /// Ohne Dispo. `nil`, wenn es keinen Stand gibt oder offen ist, wie viel davon der Dispo ist (`dispoOffen`).
        var saldo: Double?
        var dispoOffen = false
        var pufferCent = 0
        /// Der eingestellte Dispo, 0 heißt unbekannt.
        var dispoCent = 0
        /// Vorgemerktes fehlt im Stand schon.
        var enthalten = false
        /// Die Bank verrät nicht, was im Stand steckt.
        var unsicher = false
        /// Das nächste Gehalt. `nil`: Hier kommt keins.
        var gehalt: (termin: Date, tag: Int)?
        /// Davor können Umsätze fehlen (`Reichweite.abgerufen`).
        var lueckenlosAb: Date?
        var heute = Date()

        /// Ab wann alle Umsätze da sind.
        var beginn: Date? { gebucht.map(\.datum).min().map { max($0, lueckenlosAb ?? $0) } }
    }

    /// Was die App über ein Konto sagt. Gerechnet wird einmal je Abruf (`BalanceBar.recomputeLeftToPay`), alle anderen
    /// lesen nur: Flyout, Umsatzliste, Überweisung, Widget, CLI und MCP.
    struct Lage: Sendable {
        /// Bis zum Gehalt, ohne Gehalt für 30 Tage.
        let vorschau: Vorschau?
        /// Zusätzlich die nächsten 30 Tage, wenn hier vorher ein Gehalt kommt.
        let monat: Vorschau?
        /// Warum es bis zum Gehalt kein Urteil gibt.
        let grund: Grund?
        /// Das nächste Gehalt.
        let termin: Date?
        let jahr: [Jahresposten]
        /// Wie tief das Konto im Monat sonst geht, in Cent.
        var tief: Int?
        /// Wie viele der letzten höchstens 365 Tage im Minus endeten.
        var minus: Tagezahl?
        let pufferCent: Int
        let heute: Date
        /// Für die Trefferquote, die erst beim Aufklappen gerechnet wird.
        let konto: Konto?

        enum Grund: Equatable, Sendable { case dispo, gehaltFehlt, umsaetze(tage: Int) }
        /// `dauerhaft`: ein halbes Jahr ohne Pause und tief im Dispo (`Hinweisregeln.dauerhaftImDispo`).
        struct Tagezahl: Equatable, Sendable { let tage: Int, von: Int, dauerhaft: Bool }
    }

    /// `behalten`: mit allen Buchungen, für das gezeigte Konto.
    static func lage(_ k: Konto, behalten: Bool = false) -> Lage {
        let v = vorschau(k), monat = k.gehalt == nil ? nil : vorschau(k, monat: true), fehlen = fehlendeTage(k)
        let grund: Lage.Grund? = v != nil ? nil : k.dispoOffen ? .dispo : k.saldo == nil ? nil
            : k.gehalt.map { $0.termin <= Calendar.current.startOfDay(for: k.heute) } == true ? .gehaltFehlt : fehlen > 0 ? .umsaetze(tage: fehlen) : nil
        let staende = tagesstaende(k, tage: 365)
        return Lage(vorschau: v, monat: monat?.tage == v?.tage ? nil : monat, grund: grund, termin: k.gehalt?.termin, jahr: imJahr(k),
                    tief: staende.flatMap { Vorschau.tiefststand($0, heute: Calendar.current.startOfDay(for: k.heute), .current) },
                    minus: staende.map { .init(tage: $0.count { $0 < 0 }, von: $0.count, dauerhaft: Hinweisregeln.dauerhaftImDispo($0, dispo: k.dispoCent)) }, pufferCent: k.pufferCent, heute: k.heute, konto: behalten ? k : nil)
    }

    // MARK: - Gehalt

    /// Die Zahlungen, nach denen sich „bis zum Gehalt“ richtet (`Eingaenge.gehaelter`).
    static func gehaelter(_ buchungen: [TransactionsResponse.Transaction], heute: Date) -> [Date] {
        let ein = buchungen.filter { $0.parsedAmount > 0 && $0.zahlungsart == .gehalt }.compactMap(Buchung.init)
            .map(\.eingang).filter { $0.datum <= heute }
        return Eingaenge.gehaelter(ein, heute: heute).map { ein[$0].datum }.sorted()
    }

    /// Der Tag im Monat, an dem zuletzt ein Gehalt kam. Blieb es zwei Monate aus, ist offen, ob noch eins kommt.
    static func erkannterTag(_ gehaelter: [Date], heute: Date) -> Int? {
        guard let letztes = gehaelter.last, letztes > heute.addingTimeInterval(-62 * 86400) else { return nil }
        return Calendar.current.stichtag(gehaelter)
    }

    /// Kommt auf diesem Konto ein Gehalt? Steht der Tag nur auf der Vorgabe und kam in zwei Monaten keins, wohl nicht.
    static func gehaltKommt(_ cfg: BankSlotSettings, letztes: Date?, heute: Date = Date()) -> Bool {
        letztes.map { $0 > heute.addingTimeInterval(-62 * 86400) } ?? false
            || cfg.salaryAmount > 0 || cfg.salaryDayPreset != 2 || cfg.salaryDay != 1
    }

    /// Die Einstellungen eines Kontos mit dem Gehaltstag aus seinen Umsätzen, dazu das letzte Gehalt. Ein neuer Tag
    /// kommt nach `neu` und wird später auf dem MainActor gespeichert, dort speichert auch das Einstellungsfenster.
    static func gehaltLernen(_ buchungen: [TransactionsResponse.Transaction], slotId: String, _ neu: inout [String: Int?]) -> (BankSlotSettings, Date?) {
        var cfg = BankSlotSettingsStore.load(slotId: slotId)
        let g = gehaelter(buchungen, heute: Date()), tag = erkannterTag(g, heute: Date())
        if tag != cfg.erkannterGehaltstag { neu[slotId] = .some(tag); cfg.erkannterGehaltstag = tag }
        return (cfg, g.last)
    }

    // MARK: - Reicht es?

    /// Reicht es bis zum Gehalt? Ohne Gehalt und mit `monat` zählen die nächsten 30 Tage, dann auch Geld, auf das Verlass ist.
    /// Kommt das Gehalt erst danach, wie kurz nach dem Zahltag, ist es dieselbe Frage.
    /// `nil`, solange das Gehalt überfällig ist, Umsätze fehlen oder der Kontostand nichts taugt.
    static func vorschau(_ k: Konto, monat: Bool = false) -> Vorschau? {
        let kalender = Calendar.current, h = kalender.startOfDay(for: k.heute), bisGehalt = k.gehalt.map { kalender.tage(von: h, bis: $0.termin) }
        // Ist es überfällig, weiß niemand, wie lange das Geld reichen muss.
        if let bisGehalt, !monat || bisGehalt >= 30 { return vorschau(k, tage: bisGehalt) }
        let ein = einnahmen(k), davor = bisGehalt.flatMap { vorschau(k, tage: $0)?.genug } ?? 0
        // Hier soll ein Gehalt kommen, aber die Umsätze zeigen keins: Ohne es wäre jedes Urteil über den Gehaltstag hinaus falsch.
        guard k.gehalt == nil || !ein.gehaelter.isEmpty else { return nil }
        return Eingaenge.verlaesslich(ein.reihen, gehalt: k.gehalt.map { (ein.gehaelter, $0.termin, $0.tag) }, tage: 30, heute: h, kalender)
            .flatMap { vorschau(k, tage: 30, eingaenge: $0, davor: davor) }
    }

    private static func vorschau(_ k: Konto, tage: Int, eingaenge: [Vorschau.Posten] = [], davor: Int = 0) -> Vorschau? {
        let kalender = Calendar.current, h = kalender.startOfDay(for: k.heute), ein = einnahmen(k)
        guard let saldo = k.saldo, let beginn = k.beginn,
              let ende = kalender.date(byAdding: .day, value: tage, to: h) else { return nil }
        let offen = LeftToPayCalculator.offen(kandidaten: k.liste, zuordnung: k.zuordnung, gehaltAm: ende, heute: h, enthalten: k.enthalten)
        func posten(_ d: Date, _ betrag: Double) -> Vorschau.Posten { .init(tag: max(0, kalender.tage(von: h, bis: d)), cent: Glatt.cents(abs(betrag))) }
        // Vorgemerktes ist schon unterwegs. Was erst später fällig ist, zählt an seinem Tag.
        let unterwegs = LeftToPayCalculator.vorgemerkt(k.buchungen, ohne: offen, heute: h, enthalten: k.enthalten)
        return Vorschau(verfuegbar: Glatt.cents(saldo) - Glatt.cents(unterwegs) - k.pufferCent, alltag: alltag(k),
                        fest: offen.posten.flatMap { p in (offen.faellig[p.id] ?? []).map { posten($0, p.lastAmount) } }
                            + LeftToPayCalculator.termine(k.buchungen, ohne: offen, vor: ende, heute: h).map(posten),
                        eingaenge: eingaenge,
                        // Was heute oder früher fällig war, zählt erst, wenn es da ist.
                        erwartet: ein.fest.flatMap { r in
                            Faelligkeit.alle(ab: r.termin, tag: r.tag, monate: 1, vor: ende, amWochenende: true, kalender).filter { $0 > h }
                                .map { .init(tag: kalender.tage(von: h, bis: $0), cent: r.cent) }
                        },
                        sonstige: ein.sonstige, davor: davor, tage: tage, beginn: beginn, heute: h, unsicher: k.unsicher, kalender)
    }

    /// Was hier wieder hereinkommt: das laufende Gehalt und andere Zahler mit festem Tag, je so hoch wie zuletzt, und Geld ohne Termin.
    private static func einnahmen(_ k: Konto)
        -> (gehaelter: [Eingaenge.Eingang], reihen: [Eingaenge.Reihe], fest: [(cent: Int, termin: Date, tag: Int)], sonstige: [Vorschau.Zahlung]) {
        let kalender = Calendar.current, h = kalender.startOfDay(for: k.heute), ein = k.gebucht.filter { $0.regel.cent > 0 && $0.datum <= h }
        var gehaelter = Eingaenge.gehaelter(ein.map(\.eingang), heute: h).map { ein[$0].eingang }.sorted { $0.datum < $1.datum }
        // Ein zweites Gehalt kommt an seinem Tag.
        let andere = ein.filter { !$0.eigen && !($0.regel.name == gehaelter.last?.name && $0.eingang.gehalt) }, e = andere.map(\.eingang)
        let reihen = Eingaenge.reihen(e, heute: h, kalender)
        var fest = reihen.filter { !$0.vorbei }.map { (cent: e[$0.letzte].cent, termin: $0.termin, tag: $0.tag) }
        // Kam zwei Monate lang keins, ist offen, ob noch eins kommt.
        if let letztes = gehaelter.last, letztes.datum > h.addingTimeInterval(-62 * 86400), let g = k.gehalt {
            fest.append((letztes.cent, g.termin, g.tag))
        } else { gehaelter = [] }
        let zurueck = Set(Erstattungen.finde(k.gebucht.map(\.regel), .current).paare.map { k.gebucht[$0.eingang].schluessel })
        return (gehaelter, reihen, fest, Eingaenge.sonstige(e, reihen, heute: h, kalender)
            .filter { !zurueck.contains(andere[$0].schluessel) }.map { .init(datum: e[$0].datum, cent: e[$0].cent) })
    }

    /// Alles außer laufenden, bestätigten Posten. Ein beendeter zählt mit: Vielleicht geht er nur unter anderem Namen weiter.
    static func alltag(_ k: Konto) -> [Vorschau.Zahlung] {
        let fest = Set(k.liste.filter { LeftToPayCalculator.zaehlt($0, zuordnung: k.zuordnung) && $0.naechsterTermin(heute: k.heute, enthalten: k.enthalten) != nil }
            .flatMap(\.matchedTransactions).map(\.anreicherungsSchluessel))
        return ausgaben(k.gebucht).filter { !$0.eigen && !fest.contains($0.schluessel) }.map { .init(datum: $0.datum, cent: -$0.regel.cent, wer: $0.regel.name ?? "") }
    }

    /// Ohne Käufe, deren Geld zurückkam.
    static func ausgaben(_ gebucht: [Buchung]) -> [Buchung] {
        let erstattet = Set(Erstattungen.finde(gebucht.map(\.regel), .current).paare.map(\.zahlung))
        return gebucht.indices.filter { gebucht[$0].regel.cent < 0 && !erstattet.contains($0) }.map { gebucht[$0] }
    }

    /// So viele Tage Umsätze fehlen noch für ein Urteil.
    static func fehlendeTage(_ k: Konto) -> Int {
        let kalender = Calendar.current
        return Vorschau.fehlen(tage: k.gehalt.map { kalender.tage(von: k.heute, bis: $0.termin) } ?? 30,
                               beginn: k.beginn ?? k.heute, heute: k.heute, kalender)
    }

    // MARK: - Dazu

    struct Trefferquote: Equatable, Sendable { let richtig: Int, von: Int }

    /// Wie oft die Spanne stimmte: bei den letzten fünf Gehältern, je gerechnet mit dem, was damals bekannt war. `nil` unter drei.
    static func trefferquote(_ k: Konto) -> Trefferquote? {
        let kalender = Calendar.current
        // Zwei Zahlungen kurz nacheinander sind ein Gehalt.
        let tage = gehaelter(k.buchungen, heute: k.heute).reduce(into: [Date]()) { r, d in
            if r.last.map({ kalender.tage(von: $0, bis: d) >= 20 }) ?? true { r.append(d) }
        }
        let geprueft = zip(tage, tage.dropFirst()).suffix(5).compactMap { von, bis in stimmt(k, von: von, bis: bis) }
        return geprueft.count < 3 ? nil : .init(richtig: geprueft.count(where: \.self), von: geprueft.count)
    }

    private static func stimmt(_ k: Konto, von: Date, bis: Date) -> Bool? {
        let kalender = Calendar.current, damals = damals(k, am: von)
        guard let v = vorschau(damals, tage: kalender.tage(von: von, bis: bis)) else { return nil }
        return (v.spanne.von...v.spanne.bis).contains(abgang(k, von: von, bis: bis))
    }

    /// Das Konto, wie es an diesem Tag aussah. Daueraufträge nennt die Bank nur mit dem Stand von heute.
    static func damals(_ k: Konto, am tag: Date) -> Konto {
        var d = k
        let vorher = k.buchungen.filter { !$0.istVorgemerkt && ($0.regelbuchung.datum ?? .distantFuture) < tag }
        (d.buchungen, d.gebucht, d.heute) = (vorher, k.gebucht.filter { $0.datum < tag }, tag)
        d.liste = Verpflichtungen.liste(buchungen: vorher, dauerauftraege: [], zuordnung: k.zuordnung, jetzt: tag)
        return d
    }

    /// Was in diesen Tagen wirklich wegging, in Cent. Ein Übertrag aufs eigene Konto zählt, wenn er zu einem festen Posten gehört.
    static func abgang(_ k: Konto, von: Date, bis: Date) -> Int {
        let fest = Set(k.liste.flatMap(\.matchedTransactions).map(\.anreicherungsSchluessel))
        return ausgaben(k.gebucht).filter { $0.datum >= von && $0.datum < bis && (!$0.eigen || fest.contains($0.schluessel)) }.reduce(0) { $0 - $1.regel.cent }
    }

    struct Jahresposten: Equatable, Sendable { let name: String, termin: Date, cent: Int }

    /// Was seltener als monatlich abgeht, in den nächsten zwölf Monaten.
    static func imJahr(_ k: Konto) -> [Jahresposten] {
        guard let ende = Calendar.current.date(byAdding: .year, value: 1, to: k.heute) else { return [] }
        let amWochenende = k.liste.buchenAmWochenende
        return k.liste.filter { (AbosForecast.monthStep($0.cadence) ?? 0) > 1 && LeftToPayCalculator.zaehlt($0, zuordnung: k.zuordnung) }
            .flatMap { p in
                p.offeneTermine(vor: ende, heute: k.heute, enthalten: k.enthalten, amWochenende: amWochenende)
                    .map { Jahresposten(name: p.displayName, termin: $0, cent: Glatt.cents(abs(p.lastAmount))) }
            }
            .sorted { ($0.termin, $0.name) < ($1.termin, $1.name) }
    }

    /// Der Stand am Ende jedes Tages bis gestern, älteste zuerst, höchstens `tage` und nicht weiter als die Umsätze.
    static func tagesstaende(_ k: Konto, tage: Int) -> [Int]? {
        guard let saldo = k.saldo, let beginn = k.beginn else { return nil }
        // Was die Bank schon abgezogen hat, ist noch nicht gebucht.
        let unterwegs = k.enthalten ? AvailableBalance.pendingDebitSum(k.buchungen, stand: k.heute) : 0
        return Vorschau.tagesstaende(jetzt: Glatt.cents(saldo) - Glatt.cents(unterwegs), k.gebucht.map { .init(datum: $0.datum, cent: $0.regel.cent) },
                                     tage: min(tage, Calendar.current.tage(von: beginn, bis: k.heute)), heute: k.heute, .current)
    }
}

extension Reichweite.Konto {
    /// Aus den Einstellungen und dem letzten Abruf. `buchungen` sollten ein Jahr zurückreichen, sonst fehlen Jahresverträge.
    init(slotId: String, cfg: BankSlotSettings, buchungen: [TransactionsResponse.Transaction], liste: [SubscriptionCandidate],
         zuordnung: RecurringAssignments, zyklusende: Date, letztesGehalt: Date?, heute: Date = Date()) {
        let dispoOffen = AvailableBalance.dispoOffen(cfg, slotId: slotId)
        self.init(buchungen: buchungen, gebucht: buchungen.compactMap(Reichweite.Buchung.init), liste: liste, zuordnung: zuordnung,
                  saldo: dispoOffen ? nil : UserDefaults.standard.object(forKey: "simplebanking.cachedBalance.\(slotId)") as? Double, dispoOffen: dispoOffen,
                  pufferCent: max(0, cfg.pufferCent), dispoCent: cfg.dispoLimit * 100, enthalten: AvailableBalance.enthalten(buchungen, slotId: slotId),
                  unsicher: AvailableBalance.unklar(buchungen, slotId: slotId),
                  gehalt: Reichweite.gehaltKommt(cfg, letztes: letztesGehalt, heute: heute) ? (zyklusende, cfg.effectiveSalaryDay) : nil,
                  lueckenlosAb: Reichweite.lueckenlos(slotId), heute: heute)
    }
}

extension Reichweite {
    static func umsaetzeBis(_ slotId: String) -> String { "simplebanking.umsaetzeBis.\(slotId)" }
    /// Bis zu welchem Tag die Umsätze reichen. `nil`, solange kein Abruf geglückt ist.
    static func abgerufenBis(_ slotId: String) -> Date? {
        slotId.hasPrefix("demo-") ? Date() : UserDefaults.standard.string(forKey: umsaetzeBis(slotId)).flatMap(AbosForecast.parseDate)
    }
    static func lueckenlosAb(_ slotId: String) -> String { "simplebanking.lueckenlosAb.\(slotId)" }
    static func lueckenlos(_ slotId: String) -> Date? { UserDefaults.standard.string(forKey: lueckenlosAb(slotId)).flatMap(AbosForecast.parseDate) }

    /// Ein geglückter Abruf ab diesem Tag (yyyy-MM-dd). Lag der letzte davor, fehlt, was dazwischen gebucht wurde, und
    /// die Vorschau hielte die Lücke für eine sparsame Zeit. Eine Buchungspause allein beweist nichts.
    static func abgerufen(slotId: String, ab: String, heute: String = AbosForecast.dayKey(Date())) {
        let d = UserDefaults.standard, letzter = d.string(forKey: umsaetzeBis(slotId)), bisher = d.string(forKey: lueckenlosAb(slotId))
        d.set(letzter.map { $0 < ab } == true ? ab : bisher.map { min($0, ab) }, forKey: lueckenlosAb(slotId))
        d.set(heute, forKey: umsaetzeBis(slotId))
    }
}
