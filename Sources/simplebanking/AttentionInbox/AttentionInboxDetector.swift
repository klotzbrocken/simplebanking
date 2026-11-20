import Foundation

// MARK: - Card Types

enum AttentionCardType {
    case subscriptionPriceIncrease
    case unusuallyHighExpense
    case newMerchant
    case salaryMissing
    case newDirectDebit
    case possibleDuplicate
    case categorySpike
    case reminder
    case unknownMerchants

    var iconName: String {
        switch self {
        case .subscriptionPriceIncrease: return "arrow.up.circle.fill"
        case .unusuallyHighExpense:      return "exclamationmark.triangle.fill"
        case .newMerchant:               return "storefront.fill"
        case .salaryMissing:             return "clock.badge.exclamationmark.fill"
        case .newDirectDebit:            return "directcurrent"
        case .possibleDuplicate:         return "doc.on.doc.fill"
        case .categorySpike:             return "chart.line.uptrend.xyaxis"
        case .reminder:                  return "bell.fill"
        case .unknownMerchants:          return "questionmark.circle.fill"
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
    let snoozeKey: String        // stabiler Key für Snooze-Persistenz (nicht der Titel)

    /// Die Händler, um die es geht. Zwei Aufgaben: Sie halten doppelte Meldungen
    /// derselben Buchung auseinander (siehe `analyze`), und bei `unknownMerchants`
    /// setzt „Ansehen" daraus den Filter der Umsatzliste.
    var merchants: [String] = []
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

    /// Neue Schlüssel dazu, abgelaufene gleich mit aufgeräumt.
    static func ergaenzt(_ gespeichert: [String: Double],
                         um schluessel: [String],
                         jetzt: Date = Date()) -> [String: Double] {
        var neu = gespeichert.filter { $0.value > jetzt.timeIntervalSinceReferenceDate }
        let bis = verfall(ab: jetzt).timeIntervalSinceReferenceDate
        for s in schluessel { neu[s] = bis }
        return neu
    }
}

// MARK: - Detector

enum AttentionInboxDetector {

    // MARK: Public Entry Point

    /// - recent:  Transaktionen der letzten ~60 Tage (vm.transactions)
    /// - history: Transaktionen der letzten 90 Tage (aus DB)
    static func analyze(
        recent: [TransactionsResponse.Transaction],
        history: [TransactionsResponse.Transaction],
        salaryDay: Int,
        salaryToleranceBefore: Int,
        salaryToleranceAfter: Int
    ) -> [AttentionCard] {
        var cards: [AttentionCard] = []

        // Nur Ausgaben (negative Beträge) aus den letzten 14 Tagen als "aktuell"
        let cutoff14  = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
        let cutoff7   = Calendar.current.date(byAdding: .day, value: -7,  to: Date()) ?? Date()
        let cutoff30  = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()

        let recentExpenses14 = recent.filter { txDate($0) >= cutoff14 && txAmount($0) < 0 }
        let recentExpenses7  = recent.filter { txDate($0) >= cutoff7  && txAmount($0) < 0 }
        let historyExpenses  = history.filter { txAmount($0) < 0 }

        // Händler-Lookup aus History (älter als 14 Tage) als "bekannte" Händler
        let knownMerchants = Set(
            history.filter { txDate($0) < cutoff14 }.map { canonicalMerchant($0) }
        )

        cards += detectSalaryMissing(recent: recent, salaryDay: salaryDay,
                                     toleranceBefore: salaryToleranceBefore,
                                     toleranceAfter: salaryToleranceAfter)
        cards += detectDuplicates(recent: recentExpenses7)
        cards += detectSubscriptionIncrease(history: history)
        cards += detectUnusualExpense(recent: recentExpenses7, history: historyExpenses)
        // Eine Buchung, zwei Karten: Telekom stand am 19.11.2026 im laufenden Programm
        // als „Neue Lastschrift" **und** als „Erster Einkauf" nebeneinander, gleicher
        // Betrag, gleicher Tag. Bei fünf Plätzen kostet das einen anderen Hinweis. Die
        // Lastschrift ist die stärkere Aussage, sie deutet auf etwas Wiederkehrendes.
        let lastschriftKarten = detectNewDirectDebit(recent: recentExpenses14, history: historyExpenses)
        cards += lastschriftKarten
        cards += detectNewMerchant(recent: recentExpenses14, knownMerchants: knownMerchants,
                                   bereitsGemeldet: Set(lastschriftKarten.flatMap(\.merchants)))
        cards += detectCategorySpike(recent: recent.filter { txDate($0) >= cutoff30 && txAmount($0) < 0 }, history: historyExpenses)
        cards += detectUnknownMerchants(history: historyExpenses)

        // Priorisieren + auf 5 begrenzen
        return Array(cards.sorted { $0.priority < $1.priority }.prefix(5))
    }

    // MARK: - Detection Algorithms

    /// D: Gehalt fehlt / verspätet
    /// - Parameter now: Current date — defaults to `Date()` in production, injectable for tests.
    ///
    /// Asymmetrische Toleranzen: `toleranceBefore` bestimmt wie früh das Gehalt akzeptiert
    /// wird (z.B. 28. bei nominalem 1., wenn 1. auf Sonntag fällt); `toleranceAfter` bestimmt
    /// die Grace-Period vor dem "Gehalt fehlt"-Alarm. Nur ein gemeinsamer Wert würde entweder
    /// früh gebuchtes Gehalt übersehen oder die Warnung zu spät feuern.
    internal static func detectSalaryMissing(
        recent: [TransactionsResponse.Transaction],
        salaryDay: Int,
        toleranceBefore: Int,
        toleranceAfter: Int,
        now: Date = Date()
    ) -> [AttentionCard] {
        guard salaryDay > 0 else { return [] }

        let cal = Calendar.current
        let today = cal.startOfDay(for: now)

        // Clamp salaryDay to month length and build the expected salary date for a given month-anchor.
        func salaryDate(forMonthOf anchor: Date) -> Date? {
            let days = cal.range(of: .day, in: .month, for: anchor)?.count ?? 28
            var comps = cal.dateComponents([.year, .month], from: anchor)
            comps.day = min(salaryDay, days)
            return cal.date(from: comps)
        }

        // If today is before this month's salary day, the last due date was in the previous month.
        guard let thisMonthExpected = salaryDate(forMonthOf: today) else { return [] }
        let expectedDate: Date
        if thisMonthExpected <= today {
            expectedDate = thisMonthExpected
        } else {
            // Cross-month: salary day hasn't come yet this month → check last month
            let firstOfThisMonth = cal.date(from: DateComponents(
                year: cal.component(.year, from: today),
                month: cal.component(.month, from: today), day: 1))!
            let prevMonthAnchor = cal.date(byAdding: .month, value: -1, to: firstOfThisMonth)!
            guard let prev = salaryDate(forMonthOf: prevMonthAnchor) else { return [] }
            expectedDate = prev
        }

        // Only fire if today is strictly past the after-tolerance + 2 day grace period.
        guard today > (cal.date(byAdding: .day, value: toleranceAfter + 2, to: expectedDate) ?? expectedDate)
        else { return [] }

        // Detection window nutzt die *Before*-Toleranz, damit früh gebuchtes Gehalt (z.B. 28.
        // bei nominalem 1.) erkannt wird. Mit nur `toleranceAfter` würden solche Zahlungen
        // aus dem Fenster fallen und die Karte fälschlich feuern.
        // `now` wird durchgereicht, damit Tests deterministisch sind — sonst würde
        // `detectedIncome` intern `Date()` verwenden und ein für April geschriebener
        // Test im Mai einen anderen Monats-Anker liefern.
        let detected = SalaryProgressCalculator.detectedIncome(
            salaryDay: salaryDay, tolerance: toleranceBefore, transactions: recent, now: now
        )
        guard detected <= 0 else { return [] }

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "de_DE")
        fmt.dateFormat = "d. MMMM"

        return [AttentionCard(
            type: .salaryMissing,
            priority: 1,
            title: "Gehaltseingang noch nicht erkannt",
            body: "Kein Gehaltseingang gefunden – erwartet um den \(fmt.string(from: expectedDate)).",
            detail: "Heute ist der \(cal.component(.day, from: today)).",
            relatedTxId: nil,
            snoozeKey: "salary-missing"
        )]
    }

    /// F: Doppelte Abbuchung
    private static func detectDuplicates(
        recent: [TransactionsResponse.Transaction]
    ) -> [AttentionCard] {
        var seen: [String: [TransactionsResponse.Transaction]] = [:]
        for tx in recent {
            let key = "\(canonicalMerchant(tx))|\(String(format: "%.2f", abs(txAmount(tx))))"
            seen[key, default: []].append(tx)
        }
        var cards: [AttentionCard] = []
        for (_, group) in seen where group.count >= 2 {
            let tx     = group[0]
            let name   = canonicalMerchant(tx)
            let amount = abs(txAmount(tx))
            // Bekannte monatliche Abos (spotify, netflix etc.) mit 2 Vorkommen in 7 Tagen ausschließen
            // Wenn Merchant ein Known-Service ist und Betrag < 30€ → kein Alert
            let isKnownSub = FixedCostsAnalyzer.categoryForMerchant(name) != .other && amount < 30
            guard !isKnownSub else { continue }
            cards.append(AttentionCard(
                type: .possibleDuplicate,
                priority: 1,
                title: "Möglicherweise doppelt: \(name)",
                body: "Zwei Abbuchungen mit gleichem Betrag innerhalb von 7 Tagen.",
                detail: formatAmount(amount) + " × \(group.count)",
                relatedTxId: TransactionRecord.fingerprint(for: tx),
                snoozeKey: "duplicate:\(name):\(String(format: "%.2f", amount))"
            ))
        }
        return cards
    }

    /// A: Abo oder Vertrag ist teurer geworden.
    ///
    /// Gemeldet wird ein **Wechsel des Preisniveaus**, über das SEPA-Mandat belegt
    /// (`SubscriptionDetector.preisaenderung`). Bis 2.3.0 verglich diese Stelle die
    /// jüngste Buchung mit dem **Mittelwert** der Gruppe, und das hatte zwei Fehler, die
    /// im Alltag auffallen: Eine einmalige Nachzahlung löste die Karte aus, obwohl sich
    /// kein Preis geändert hatte. Und nach einer echten Erhöhung feuerte sie
    /// **monatelang weiter**, weil der Mittelwert langsam nachzieht und damit jede
    /// Folgebuchung über ihm liegt.
    ///
    /// Kein Zeitfenster nötig: `preisaenderung` verlangt zwei Buchungen auf dem neuen
    /// Niveau und mindestens eine davor. In einer 90 Tage tiefen Historie liegt die
    /// Stufe damit zwangsläufig innerhalb dieser 90 Tage.
    internal static func detectSubscriptionIncrease(
        history: [TransactionsResponse.Transaction]
    ) -> [AttentionCard] {
        var cards: [AttentionCard] = []
        for kandidat in SubscriptionDetector.detect(in: history) {
            guard let stufe = kandidat.preisaenderung, stufe.istErhoehung else { continue }
            let prozent = Int((stufe.anteil * 100).rounded())
            cards.append(AttentionCard(
                type: .subscriptionPriceIncrease,
                priority: 2,
                title: "\(kandidat.displayName) ist teurer geworden",
                body: "Seit \(monthName(stufe.seit)) werden \(formatAmount(stufe.neu)) abgebucht, vorher \(formatAmount(stufe.alt)). Das sind \(prozent) % mehr.",
                detail: "\(formatAmount(stufe.alt)) → \(formatAmount(stufe.neu))",
                relatedTxId: kandidat.matchedTransactions.first.map { TransactionRecord.fingerprint(for: $0) },
                // Der Betrag gehört in den Schlüssel: Wer eine Stufe wegklickt, soll bei
                // der naechsten Erhöhung wieder einen Hinweis bekommen.
                snoozeKey: "sub-increase:\(kandidat.id):\(Int((stufe.neu * 100).rounded()))"
            ))
        }
        return Array(cards.prefix(2))
    }

    /// H: Die wenigen Händler, die das Unbekannte erklären.
    ///
    /// Gemessen am 19.11.2026 an drei Monaten echter Buchungen: 80 % des nicht
    /// zugeordneten Geldes steckten in **5 von 55** Händlern. Der Hinweis ist deshalb
    /// keine Statistik, sondern eine Aufforderung mit kurzem Weg: fünf Regeln statt 55.
    ///
    /// Drei Schranken, damit der Satz stimmt, wenn er erscheint: unter 100 EUR lohnt die
    /// Mühe nicht, unter acht Händlern ordnet man ohnehin alle zu, und tragen die
    /// fünf Größten nicht mindestens die Hälfte, ist das Geld zu breit verteilt und das
    /// Versprechen „zuordnen und fertig" wäre falsch.
    internal static func detectUnknownMerchants(
        history: [TransactionsResponse.Transaction]
    ) -> [AttentionCard] {
        var sums: [String: Double] = [:]
        var newest: [String: TransactionsResponse.Transaction] = [:]
        for tx in history where txAmount(tx) < 0 {
            guard TransactionCategorizer.category(for: tx) == .sonstiges else { continue }
            let name = canonicalMerchant(tx)
            guard !name.isEmpty, name != "Unbekannt", name != "Bargeldabhebung" else { continue }
            sums[name, default: 0] += abs(txAmount(tx))
            if txDate(tx) >= newest[name].map(txDate) ?? .distantPast { newest[name] = tx }
        }

        let total = sums.values.reduce(0, +)
        guard total >= 100, sums.count >= 8 else { return [] }

        let ranked = sums.sorted { $0.value > $1.value }
        var covered = 0.0
        var leading: [String] = []
        for (name, sum) in ranked.prefix(5) {
            leading.append(name)
            covered += sum
            if covered >= total * 0.8 { break }
        }
        guard covered >= total * 0.5, let top = leading.first else { return [] }

        let share = Int((covered / total * 100).rounded())
        return [AttentionCard(
            type: .unknownMerchants,
            priority: 3,
            title: leading.count == 1
                ? "Ein Händler erklärt deine unbekannten Ausgaben"
                : "\(leading.count) Händler erklären deine unbekannten Ausgaben",
            body: "\(share) % von \(formatAmount(total)) ohne Kategorie gehen an \(leading.joined(separator: ", ")). Eine Regel je Händler ordnet sie dauerhaft zu.",
            detail: formatAmount(covered) + " von \(formatAmount(total))",
            relatedTxId: newest[top].map { TransactionRecord.fingerprint(for: $0) },
            snoozeKey: "unknown-merchants:\(leading.joined(separator: "|"))",
            merchants: leading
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
                snoozeKey: "unusual-expense:\(name)"
            ))
        }
        return Array(cards.prefix(2)) // max 2 pro Durchlauf
    }

