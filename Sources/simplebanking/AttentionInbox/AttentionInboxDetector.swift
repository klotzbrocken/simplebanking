import Foundation

// MARK: - Card Types

enum AttentionCardType {
    case subscriptionPriceIncrease
    case unusuallyHighExpense
    case newMerchant
    case incomeMissing
    case newDirectDebit
    case possibleDuplicate
    case categorySpike
    case reminder
    case unknownMerchants
    case returned
    case refundExpected
    case moneyTight

    var iconName: String {
        switch self {
        case .subscriptionPriceIncrease: return "arrow.up.circle.fill"
        case .unusuallyHighExpense:      return "exclamationmark.triangle.fill"
        case .newMerchant:               return "storefront.fill"
        case .incomeMissing:             return "clock.badge.exclamationmark.fill"
        case .newDirectDebit:            return "directcurrent"
        case .possibleDuplicate:         return "doc.on.doc.fill"
        case .categorySpike:             return "chart.line.uptrend.xyaxis"
        case .reminder:                  return "bell.fill"
        case .unknownMerchants:          return "questionmark.circle.fill"
        case .returned:                  return "arrow.uturn.backward.circle.fill"
        case .refundExpected:            return "shippingbox.fill"
        case .moneyTight:                return "eurosign.circle.fill"
        }
    }

}

struct AttentionCard: Identifiable {
    let id = UUID()
    let type: AttentionCardType
    let priority: Int
    let title: String
    let body: String
    let detail: String           // Betrag oder Datum als Anzeigetext
    let relatedTxId: String?     // fingerprint für "Ansehen"-Aktion
    /// Stabiler Schlüssel für „Gelesen“ und „Nicht mehr zeigen“. Er trägt seinen Anlass (Buchung, Betrag oder Monat):
    /// Wer einen Ausschlag im Juni stumm schaltet, soll vom nächsten im Dezember hören.
    let snoozeKey: String

    /// Die Händler, um die es geht. Sie halten doppelte Meldungen derselben Buchung auseinander (siehe `analyze`).
    var merchants: [String] = []

    /// Seit wann es das gibt. Nur damit darf die Karte auch als Mitteilung kommen (`Hinweismitteilung`), eine Vermutung nie.
    var seit: Date? = nil
}

// MARK: - „Gelesen" mit Verfall

/// Eine weggeklickte Karte bleibt bis zum Ende des **folgenden** Tages still.
///
/// Bis 2.3.0 war die Liste der weggeklickten Schlüssel additiv und **permanent**,
/// obwohl der Kommentar an ihr „persists until midnight next day" behauptete. Gemessen
/// am 19.11.2026 an einem echten Konto: 15 Schlüssel, darunter `cat-spike:Mobilitaet`
/// und, in anderen Fällen, `salary-missing`. Der erste schaltet jeden künftigen
/// Ausschlag dieser Kategorie still, der zweite die einzige Karte mit Priorität 1, und
/// zwar für immer und mit einem Klick. Ein Kategorie-Ausschlag im nächsten Juni ist
/// eine neue Nachricht unter einem alten Schlüssel.
enum AttentionSnooze {
    static let storageKey = "attentionInbox.snoozedUntil"

    /// Ende des Tages **nach** dem Klick, nicht die nächste Mitternacht: Ein Klick um
    /// 23:50 soll nicht zehn Minuten später dieselbe Karte wieder zeigen.
    static func verfall(ab jetzt: Date, kalender: Calendar = .current) -> Date {
        guard let morgen = kalender.date(byAdding: .day, value: 1, to: kalender.startOfDay(for: jetzt)),
              let danach = kalender.date(byAdding: .day, value: 1, to: morgen)
        else { return jetzt.addingTimeInterval(2 * 86_400) }
        return danach
    }

    /// Die noch gültigen Schlüssel. Abgelaufene fallen weg, die Karte kommt zurück.
    static func gueltige(_ gespeichert: [String: Double], jetzt: Date = Date()) -> Set<String> {
        let grenze = jetzt.timeIntervalSinceReferenceDate
        return Set(gespeichert.filter { $0.value > grenze }.keys)
    }

