import Foundation

/// Computes the "available" balance — the booked balance reduced by money that is
/// already on its way out (pending debits) but not yet booked.
///
/// Answers the user question "how much can I still spend?" and protects against an
/// unintended Dispo jump (overdraft) or a declined card at the till.
///
/// Pending **credits** are deliberately *not* counted: like the bank's own logic, an
/// incoming-but-not-yet-booked amount is not guaranteed and must not inflate the figure.
/// This is stricter than YAXI's `expected` field (which nets debits *and* credits) — so we
/// compute it ourselves from booked + pending debits rather than passing `expected` through.
///
/// `adjustedBooked` is expected to already be Dispo-adjusted (i.e. the output of
/// `BalanceAdjustment.computeAdjustedBalance`) so the available figure stays consistent with
/// the main displayed balance.
enum AvailableBalance {

    /// `adjustedBooked` + Σ(pending debits). Pending debits are negative, so the result is
    /// ≤ `adjustedBooked`. Returns `adjustedBooked` unchanged when there are no pending debits.
    static func compute(
        adjustedBooked: Double,
        pendingTx: [TransactionsResponse.Transaction]
    ) -> Double {
        adjustedBooked + pendingDebitSum(pendingTx)
    }

    /// Σ of all pending debit amounts (negative). `0` when there are none — callers use this to
    /// decide whether to show the "Verfügbar" sub-line at all (only when the delta ≠ 0).
    ///
    /// Eine Terminüberweisung meldet die ING schon Wochen vorher als Vormerkung. Bis zum nächsten Banktag vor
    /// ihrer Fälligkeit ist das Geld noch da; sie zählt erst, wenn sie vor `ende` fällig ist. Wie auf dem iPhone.
    static func pendingDebitSum(_ pendingTx: [TransactionsResponse.Transaction],
                                stand: Date = Date(), bis ende: Date? = nil) -> Double {
        let abDann = tag(Self.banktag(nach: stand, plus: 1))
        let grenze = ende.map(tag) ?? abDann
        return pendingTx
            .filter { $0.status == "pending" && $0.parsedAmount < 0 }
            .filter { t in
                let termin = [t.valueDate, t.bookingDate].compactMap { $0.map { String($0.prefix(10)) } }.max() ?? ""
                return termin < abDann || termin < grenze
            }
            .reduce(0.0) { $0 + $1.parsedAmount }
    }

    /// Der Tag nach dem nächsten Banktag, `plus` Tage darüber hinaus.
    /// shortcut: Karfreitag und Ostermontag fehlen. Dann gilt eine Buchung vom Dienstag danach ein paar Tage als geplant.
    static func banktag(nach d: Date, plus: Int = 0, _ k: Calendar = .current) -> Date {
        func weiter(_ t: Date) -> Date { k.date(byAdding: .day, value: 1, to: k.startOfDay(for: t)) ?? t }
        var t = weiter(d)
        while k.isDateInWeekend(t) || [[1, 1], [5, 1], [12, 25], [12, 26]].contains([k.component(.month, from: t), k.component(.day, from: t)]) {
            t = weiter(t)
        }
        return (0..<plus).reduce(t) { r, _ in weiter(r) }
    }

    /// Als „yyyy-MM-dd" in der Zeitzone des Macs, so wie die Bank die Tage schickt. Zeichenketten vergleichen reicht dann.
    private static func tag(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
