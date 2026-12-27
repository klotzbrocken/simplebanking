import Foundation

struct MonthlyReportBuilder {

    /// Summen nach `EinAusDaten.zaehlt`, Fixkosten nach `Verpflichtungen`: dieselben Zahlen wie in Balancebar, Kalender
    /// und „Abos & Verträge".
    ///
    /// - Parameters:
    ///   - ohneUmbuchungen: Bei „Alle Konten" stünde ein Übertrag zwischen eigenen Konten einmal als Ausgabe und einmal
    ///     als Einnahme da. Beim einzelnen Konto zählt er.
    ///   - heute: Ein laufender Monat wird nur mit denselben Tagen des Vormonats verglichen.
    func build(
        slot: BankSlot,
        month: ReportMonth,
        transactions: [TransactionsResponse.Transaction],
        previousMonth: [TransactionsResponse.Transaction],
        allTransactions: [TransactionsResponse.Transaction],
        ohneUmbuchungen: Bool = false,
        heute: Date = Date()
    ) -> MonthlyReport {
        // Die Verträge, wie sie am Monatsende liefen: Was danach endete, gehörte noch dazu.
        let zuordnung = RecurringAssignments.current()
        let posten = Verpflichtungen.jeKonto(allTransactions, zuordnung: zuordnung, jetzt: min(heute, month.ende)).flatMap { $0 }
        let sparen = EinAusDaten.sparKennungen(liste: posten, zuordnung: zuordnung)
        func zaehlt(_ tx: TransactionsResponse.Transaction) -> Bool {
            EinAusDaten.zaehlt(tx, sparKennungen: sparen, ohneUmbuchungen: ohneUmbuchungen)
        }
        let monat    = transactions.filter(zaehlt)
        // Was nicht zählt, ist ein Übertrag zwischen eigenen Konten oder gespart.
        let uebertraege = ohneUmbuchungen ? transactions.filter(TransactionCategorizer.istInterneUmbuchung).count : 0
        let gespart  = transactions.filter { !zaehlt($0) && !(ohneUmbuchungen && TransactionCategorizer.istInterneUmbuchung($0)) }
            .reduce(Decimal(0)) { $0 - amount($1) }
        let vormonat = deduplicateBoundaryTxs(current: monat, previous: previousMonth.filter(zaehlt))
        let bisTag   = laufenderTag(month, heute: heute)
        let gleicheTage = bisTag.map { t in vormonat.filter { dayOfMonth($0) <= t } } ?? vormonat
        let summary  = buildSummary(txs: monat, anzahl: transactions.count)
        let prevSum  = buildSummary(txs: gleicheTage, anzahl: gleicheTage.count)
        let cats     = buildCategories(txs: monat, prevTxs: gleicheTage)
        let fixkosten = buildRecurring(posten.filter { Verpflichtungen.istFixkosten($0, zuordnung: zuordnung) }, current: monat)

        return MonthlyReport(
            header:          buildHeader(slot: slot, month: month),
            summary:         summary,
            narrative:       buildNarrative(summary: summary, categories: cats, prevSummary: prevSum,
                                            laeuftNoch: bisTag != nil, uebertraege: uebertraege, gespart: gespart,
                                            vorgemerkt: vorgemerkt(allTransactions, in: month)),
            cashflow:        buildCashflow(summary: summary),
            insights:        buildInsights(txs: monat, summary: summary, categories: cats, recurring: fixkosten),
            categories:      cats,
            recurring:       fixkosten,
            highlights:      buildHighlights(txs: monat),
            allTransactions: transactions.sorted { ($0.bookingDate ?? $0.valueDate ?? "") < ($1.bookingDate ?? $1.valueDate ?? "") }
        )
    }