    /// Neue Schlüssel dazu, abgelaufene gleich mit aufgeräumt. Mit `tage` für eine einzelne Karte so lange still.
    static func ergaenzt(_ gespeichert: [String: Double],
                         um schluessel: [String],
                         tage: Int? = nil,
                         jetzt: Date = Date()) -> [String: Double] {
        var neu = gespeichert.filter { $0.value > jetzt.timeIntervalSinceReferenceDate }
        let bis = (tage.map { jetzt.addingTimeInterval(Double($0) * 86400) } ?? verfall(ab: jetzt)).timeIntervalSinceReferenceDate
        for s in schluessel { neu[s] = bis }
        return neu
    }
}

// MARK: - Detector

enum AttentionInboxDetector {

    // MARK: Public Entry Point

    /// - recent:  Transaktionen der letzten ~60 Tage (vm.transactions)
    /// - history: Transaktionen der letzten 400 Tage (aus DB). Einkäufe und neue Händler schauen nur 90 zurück.
    /// - stumm:   Weggeklickte Hinweise. Sie fallen vor jedem Kürzen heraus, sonst belegten sie die Plätze der übrigen.
    /// - knapp:   Konten, auf denen das Geld nicht reicht (`geldKnapp`).
    static func analyze(
        recent: [TransactionsResponse.Transaction],
        history alles: [TransactionsResponse.Transaction],
        stumm: Set<String> = [],
        knapp: [AttentionCard] = [],
        heikles: Bool = UserDefaults.standard.bool(forKey: heikelSchalter),
        stand: (String) -> Date? = Reichweite.abgerufenBis
    ) -> [AttentionCard] {
        let heikel = heikles ? [] : heikle(alles), recent = heikles ? recent : recent.filter { !istHeikel($0) }
        func zeigbar(_ tx: TransactionsResponse.Transaction) -> Bool { !heikel.contains(tx.anreicherungsSchluessel) }
        let tief = alles.filter(zeigbar), gebucht = konten(alles), zeigbare = gebucht.mapValues { $0.filter { zeigbar($0.tx) } }
        var cards = knapp
        func laut(_ hoechstens: Int, _ karten: [AttentionCard]) -> [AttentionCard] {
            Array(karten.filter { !stumm.contains($0.snoozeKey) }.prefix(hoechstens))
        }

        // Nur Ausgaben (negative Beträge) aus den letzten 14 Tagen als "aktuell"
        let cutoff14  = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
        let cutoff7   = Calendar.current.date(byAdding: .day, value: -7,  to: Date()) ?? Date()

        let cutoff90  = Calendar.current.date(byAdding: .day, value: -89, to: Calendar.current.startOfDay(for: Date())) ?? Date()

        let history = tief.filter { txDate($0) >= cutoff90 }
        let recentExpenses14 = recent.filter { txDate($0) >= cutoff14 && txAmount($0) < 0 }
        let recentExpenses7  = recent.filter { txDate($0) >= cutoff7  && txAmount($0) < 0 }
        let historyExpenses  = history.filter { txAmount($0) < 0 }

        // Händler-Lookup aus History (älter als 14 Tage) als "bekannte" Händler
        let knownMerchants = Set(
            history.filter { txDate($0) < cutoff14 }.map { canonicalMerchant($0) }
        )

        cards += aufgaben(gebucht, heikel: heikel, vertraege: SubscriptionDetector.detect(in: tief, jetzt: Date()),
                          erwartet: Erstattungswunsch.alle, stand: stand, now: Date())
        cards += detectDuplicates(zeigbare, ab: Calendar.current.startOfDay(for: cutoff14))
        cards += laut(2, detectUnusualExpense(recent: recentExpenses7, history: historyExpenses))
        // Eine Buchung, zwei Karten: Telekom stand am 19.11.2026 im laufenden Programm
        // als „Neue Lastschrift" **und** als „Erster Einkauf" nebeneinander, gleicher
        // Betrag, gleicher Tag. Bei fünf Plätzen kostet das einen anderen Hinweis. Die
        // Lastschrift ist die stärkere Aussage, sie deutet auf etwas Wiederkehrendes. Das gilt
        // auch für eine weggeklickte: Sie soll nicht als „Erster Einkauf" zurückkommen.
        let lastschriften = detectNewDirectDebit(zeigbare, ab: Calendar.current.startOfDay(for: cutoff14))
        let gezeigt = laut(2, lastschriften)
        cards += gezeigt
        cards += laut(2, detectNewMerchant(
            recent: recentExpenses14, knownMerchants: knownMerchants,
            bereitsGemeldet: Set((gezeigt + lastschriften.filter { stumm.contains($0.snoozeKey) }).flatMap(\.merchants))))
        cards += laut(1, detectCategorySpike(tief))
        cards += detectUnknownMerchants(alles)

        // Priorisieren + auf 5 begrenzen
        return laut(5, cards.sorted { $0.priority < $1.priority })
    }