    /// E: Neue SEPA-Lastschrift
    private static func detectNewDirectDebit(
        recent: [TransactionsResponse.Transaction],
        history: [TransactionsResponse.Transaction]
    ) -> [AttentionCard] {
        let isDebit: (TransactionsResponse.Transaction) -> Bool = { tx in
            let addInfo = (tx.additionalInformation ?? "").uppercased()
            let purpose = (tx.remittanceInformation ?? []).joined().uppercased()
            return addInfo.contains("LASTSCHRIFT") || addInfo.contains("SEPA") ||
                   purpose.contains("LASTSCHRIFT") || tx.purposeCode == "DBIT"
        }

        // Bekannte Lastschrift-IBANs: nur aus History vor dem 14-Tage-Fenster (recent ⊆ history)
        let debitCutoff14 = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
        let knownIBANs = Set(
            history.filter { txDate($0) < debitCutoff14 }.compactMap { $0.creditor?.iban }.filter { !$0.isEmpty }
        )

        var cards: [AttentionCard] = []
        for tx in recent where isDebit(tx) {
            let iban   = tx.creditor?.iban ?? ""
            guard !iban.isEmpty, !knownIBANs.contains(iban) else { continue }
            let name   = canonicalMerchant(tx)
            let amount = abs(txAmount(tx))
            cards.append(AttentionCard(
                type: .newDirectDebit,
                priority: 2,
                title: "Neue Lastschrift: \(name)",
                body: "Diese IBAN hat bisher noch keine Lastschrift eingezogen.",
                detail: formatAmount(amount) + " · \(tx.bookingDate ?? "")",
                relatedTxId: TransactionRecord.fingerprint(for: tx),
                snoozeKey: "new-debit:\(iban)",
                merchants: [name]
            ))
        }
        return Array(cards.prefix(2))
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
        return Array(cards.prefix(2))
    }

