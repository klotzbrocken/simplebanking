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
        /// Warum es kein Urteil gibt.
        let grund: Grund?
        /// Das nächste Gehalt.
        let termin: Date?
        let jahr: [Jahresposten]
        /// Wie tief das Konto im Monat sonst geht, in Cent.
        var tief: Int?
        /// Wie viele der letzten höchstens 365 Tage im Minus endeten.
        var minus: Tagezahl?
        /// Der erwartete Verlauf, Tag für Tag. Auch ohne Urteil, wenn dafür noch Umsätze fehlen.
        var prognose: Prognose.Ergebnis?
        /// Was dieses Konto zum Finanzstatus beiträgt.
        var status: Finanzstatus.Konto?
        let pufferCent: Int
        let heute: Date

        enum Grund: Equatable, Sendable { case dispo, gehaltFehlt, umsaetze(tage: Int) }
        /// `dauerhaft`: ein halbes Jahr ohne Pause und tief im Dispo (`Hinweisregeln.dauerhaftImDispo`).
        struct Tagezahl: Equatable, Sendable { let tage: Int, von: Int, dauerhaft: Bool }
    }

    static func lage(_ k: Konto) -> Lage {
        let g = Grundlage(k), v = vorschau(k, g), fehlen = fehlendeTage(k)
        let grund: Lage.Grund? = v != nil ? nil : k.dispoOffen ? .dispo : k.saldo == nil ? nil
            : k.gehalt.map { $0.termin <= Calendar.current.startOfDay(for: k.heute) } == true ? .gehaltFehlt : fehlen > 0 ? .umsaetze(tage: fehlen) : nil
        let staende = tagesstaende(k, tage: 365)
        return Lage(vorschau: v, grund: grund, termin: k.gehalt?.termin, jahr: imJahr(k),
                    tief: staende.flatMap { Vorschau.tiefststand($0, heute: Calendar.current.startOfDay(for: k.heute), .current) },
                    minus: staende.map { .init(tage: $0.count { $0 < 0 }, von: $0.count, dauerhaft: Hinweisregeln.dauerhaftImDispo($0, dispo: k.dispoCent)) },
                    prognose: prognose(k, g), status: k.beginn.map { .init(k, staende: staende, beginn: $0) }, pufferCent: k.pufferCent, heute: k.heute)
    }

    // MARK: - Gehalt

    /// Die Zahlungen, nach denen sich „bis zum Gehalt“ richtet (`Eingaenge.gehaelter`).
    static func gehaelter(_ buchungen: [TransactionsResponse.Transaction], heute: Date) -> [Date] {
        let ein = buchungen.filter { $0.parsedAmount > 0 && $0.zahlungsart == .gehalt }.compactMap(Buchung.init)
            .map(\.eingang).filter { $0.datum <= heute }
        return Eingaenge.gehaelter(ein, heute: heute).map { ein[$0].datum }.sorted()
    }

    /// Der Tag im Monat, an dem das Gehalt kommt. Blieb es zwei Monate aus, ist offen, ob noch eins kommt.
    static func erkannterTag(_ gehaelter: [Date], gewaehlt: Bool = false, heute: Date) -> Int? {
        guard let letztes = gehaelter.last, letztes > heute.addingTimeInterval(-62 * 86400) else { return nil }
        return Faelligkeit.gehaltstag(gehaelter, gewaehlt: gewaehlt, .current)
    }

    /// Kommt auf diesem Konto ein Gehalt? Steht der Tag nur auf der Vorgabe und kam in zwei Monaten keins, wohl nicht.
    static func gehaltKommt(_ cfg: BankSlotSettings, letztes: Date?, heute: Date = Date()) -> Bool {
        letztes.map { $0 > heute.addingTimeInterval(-62 * 86400) } ?? false
            || cfg.salaryAmount > 0 || !cfg.gehaltstagIstVorgabe
    }

    /// Die Einstellungen eines Kontos mit dem Gehaltstag aus seinen Umsätzen, dazu das letzte Gehalt. Ein neuer Tag
    /// kommt nach `neu` und wird später auf dem MainActor gespeichert, dort speichert auch das Einstellungsfenster.
    static func gehaltLernen(_ buchungen: [TransactionsResponse.Transaction], slotId: String, _ neu: inout [String: Int?]) -> (BankSlotSettings, Date?) {
        var cfg = BankSlotSettingsStore.load(slotId: slotId)
        let g = gehaelter(buchungen, heute: Date()), tag = erkannterTag(g, gewaehlt: !cfg.gehaltstagIstVorgabe, heute: Date())
        if tag != cfg.erkannterGehaltstag { neu[slotId] = .some(tag); cfg.erkannterGehaltstag = tag }
        return (cfg, g.last)
    }

    // MARK: - Reicht es?

    /// Reicht es bis zum Gehalt? Ohne Gehalt zählen die nächsten 30 Tage.
    /// `nil`, solange das Gehalt überfällig ist, Umsätze fehlen oder der Kontostand nichts taugt.
    static func vorschau(_ k: Konto) -> Vorschau? { vorschau(k, Grundlage(k)) }

    private static func vorschau(_ k: Konto, _ g: Grundlage) -> Vorschau? {
        guard let saldo = k.saldo, let beginn = k.beginn else { return nil }
        let h = Calendar.current.startOfDay(for: k.heute), tage = k.gehalt.map { Calendar.current.tage(von: h, bis: $0.termin) } ?? Prognose.horizont
        return Vorschau(verfuegbar: Glatt.cents(saldo) - k.pufferCent, alltag: g.alltag, ereignisse: ereignisse(k, g, tage: tage),
                        tage: tage, beginn: beginn, heute: h, unsicher: k.unsicher, .current)
    }

    /// Dieselbe Rechnung Tag für Tag, 30 Tage, mindestens aber bis zum Gehalt.
    private static func prognose(_ k: Konto, _ g: Grundlage) -> Prognose.Ergebnis? {
        guard let saldo = k.saldo, let beginn = k.beginn else { return nil }
        let kalender = Calendar.current, h = kalender.startOfDay(for: k.heute)
        let tage = max(Prognose.horizont, k.gehalt.map { kalender.tage(von: h, bis: $0.termin) } ?? 0)
        return .init(tage: Prognose.verlauf(tage, start: Glatt.cents(saldo), amTag: g.alltag?.amTag ?? 0, ereignisse: ereignisse(k, g, tage: tage), heute: h),
                     rate: .init(tage: kalender.tage(von: beginn, bis: h), amTag: g.alltag?.amTag), lohn: g.lohn,
                     verspaetet: g.fest.map { .init(name: $0.name, datum: kalender.banktag(ab: $0.termin)) }.filter { $0.datum <= h }, gehaltAm: k.gehalt?.termin)
    }

    /// Was in den nächsten `tage` Tagen an einem festen Tag abgeht oder hereinkommt. Urteil und Kurve nehmen dieselbe Liste.
    private static func ereignisse(_ k: Konto, _ g: Grundlage, tage: Int) -> [Prognose.Ereignis] {
        let kalender = Calendar.current, h = kalender.startOfDay(for: k.heute), ende = kalender.date(byAdding: .day, value: tage, to: h) ?? h
        func tag(_ d: Date) -> Int { max(0, kalender.tage(von: h, bis: d)) }
        let offen = LeftToPayCalculator.offen(kandidaten: k.liste, zuordnung: k.zuordnung, gehaltAm: ende, heute: h, enthalten: k.enthalten)
        return LeftToPayCalculator.einzeln(k.buchungen, ohne: offen, vor: ende, heute: h, enthalten: k.enthalten).map {
            .init(tag: $0.tag.map(tag) ?? 0, name: MerchantResolver.anzeigeName($0.tx), cent: Glatt.cents($0.tx.parsedAmount), vorgemerkt: true)
        } + offen.posten.flatMap { p in
            (offen.faellig[p.id] ?? []).map {
                .init(tag: tag($0), name: p.displayName, cent: -Glatt.cents(abs(p.lastAmount)), sparen: Verpflichtungen.reiter(p, zuordnung: k.zuordnung) == .sparen)
            }
        } + g.fest.flatMap { r in
            // Auch ein Dauerauftrag kommt am Wochenende nicht an, sondern am nächsten Banktag. Was heute oder früher fällig war, zählt erst,
            // wenn es da ist.
            (r.gehalt ? Faelligkeit.gehaelter(ab: r.termin, tag: r.tag, vor: ende, kalender)
                : Faelligkeit.alle(ab: r.termin, tag: r.tag, monate: 1, vor: ende, amWochenende: false, kalender).map { kalender.banktag(ab: $0) })
                .filter { $0 > h }.map { .init(tag: tag($0), name: r.name, cent: r.cent, gehalt: r.gehalt) }
        }
    }

    /// Was aus allen Buchungen eines Kontos folgt, einmal für Urteil und Kurve: Erstattungen zu suchen dauert.
    private struct Grundlage {
        /// Alles außer laufenden, bestätigten Posten. Ein beendeter zählt mit: Vielleicht geht er nur unter anderem Namen weiter.
        let alltag: Vorschau.Alltag?
        /// Gehalt und andere Zahler mit festem Tag, auch eigene Konten, je so hoch wie zuletzt.
        let fest: [(name: String, cent: Int, termin: Date, tag: Int, gehalt: Bool)]
        let lohn: Prognose.Lohn

        init(_ k: Konto) {
            let kalender = Calendar.current, h = kalender.startOfDay(for: k.heute)
            let laufend = Set(k.liste.filter { LeftToPayCalculator.zaehlt($0, zuordnung: k.zuordnung) && $0.naechsterTermin(heute: k.heute, enthalten: k.enthalten) != nil }
                .flatMap(\.matchedTransactions).map(\.anreicherungsSchluessel))
            let ausgaben = ausgaben(k.gebucht).filter { !$0.eigen && !laufend.contains($0.schluessel) }
                .map { Vorschau.Zahlung(datum: $0.datum, cent: -$0.regel.cent, wer: $0.regel.name ?? "") }
            alltag = k.beginn.flatMap { .init(ausgaben, beginn: $0, heute: h, kalender) }

            let ein = k.gebucht.filter { $0.regel.cent > 0 && $0.datum <= h }
            let zuletzt = Eingaenge.gehaelter(ein.map(\.eingang), heute: h).map { ein[$0].eingang }.max { $0.datum < $1.datum }
            // Ein zweites Gehalt kommt an seinem Tag.
            let andere = ein.filter { !($0.regel.name == zuletzt?.name && $0.eingang.gehalt) }, e = andere.map(\.eingang)
            var fest = Eingaenge.reihen(e, heute: h, kalender).filter { !$0.vorbei }.map { r in
                (name: k.buchungen.first { $0.anreicherungsSchluessel == andere[r.letzte].schluessel }.map(MerchantResolver.anzeigeName) ?? e[r.letzte].name,
                 cent: e[r.letzte].cent, termin: r.termin, tag: r.tag, gehalt: false)
            }
            // Kam zwei Monate lang keins, ist offen, ob noch eins kommt.
            let aktuell = zuletzt.map { $0.datum > h.addingTimeInterval(-62 * 86400) } ?? false
            if aktuell, let zuletzt, let g = k.gehalt {
                fest.append((L10n.t("Gehalt", "Salary"), zuletzt.cent, g.termin, g.tag, true))
                lohn = .geplant
            } else {
                lohn = aktuell ? .keins : zuletzt.map { .ausgeblieben(seit: $0.datum) } ?? .keins
            }
            self.fest = fest
        }
    }

    /// Ohne Käufe, deren Geld zurückkam.
    static func ausgaben(_ gebucht: [Buchung]) -> [Buchung] {
        let erstattet = Set(Erstattungen.finde(gebucht.map(\.regel), .current).paare.map(\.zahlung))
        return gebucht.indices.filter { gebucht[$0].regel.cent < 0 && !erstattet.contains($0) }.map { gebucht[$0] }
    }

    /// So viele Tage Umsätze fehlen noch für ein Urteil.
    static func fehlendeTage(_ k: Konto) -> Int { Vorschau.fehlen(beginn: k.beginn ?? k.heute, heute: k.heute, .current) }

    // MARK: - Dazu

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