    // MARK: - Detection Algorithms

    /// Was zu tun ist, je Konto. Nur davon darf etwas auch als Mitteilung kommen (`Hinweismitteilung`).
    /// - stand: bis zu welchem Tag die Umsätze reichen. Ohne ihn fehlt vielleicht nur ein Abruf.
    static func aufgaben(
        _ history: [TransactionsResponse.Transaction], vertraege: [SubscriptionCandidate], erwartet: [String: Double], heikles: Bool = false,
        stand: (String) -> Date?, now: Date = Date()
    ) -> [AttentionCard] {
        aufgaben(konten(history), heikel: heikles ? [] : heikle(history),
                 vertraege: heikles ? vertraege : vertraege.filter { $0.matchedTransactions.first.map(istHeikel) != true },
                 erwartet: erwartet, stand: stand, now: now)
    }

    private static func aufgaben(
        _ gebucht: [String: [Gebucht]], heikel: Set<String>, vertraege: [SubscriptionCandidate], erwartet: [String: Double],
        stand: (String) -> Date?, now: Date
    ) -> [AttentionCard] {
        gebucht.flatMap { slot, alle -> [AttentionCard] in
            let b = alle.filter { !heikel.contains($0.tx.anreicherungsSchluessel) }
            return detectReturned(b, slot: slot, now: now)
                + (stand(slot).map { detectIncomeMissing(b, slot: slot, stand: min($0, now), now: now) } ?? [])
                + (erwartet.isEmpty ? [] : detectRefundDue(alle, erwartet: erwartet, now: now))
        } + detectSubscriptionIncrease(vertraege, now: now)
    }

    typealias Gebucht = (tx: TransactionsResponse.Transaction, b: Reichweite.Buchung)

    /// Je Konto: gebucht und ohne eigene Überträge.
    private static func konten(_ history: [TransactionsResponse.Transaction]) -> [String: [Gebucht]] {
        Dictionary(grouping: history) { $0.slotId ?? TransactionsDatabase.activeSlotId }
            .mapValues { $0.compactMap { tx in Reichweite.Buchung(tx).flatMap { $0.eigen ? nil : (tx, $0) } } }
    }

    /// Gesundheit, Glaube, Partei oder Gewerkschaft: Hinweise dazu gibt es nur auf Wunsch und nie als Mitteilung.
    static let heikelSchalter = "heikleHinweise"
    static func istHeikel(_ tx: TransactionsResponse.Transaction) -> Bool {
        TransactionCategorizer.category(for: tx) == .gesundheit || Hinweisregeln.heikel(tx.regelbuchung)
    }
    private static func heikle(_ txs: [TransactionsResponse.Transaction]) -> Set<String> { Set(txs.filter(istHeikel).map(\.anreicherungsSchluessel)) }