    /// G: Kategorie-Spike (aktueller Monat vs. Vormonatsdurchschnitt)
    private static func detectCategorySpike(
        recent: [TransactionsResponse.Transaction],
        history: [TransactionsResponse.Transaction]
    ) -> [AttentionCard] {
        let cal = Calendar.current
        let now = Date()
        let currentMonth = cal.dateComponents([.year, .month], from: now)

        // Aktuelle Monatssummen je effektiver Kategorie
        let thisMonthTxs = recent.filter {
            guard let d = txDateOpt($0) else { return false }
            return cal.dateComponents([.year, .month], from: d) == currentMonth
        }

        var currentTotals: [String: Double] = [:]
        for tx in thisMonthTxs {
            let cat = effectiveCategory(tx)
            currentTotals[cat, default: 0] += abs(txAmount(tx))
        }

        // Vergangene Monate: Durchschnitt je Kategorie
        var monthlyTotals: [String: [Double]] = [:]
        let pastTxs = history.filter {
            guard let d = txDateOpt($0) else { return false }
            return cal.dateComponents([.year, .month], from: d) != currentMonth
        }
        let byMonth = Dictionary(grouping: pastTxs, by: {
            cal.dateComponents([.year, .month], from: txDate($0))
        })
        for (_, txs) in byMonth {
            var monthSums: [String: Double] = [:]
            for tx in txs { monthSums[effectiveCategory(tx), default: 0] += abs(txAmount(tx)) }
            for (cat, sum) in monthSums { monthlyTotals[cat, default: []].append(sum) }
        }

        var cards: [(card: AttentionCard, ratio: Double)] = []
        for (cat, currentTotal) in currentTotals where currentTotal > 20 {
            guard let pastAmounts = monthlyTotals[cat], pastAmounts.count >= 2 else { continue }
            let avg = pastAmounts.reduce(0, +) / Double(pastAmounts.count)
            guard avg > 20, currentTotal > avg * 1.6 else { continue }
            let ratio = currentTotal / avg
            let factor = Int((ratio * 10).rounded()) // z.B. 17 → "1,7×"
            let card = AttentionCard(
                type: .categorySpike,
                priority: 3,
                title: "\(cat) diesen Monat deutlich höher",
                body: "Du hast bisher \(formatAmount(currentTotal)) ausgegeben – etwa \(factor / 10),\(factor % 10)× mehr als üblich.",
                detail: "Ø \(formatAmount(avg)) / Monat",
                relatedTxId: nil,
                snoozeKey: "cat-spike:\(cat)"
            )
            cards.append((card, ratio))
        }
        // Stärkster Spike zuerst
        return cards.sorted { $0.ratio > $1.ratio }.prefix(1).map(\.card)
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

    private static func effectiveCategory(_ tx: TransactionsResponse.Transaction) -> String {
        let cat = FixedCostsAnalyzer.categoryForMerchant(canonicalMerchant(tx))
        return cat == .other ? "Sonstiges" : cat.rawValue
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