    /// Der heutige Tag, solange der Monat läuft. Ab seinem letzten Tag `nil`: Dann zählt der ganze Vormonat.
    private func laufenderTag(_ month: ReportMonth, heute: Date) -> Int? {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: heute)
        guard c.year == month.year, c.month == month.month, let tag = c.day,
              tag < Calendar.current.range(of: .day, in: .month, for: heute)?.count ?? 31 else { return nil }
        return tag
    }

    // MARK: - Header

    private func buildHeader(slot: BankSlot, month: ReportMonth) -> ReportHeaderData {
        ReportHeaderData(
            monthTitle:  month.longLabel,
            accountName: slot.nickname ?? slot.displayName,
            bankName:    slot.displayName,
            maskedIBAN:  maskIBAN(slot.iban)
        )
    }

    private func maskIBAN(_ raw: String) -> String {
        let clean = raw.replacingOccurrences(of: " ", with: "")
        guard clean.count >= 8 else { return raw }
        let prefix = String(clean.prefix(4))
        let suffix = String(clean.suffix(4))
        let mid = String(repeating: "•", count: 4) + " " +
                  String(repeating: "•", count: 4) + " " +
                  String(repeating: "•", count: 4)
        return prefix + " " + mid + " " + suffix
    }

    // MARK: - Summary

    private func buildSummary(txs: [TransactionsResponse.Transaction], anzahl: Int) -> ReportSummaryData {
        var income:  Decimal = 0
        var expense: Decimal = 0
        for tx in txs {
            let val = Decimal(tx.parsedAmount)
            if val > 0 { income  += val }
            else       { expense += val }
        }
        return ReportSummaryData(
            incomeTotal:      income,
            expenseTotal:     expense,
            netTotal:         income + expense,
            transactionCount: anzahl
        )
    }

    // MARK: - Narrative

    private func buildNarrative(
        summary: ReportSummaryData,
        categories: [CategoryRow],
        prevSummary: ReportSummaryData,
        laeuftNoch: Bool,
        uebertraege: Int,
        gespart: Decimal,
        vorgemerkt: Int
    ) -> NarrativeData {
        var lines: [String] = []
        let fmt = currencyFormatter()

        let incStr  = fmt.string(from: summary.incomeTotal as NSDecimalNumber) ?? "\(summary.incomeTotal)"
        let expStr  = fmt.string(from: abs(summary.expenseTotal) as NSDecimalNumber) ?? "\(summary.expenseTotal)"
        let netStr  = fmt.string(from: abs(summary.netTotal) as NSDecimalNumber) ?? "\(summary.netTotal)"

        lines.append("Du hast \(incStr) eingenommen und \(expStr) ausgegeben.")

        if summary.netTotal >= 0 {
            lines.append("Das ergibt ein Plus von \(netStr) für diesen Monat.")
        } else {
            lines.append("Das ergibt ein Minus von \(netStr) für diesen Monat.")
        }

        // Delta vs previous month
        if let delta = veraenderung(abs(summary.expenseTotal), gegen: abs(prevSummary.expenseTotal)), abs(delta) >= 5 {
            let dir = delta > 0 ? "höher" : "niedriger"
            let bezug = laeuftNoch ? "im Vormonat bis zum gleichen Tag" : "im Vormonat"
            lines.append("Die Gesamtausgaben lagen \(abs(delta))% \(dir) als \(bezug).")
        }

        // Dominant category
        if let top = categories.first, top.share > 0.25 {
            let pct = Int((top.share * 100).rounded())
            lines.append("\(top.category) war mit \(pct)% deine größte Ausgabenkategorie.")
        }

        if uebertraege > 0 {
            lines.append(uebertraege == 1 ? "1 Übertrag zwischen eigenen Konten ist nicht mitgezählt."
                                          : "\(uebertraege) Überträge zwischen eigenen Konten sind nicht mitgezählt.")
        }
        if gespart > 0, let betrag = fmt.string(from: gespart as NSDecimalNumber) {
            lines.append("Gespart hast du \(betrag). Das zählt nicht als Ausgabe.")
        }
        if vorgemerkt > 0 {
            lines.append(vorgemerkt == 1 ? "1 vorgemerkte Buchung ist noch nicht dabei."
                                         : "\(vorgemerkt) vorgemerkte Buchungen sind noch nicht dabei.")
        }

        return NarrativeData(lines: lines)
    }

    // MARK: - Cashflow

    private func buildCashflow(summary: ReportSummaryData) -> CashflowData {
        CashflowData(
            incomeTotal:     summary.incomeTotal,
            expenseTotalAbs: abs(summary.expenseTotal),
            netTotal:        summary.netTotal
        )
    }

    // MARK: - Insights

    private func buildInsights(
        txs: [TransactionsResponse.Transaction],
        summary: ReportSummaryData,
        categories: [CategoryRow],
        recurring: [RecurringRow]
    ) -> [InsightItem] {
        var items: [InsightItem] = []
        let fmt = currencyFormatter()

        // 1. Largest income
        if let top = txs.max(by: { amount($0) < amount($1) }), amount(top) > 0 {
            let name = partyName(top)
            let val  = fmt.string(from: amount(top) as NSDecimalNumber) ?? ""
            items.append(InsightItem(kind: .largestIncome,
                text: "Größte Einnahme: \(val) von \(name).",
                priority: 1))
        }

        // 2. Largest expense
        if let bot = txs.min(by: { amount($0) < amount($1) }), amount(bot) < 0 {
            let name = partyName(bot)
            let val  = fmt.string(from: abs(amount(bot)) as NSDecimalNumber) ?? ""
            items.append(InsightItem(kind: .largestExpense,
                text: "Größte Ausgabe: \(val) bei \(name).",
                priority: 2))
        }

        // 3. Net summary
        if summary.netTotal >= 0 {
            let val = fmt.string(from: summary.netTotal as NSDecimalNumber) ?? ""
            items.append(InsightItem(kind: .netSummary,
                text: "Du hast diesen Monat \(val) mehr eingenommen als ausgegeben.",
                priority: 3))
        } else {
            let val = fmt.string(from: abs(summary.netTotal) as NSDecimalNumber) ?? ""
            items.append(InsightItem(kind: .netSummary,
                text: "Diesen Monat hast du \(val) mehr ausgegeben als eingenommen.",
                priority: 3))
        }

        // 4. Dominant category
        if let top = categories.first, top.share > 0.20 {
            let pct = Int((top.share * 100).rounded())
            items.append(InsightItem(kind: .dominantCategory,
                text: "\(top.category) war mit \(pct)% deine größte Ausgabenkategorie.",
                priority: 4))
        }

        // 5. Fixed costs share
        if !recurring.isEmpty {
            let fixTotal = recurring.reduce(Decimal(0)) { $0 + $1.amount }
            let expTotal = abs(summary.expenseTotal)
            if expTotal > 0 {
                let share = Double(truncating: (fixTotal / expTotal * 100) as NSDecimalNumber).rounded()
                let fixStr = fmt.string(from: fixTotal as NSDecimalNumber) ?? ""
                items.append(InsightItem(kind: .fixedCostsShare,
                    text: "Fixkosten in diesem Monat: \(fixStr), das sind \(Int(share))% deiner Ausgaben.",
                    priority: 5))
            }
        }

        return Array(items.sorted { $0.priority < $1.priority }.prefix(5))
    }

    // MARK: - Categories

    private func buildCategories(
        txs: [TransactionsResponse.Transaction],
        prevTxs: [TransactionsResponse.Transaction]
    ) -> [CategoryRow] {
        let expenses     = txs.filter    { amount($0) < 0 }
        let prevExpenses = prevTxs.filter { amount($0) < 0 }

        var sums:     [String: Decimal] = [:]
        var prevSums: [String: Decimal] = [:]

        for tx in expenses {
            let cat = TransactionCategorizer.category(for: tx).displayName
            sums[cat, default: 0] += amount(tx)
        }
        for tx in prevExpenses {
            let cat = TransactionCategorizer.category(for: tx).displayName
            prevSums[cat, default: 0] += amount(tx)
        }

        let total = sums.values.reduce(Decimal(0), +)

        return sums
            .sorted { $0.value < $1.value }  // most negative first
            .prefix(8)
            .map { (cat, val) in
                let absVal  = abs(val)
                let share   = total != 0 ? Double(truncating: (absVal / abs(total)) as NSDecimalNumber) : 0
                return CategoryRow(
                    category: cat,
                    amount:   absVal,
                    share:    share,
                    veraenderung: prevSums[cat].flatMap { veraenderung(absVal, gegen: abs($0)) }
                )
            }
    }

    /// Überall im Bericht gemessen am Vormonat. Die Tabelle maß am laufenden Monat und machte aus 50 % mehr ein „↑33%“.
    private func veraenderung(_ neu: Decimal, gegen alt: Decimal) -> Int? {
        alt > 0 ? Int(Double(truncating: ((neu - alt) / alt * 100) as NSDecimalNumber).rounded()) : nil
    }

    // MARK: - Boundary deduplication

    /// Removes transactions from `previous` that are cross-month duplicates of transactions
    /// in `current`. A duplicate is defined as: same normalized merchant name + same absolute
    /// amount (±0.01 €), where the previous-month tx falls in the last 6 days of its month
    /// (day ≥ 25) and the current-month tx falls in the first 5 days (day ≤ 5).
    private func deduplicateBoundaryTxs(
        current: [TransactionsResponse.Transaction],
        previous: [TransactionsResponse.Transaction]
    ) -> [TransactionsResponse.Transaction] {
        let currBoundary = current.filter  { dayOfMonth($0) <= 5 }
        let prevBoundary = previous.filter { dayOfMonth($0) >= 25 }
        guard !currBoundary.isEmpty, !prevBoundary.isEmpty else { return previous }

        var duplicateKeys: Set<String> = []
        for currTx in currBoundary {
            let currName = normalizedMerchant(currTx)
            let currAmt  = abs(amount(currTx))
            for prevTx in prevBoundary {
                guard normalizedMerchant(prevTx) == currName else { continue }
                guard abs(abs(amount(prevTx)) - currAmt) <= Decimal(string: "0.01")! else { continue }
                duplicateKeys.insert(txKey(prevTx))
            }
        }
        guard !duplicateKeys.isEmpty else { return previous }
        return previous.filter { !duplicateKeys.contains(txKey($0)) }
    }

    private func dayOfMonth(_ tx: TransactionsResponse.Transaction) -> Int {
        let dateStr = tx.bookingDate ?? tx.valueDate ?? ""
        guard dateStr.count >= 10 else { return 0 }
        let parts = dateStr.prefix(10).split(separator: "-")
        guard parts.count == 3, let d = Int(parts[2]) else { return 0 }
        return d
    }

    private func normalizedMerchant(_ tx: TransactionsResponse.Transaction) -> String {
        partyName(tx).lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "  ", with: " ")
    }

    private func txKey(_ tx: TransactionsResponse.Transaction) -> String {
        let date = tx.bookingDate ?? tx.valueDate ?? ""
        let name = partyName(tx)
        let amt  = tx.amount?.amount ?? ""
        return "\(date)|\(name)|\(amt)"
    }

    // MARK: - Recurring

    /// Was jeder Vertrag in diesem Monat wirklich gekostet hat.
    private func buildRecurring(_ posten: [SubscriptionCandidate], current: [TransactionsResponse.Transaction]) -> [RecurringRow] {
        let monat = Set(current.map { MMIViewModel.savingsKey(for: $0) })
        return posten.compactMap { k in
            let summe = k.matchedTransactions.filter { amount($0) < 0 && monat.contains(MMIViewModel.savingsKey(for: $0)) }
                .reduce(Decimal(0)) { $0 - amount($1) }
            return summe > 0 ? RecurringRow(merchant: k.displayName, amount: summe, category: k.category.rawValue) : nil
        }
        .sorted { $0.amount > $1.amount }
    }

    /// Der Bericht zählt nur Gebuchtes. Balancebar und Kalender zählen Vorgemerktes schon mit.
    private func vorgemerkt(_ txs: [TransactionsResponse.Transaction], in month: ReportMonth) -> Int {
        txs.filter { $0.istVorgemerkt && ($0.bookingDate ?? $0.valueDate ?? "").hasPrefix(month.id) }.count
    }

    // MARK: - Highlights

    private func buildHighlights(txs: [TransactionsResponse.Transaction]) -> [TransactionHighlight] {
        var selected: [TransactionsResponse.Transaction] = []
        var usedIds: Set<String> = []

        func add(_ tx: TransactionsResponse.Transaction, label: String? = nil) {
            let key = tx.endToEndId ?? tx.bookingDate ?? partyName(tx)
            guard !usedIds.contains(key) else { return }
            usedIds.insert(key)
            selected.append(tx)
        }

        let expenses = txs.filter { amount($0) < 0 }.sorted { amount($0) < amount($1) }
        let incomes  = txs.filter { amount($0) > 0 }.sorted { amount($0) > amount($1) }

        // Top 3 expenses
        expenses.prefix(3).forEach { add($0) }
        // Top 2 incomes
        incomes.prefix(2).forEach { add($0) }
        // Refunds
        txs.filter { isRefund($0) }.prefix(2).forEach { add($0) }
        // Fill remaining slots (up to 12) with next biggest expenses
        expenses.dropFirst(3).forEach { if selected.count < 12 { add($0) } }

        let fmt = currencyFormatter()
        return selected
            .sorted { ($0.bookingDate ?? $0.valueDate ?? "") < ($1.bookingDate ?? $1.valueDate ?? "") }
            .map { tx in
                let val = amount(tx)
                let absVal = abs(val)
                let dir: TransactionDirection = val >= 0 ? .income : .expense
                let dateStr = formatHighlightDate(tx.bookingDate ?? tx.valueDate ?? "")
                let sub = subtitleFor(tx)
                return TransactionHighlight(
                    date:      dateStr,
                    title:     partyName(tx),
                    subtitle:  sub,
                    amount:    absVal,
                    direction: dir
                )
            }
    }

    // MARK: - Helpers

    private func amount(_ tx: TransactionsResponse.Transaction) -> Decimal {
        Decimal(tx.parsedAmount)
    }

    /// Derselbe Name wie in der Umsatzliste. Vorher stand hier eine eigene
    /// `creditor ?? debtor`-Kette, die das Vorzeichen nicht kannte — bei Banken, die
    /// den Kontoinhaber als Gegenseite eintragen (easybank bei Kartenzahlungen), stand
    /// im Report der Name des Lesers statt des Händlers.
    private func partyName(_ tx: TransactionsResponse.Transaction) -> String {
        let aufgeloest = MerchantResolver.resolve(transaction: tx).effectiveMerchant
        if !aufgeloest.isEmpty, aufgeloest != MerchantResolver.unknownMerchant { return aufgeloest }
        return tx.remittanceInformation?.first ?? "Unbekannt"
    }

    private func isRefund(_ tx: TransactionsResponse.Transaction) -> Bool {
        let refs = [tx.remittanceInformation?.joined(separator: " "),
                    tx.additionalInformation,
                    tx.purposeCode].compactMap { $0 }.joined(separator: " ").uppercased()
        return refs.contains("RETOURE") || refs.contains("ERSTATTUNG") || refs.contains("REFUND")
    }

    private func subtitleFor(_ tx: TransactionsResponse.Transaction) -> String? {
        if isRefund(tx) { return "Rückerstattung" }
        return tx.remittanceInformation?.first.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func formatHighlightDate(_ iso: String) -> String {
        guard iso.count >= 10 else { return iso }
        let parts = iso.prefix(10).split(separator: "-")
        guard parts.count == 3, let d = Int(parts[2]), let m = Int(parts[1]) else { return iso }
        let months = ["", "Jan", "Feb", "Mär", "Apr", "Mai", "Jun",
                      "Jul", "Aug", "Sep", "Okt", "Nov", "Dez"]
        let mon = m < months.count ? months[m] : "\(m)"
        return String(format: "%02d. %@", d, mon)
    }

    private func currencyFormatter() -> NumberFormatter {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.numberStyle = .currency
        f.currencyCode = "EUR"
        f.maximumFractionDigits = 2
        return f
    }
}