    /// Eine Lastschrift ging zurück und ist wohl noch offen (`Hinweisregeln.zurueckgegangen`), in den letzten 60 Tagen.
    private static func detectReturned(_ k: [Gebucht], slot: String, now: Date) -> [AttentionCard] {
        let regeln = k.map(\.b.regel)
        return Hinweisregeln.zurueckgegangen(regeln, ab: now.addingTimeInterval(-60 * 86400), .current).map { fund in
            let (tx, b) = k[fund.eingang], name = regeln[fund.zahlung ?? fund.eingang].name ?? "", betrag = formatAmount(Double(b.regel.cent) / 100)
            return AttentionCard(
                type: .returned,
                priority: 1,
                title: L10n.t("Zahlung zurückgegangen: \(name)", "Payment returned: \(name)"),
                body: (fund.zahlung == nil
                       ? L10n.t("Eine Abbuchung ging zurück und ist wohl noch offen.", "A debit was returned and is probably still unpaid.")
                       : L10n.t("Die Abbuchung von \(name) ging zurück und ist wohl noch offen.", "The debit from \(name) was returned and is probably still unpaid."))
                    + (fund.entgelt == 0 ? "" : " " + L10n.t("Deine Bank nahm dafür \(formatAmount(Double(fund.entgelt) / 100)).",
                                                            "Your bank charged \(formatAmount(Double(fund.entgelt) / 100)) for it.")),
                detail: "\(betrag) · \(BalanceSubMetricsLabel.kurzdatum(b.datum))",
                relatedTxId: TransactionRecord.fingerprint(for: tx),
                snoozeKey: "returned:\(slot):\(TransactionRecord.fingerprint(for: tx))",
                merchants: [name],
                seit: b.datum
            )
        }
    }

    /// Geld, das sonst jeden Monat kam, blieb aus (`Hinweisregeln.ausgeblieben`). Bis 2.5.2 gab es das nur fürs Gehalt.
    private static func detectIncomeMissing(_ k: [Gebucht], slot: String, stand: Date, now: Date) -> [AttentionCard] {
        let ein = k.filter { $0.b.regel.cent > 0 }, eingaenge = ein.map(\.b.eingang)
        return Hinweisregeln.ausgeblieben(eingaenge, stand: stand, .current).map { r in
            let letzte = eingaenge[r.letzte], sonst = Calendar.current.component(.day, from: r.termin), heute = Calendar.current.component(.day, from: now)
            return AttentionCard(
                type: .incomeMissing,
                priority: 1,
                title: letzte.gehalt ? L10n.t("Gehalt noch nicht da", "Salary not here yet")
                    : L10n.t("Eingang fehlt: \(letzte.name)", "Missing payment: \(letzte.name)"),
                body: L10n.t("Die Zahlung von \(letzte.name) kam sonst um den \(sonst). Heute ist der \(heute).",
                             "The payment from \(letzte.name) usually came around day \(sonst). Today is day \(heute)."),
                detail: L10n.t("Zuletzt \(formatAmount(Double(letzte.cent) / 100)) am \(BalanceSubMetricsLabel.kurzdatum(letzte.datum))",
                               "Last \(formatAmount(Double(letzte.cent) / 100)) on \(BalanceSubMetricsLabel.kurzdatum(letzte.datum))"),
                relatedTxId: TransactionRecord.fingerprint(for: ein[r.letzte].tx),
                snoozeKey: "income-missing:\(slot):\(letzte.name):\(AbosForecast.dayKey(r.termin).prefix(7))",
                merchants: [letzte.name],
                seit: r.termin
            )
        }
    }

    /// Vorgemerkt mit „Erstattung erwartet“, und nach zwei Wochen kam noch nichts.
    private static func detectRefundDue(_ k: [Gebucht], erwartet: [String: Double], now: Date) -> [AttentionCard] {
        k.compactMap { tx, b in
            guard let vorgemerkt = erwartet[Erstattungswunsch.schluessel(tx)], now >= Erstattungswunsch.erinnern(vorgemerkt),
                  Hinweisregeln.gutschrift(zu: b.regel, vorgemerkt: Date(timeIntervalSinceReferenceDate: vorgemerkt), in: k.map(\.b.regel)) == nil
            else { return nil }
            let name = b.regel.name ?? ""
            return AttentionCard(
                type: .refundExpected,
                priority: 2,
                title: L10n.t("Erstattung erwartet: \(name)", "Refund expected: \(name)"),
                body: L10n.t("Noch keine Gutschrift von \(name). Händler haben 14 Tage, dürfen aber auf die Ware warten.",
                             "No refund from \(name) yet. Shops have 14 days but may wait for the goods."),
                detail: "\(formatAmount(Double(-b.regel.cent) / 100)) · \(BalanceSubMetricsLabel.kurzdatum(b.datum))",
                relatedTxId: TransactionRecord.fingerprint(for: tx),
                snoozeKey: "refund:\(Erstattungswunsch.schluessel(tx))",
                merchants: [name],
                // Wer Heikles selbst vormerkt, bekommt den Hinweis, aber nicht auf den Sperrbildschirm.
                seit: istHeikel(tx) ? nil : Erstattungswunsch.erinnern(vorgemerkt)
            )
        }
    }

    /// Solange das Urteil so lautet. Gemeldet wird nur der Wechsel dahin, und nur mit zwei Tagen Vorlauf.
    static func geldKnapp(_ lage: Reichweite.Lage, slot: String, konto: String?, seit: Double?) -> AttentionCard? {
        guard let v = lage.vorschau, v.urteil == .reichtNicht,
              let engster = Calendar.current.date(byAdding: .day, value: v.engster, to: lage.heute) else { return nil }
        let wechsel = seit.flatMap { $0 > 1 ? Date(timeIntervalSinceReferenceDate: $0) : nil }
        func euro(_ cent: Int) -> String { formatAmount((Double(cent) / 100).rounded()).replacingOccurrences(of: ",00", with: "") }
        let tief = v.tief(puffer: lage.pufferCent), am = BalanceSubMetricsLabel.kurzdatum(engster)
        return AttentionCard(
            type: .moneyTight,
            priority: 1,
            title: L10n.t("Geld wird knapp", "Money is getting tight") + (konto.map { ": \($0)" } ?? ""),
            body: v.engster > 0
                ? L10n.t("Voraussichtlich reicht es nicht, am engsten wird der \(am)", "It probably won't be enough. The tightest day is \(am).")
                : L10n.t("Voraussichtlich reicht es nicht.", "It probably won't be enough."),
            // Dieselbe Zahl wie der Tiefpunkt der Kurve auf dem iPhone.
            detail: tief.stand < 0 ? L10n.t("Dann steht das Konto wohl bei \(euro(tief.stand))", "The balance will probably be \(euro(tief.stand))")
                : L10n.t("Dann steht das Konto wohl bei \(euro(tief.stand)), das ist unter deinem Puffer", "The balance will probably be \(euro(tief.stand)), below your buffer"),
            relatedTxId: nil,
            // Schwankt das Urteil, bleibt es bis zum Gehalt bei einem Hinweis.
            snoozeKey: "tight:\(slot):\(AbosForecast.dayKey(lage.termin ?? wechsel ?? lage.heute).prefix(7))",
            seit: v.engster >= 2 ? wechsel : nil
        )
    }

    /// F: Doppelt abgebucht (`Hinweisregeln.doppelt`), in den letzten 14 Tagen.
    private static func detectDuplicates(_ gebucht: [String: [Gebucht]], ab: Date) -> [AttentionCard] {
        // Je Konto: Derselbe Kauf auf zwei Konten ist nicht doppelt.
        gebucht.values.flatMap { buchungen -> [AttentionCard] in
            Hinweisregeln.doppelt(buchungen.map(\.b.regel), .current).compactMap { fund in
                let tx = buchungen[fund[0]].tx, b = buchungen[fund[0]].b.regel
                guard let datum = b.datum, datum >= ab else { return nil }
                let name = b.name ?? "", betrag = formatAmount(Double(-b.cent) / 100)
                return AttentionCard(
                    type: .possibleDuplicate,
                    priority: 1,
                    title: "Möglicherweise doppelt: \(name)",
                    body: "\(fund.count == 2 ? "Zwei" : "\(fund.count)") Abbuchungen am selben Tag mit gleichem Betrag und Text. Bisher kam nichts zurück.",
                    detail: betrag + " × \(fund.count)",
                    relatedTxId: TransactionRecord.fingerprint(for: tx),
                    snoozeKey: "duplicate:\(name):\(-b.cent):\(tx.bookingDate ?? "")"
                )
            }
        }
    }

    /// A: Abo oder Vertrag ist teurer geworden.
    ///
    /// Gemeldet wird ein **neuer Preis**, über das SEPA-Mandat belegt (`Hinweisregeln.preis`), einmal: nach der zweiten
    /// Abbuchung, bis zur dritten. Eine einzelne höhere ist oft eine Nachzahlung und steht nur in „Abos & Verträge".
    internal static func detectSubscriptionIncrease(_ vertraege: [SubscriptionCandidate], now: Date = Date()) -> [AttentionCard] {
        let zuordnung = RecurringAssignments.current(), ab = now.addingTimeInterval(-31 * 86400)
        return vertraege.compactMap { kandidat in
            guard let p = kandidat.preis, p.teurer, p.bestaetigt, kandidat.lastDate >= ab, !zuordnung.isExcluded(kandidat.id),
                  kandidat.matchedTransactions.prefix(while: { Glatt.cents(abs($0.parsedAmount)) == p.neu }).count == 2 else { return nil }
            let (alt, neu) = (formatAmount(Double(p.alt) / 100), formatAmount(Double(p.neu) / 100))
            return AttentionCard(
                type: .subscriptionPriceIncrease,
                priority: 2,
                title: "\(kandidat.displayName) ist teurer geworden",
                body: "Seit \(monthName(p.seit)) werden \(neu) abgebucht, vorher \(alt). Das sind \(formatAmount(Double(p.imJahr) / 100)) mehr im Jahr.",
                detail: "\(alt) → \(neu)",
                relatedTxId: kandidat.matchedTransactions.first.map { TransactionRecord.fingerprint(for: $0) },
                // Der Betrag gehört in den Schlüssel: Wer eine Stufe wegklickt, soll bei
                // der naechsten Erhöhung wieder einen Hinweis bekommen.
                snoozeKey: "sub-increase:\(kandidat.id):\(p.neu)",
                seit: kandidat.lastDate
            )
        }
    }

    /// H: Händler, bei denen die App nicht sicher ist. Der Hinweis nennt keine Namen, er führt zu den Fragen (`Fragerundenblatt`).
    internal static func detectUnknownMerchants(_ history: [TransactionsResponse.Transaction]) -> [AttentionCard] {
        let fragen = TransactionCategorizer.offeneHaendler(history), anzahl = fragen.reduce(0) { $0 + $1.anzahl }
        guard !fragen.isEmpty else { return [] }
        return [AttentionCard(
            type: .unknownMerchants,
            priority: 3,
            title: L10n.t("\(fragen.count) Händler ohne sichere Kategorie", "\(fragen.count) merchants without a sure category"),
            body: L10n.t("Bei \(anzahl) Buchungen rät die App. Eine Antwort je Händler ordnet sie ein, auch die künftigen.",
                         "The app is guessing at \(anzahl) bookings. One answer per merchant sorts them, including future ones."),
            detail: L10n.t("Dauert etwa eine Minute", "Takes about a minute"),
            relatedTxId: nil,
            // Ohne Anlass im Schlüssel: Wer das nicht will, soll es nicht bei jedem neuen Händler wieder lesen.
            snoozeKey: "unknown-merchants"
        )]
    }

    /// B: Ungewöhnlich hohe Einzelausgabe
    private static func detectUnusualExpense(
        recent: [TransactionsResponse.Transaction],
        history: [TransactionsResponse.Transaction]
    ) -> [AttentionCard] {
        // Median-Betrag je Merchant aus History
        var medians: [String: Double] = [:]
        let byMerchant = Dictionary(grouping: history, by: { canonicalMerchant($0) })
        for (merchant, txs) in byMerchant where txs.count >= 3 {
            let amounts = txs.map { abs(txAmount($0)) }.sorted()
            let mid     = amounts.count / 2
            medians[merchant] = amounts.count % 2 == 0
                ? (amounts[mid - 1] + amounts[mid]) / 2
                : amounts[mid]
        }

        var cards: [AttentionCard] = []
        for tx in recent {
            let name   = canonicalMerchant(tx)
            let amount = abs(txAmount(tx))
            guard let median = medians[name], median > 5 else { continue }
            // Trigger: mehr als 2× Median UND mindestens 20€ absolut
            guard amount > median * 2.0 && amount - median > 20 else { continue }
            cards.append(AttentionCard(
                type: .unusuallyHighExpense,
                priority: 2,
                title: "Ungewöhnlich hohe Ausgabe bei \(name)",
                body: "Diese Abbuchung ist deutlich höher als dein üblicher Betrag dort.",
                detail: formatAmount(amount) + " (normal ~\(formatAmount(median)))",
                relatedTxId: TransactionRecord.fingerprint(for: tx),
                snoozeKey: "unusual-expense:\(name):\(tx.bookingDate ?? "")"
            ))
        }
        return cards
    }

    /// E: Neue Lastschrift (`Hinweisregeln.neueAbbucher`), in den letzten 14 Tagen. Verglichen wird mit allem, was `gebucht` hat.
    private static func detectNewDirectDebit(_ gebucht: [String: [Gebucht]], ab: Date) -> [AttentionCard] {
        gebucht.flatMap { slot, k -> [AttentionCard] in
            let regeln = k.map(\.b.regel)
            guard let beginn = regeln.compactMap(\.datum).min() else { return [] }
            return Hinweisregeln.neueAbbucher(regeln, ab: ab, beginn: beginn, .current).map { i in
                let (tx, b) = k[i], name = b.regel.name ?? ""
                // § 675x Abs. 2 und 4 BGB, gelesen am 26.12.2026. Firmen haben das mit ihrer Bank meist ausgeschlossen.
                let frist = Zahlungsart(b.regel) == .lastschrift ? Calendar.current.date(byAdding: .day, value: Rueckholfrist.tage, to: b.datum) : nil
                return AttentionCard(
                    type: .newDirectDebit,
                    priority: 2,
                    title: L10n.t("Neue Lastschrift: \(name)", "New direct debit: \(name)"),
                    body: L10n.t("In deinen Umsätzen hat \(name) bisher nie abgebucht.", "\(name) has never debited in your transactions before.")
                        + (frist.map { " " + L10n.t("Zurückgeben kannst du sie 8 Wochen ohne Gründe, rechnerisch bis \(BalanceSubMetricsLabel.kurzdatum($0))",
                                                    "You can return it for 8 weeks without giving reasons, by calculation until \(BalanceSubMetricsLabel.kurzdatum($0)).") } ?? ""),
                    detail: "\(formatAmount(Double(-b.regel.cent) / 100)) · \(BalanceSubMetricsLabel.kurzdatum(b.datum))",
                    relatedTxId: TransactionRecord.fingerprint(for: tx),
                    snoozeKey: "new-debit:\(slot):\(TransactionRecord.fingerprint(for: tx))",
                    merchants: [name]
                )
            }
        }
    }

    /// C: Neuer Händler
    internal static func detectNewMerchant(
        recent: [TransactionsResponse.Transaction],
        knownMerchants: Set<String>,
        bereitsGemeldet: Set<String> = []
    ) -> [AttentionCard] {
        var seen  = Set<String>()
        var cards: [AttentionCard] = []
        for tx in recent {
            let name = canonicalMerchant(tx)
            guard !name.isEmpty, name != "Unbekannt", name != "Bargeldabhebung" else { continue }
            guard !knownMerchants.contains(name), !seen.contains(name),
                  !bereitsGemeldet.contains(name) else { continue }
            seen.insert(name)
            let amount = abs(txAmount(tx))
            cards.append(AttentionCard(
                type: .newMerchant,
                priority: 3,
                title: "Erster Einkauf bei \(name)",
                body: "Dieser Händler ist in deiner bisherigen Transaktionshistorie neu.",
                detail: formatAmount(amount) + " · \(tx.bookingDate ?? "")",
                relatedTxId: TransactionRecord.fingerprint(for: tx),
                snoozeKey: "new-merchant:\(name)",
                merchants: [name]
            ))
        }
        return cards
    }

    /// G: Eine Kategorie liegt im laufenden Monat schon deutlich über einem üblichen ganzen (`Hinweisregeln.ueblich`).
    internal static func detectCategorySpike(_ history: [TransactionsResponse.Transaction], now: Date = Date()) -> [AttentionCard] {
        let kalender = Calendar.current
        // Kommt ein Konto später dazu, sähe jeder Monat danach teurer aus.
        let konten = Dictionary(grouping: history, by: \.slotId).values.map { $0.compactMap(Reichweite.Buchung.init) }
        guard let beginn = konten.compactMap({ $0.map(\.datum).min() }).max() else { return [] }
        let monate = [0] + (1...12).map(-).prefix { kalender.termin(1, monate: $0, nach: now) >= beginn }
        var summen: [TransactionCategory: [Int]] = [:]
        for b in konten.flatMap(Reichweite.ausgaben) where ![.umbuchung, .sparen, .einkommen, .gehalt].contains(b.kategorie) && b.datum <= now {
            guard let i = monate.firstIndex(where: { b.datum >= kalender.termin(1, monate: $0, nach: now) }) else { continue }
            summen[b.kategorie, default: Array(repeating: 0, count: monate.count)][i] -= b.regel.cent
        }
        return summen.compactMap { kategorie, je -> (mehr: Int, karte: AttentionCard)? in
            guard let sonst = Hinweisregeln.ueblich(je[0], davor: Array(je.dropFirst())), sonst > 0 else { return nil }
            let mehr = formatAmount(Double(je[0] - sonst) / 100)
            return (je[0] - sonst, AttentionCard(
                type: .categorySpike,
                priority: 3,
                title: "\(kategorie.displayName) diesen Monat deutlich höher",
                body: "Du hast bisher \(formatAmount(Double(je[0]) / 100)) ausgegeben. Üblich sind \(formatAmount(Double(sonst) / 100)) im ganzen Monat.",
                detail: "\(mehr) mehr",
                relatedTxId: nil,
                snoozeKey: "cat-spike:\(kategorie.rawValue):\(AbosForecast.dayKey(now).prefix(7))"
            ))
        }.sorted { $0.mehr > $1.mehr }.map(\.karte)
    }

    // MARK: - Helpers

    private static let isoFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let eurFmt: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.numberStyle = .currency
        f.currencyCode = "EUR"
        f.maximumFractionDigits = 2
        return f
    }()

    static func txAmount(_ tx: TransactionsResponse.Transaction) -> Double {
        tx.parsedAmount  // handles German "1.200,50" format via AmountParser
    }

    private static func txDate(_ tx: TransactionsResponse.Transaction) -> Date {
        txDateOpt(tx) ?? .distantPast
    }

    private static func txDateOpt(_ tx: TransactionsResponse.Transaction) -> Date? {
        guard let s = tx.bookingDate ?? tx.valueDate else { return nil }
        return isoFmt.date(from: s)
    }

    static func canonicalMerchant(_ tx: TransactionsResponse.Transaction) -> String {
        MerchantResolver.resolve(transaction: tx).effectiveMerchant
    }

    private static let monthFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "MMMM yyyy"
        return f
    }()

    private static func monthName(_ date: Date) -> String {
        monthFmt.string(from: date)
    }

    private static func formatAmount(_ amount: Double) -> String {
        eurFmt.string(from: NSNumber(value: amount)) ?? String(format: "%.2f €", amount)
    }
}
