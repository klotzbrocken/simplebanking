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
        pendingTx: [TransactionsResponse.Transaction],
        enthalten: Bool = false
    ) -> Double {
        adjustedBooked + pendingDebitSum(pendingTx, enthalten: enthalten)
    }

    // MARK: - Schon abgezogen?

    /// Steckt das Vorgemerkte schon im gezeigten Stand? Das ist belegt, wenn die Bank den gebuchten Stand daneben nennt
    /// und beide auf den Cent um das Vorgemerkte auseinanderliegen. Manche Banken rechnen auch vorgemerkte Eingänge
    /// schon ein. Alles andere beweist nichts, dann wird vorsichtshalber abgezogen. Dieselbe Regel wie auf dem iPhone.
    static func enthalten(_ buchungen: [TransactionsResponse.Transaction], luecke: Int?, stand: Date = Date()) -> Bool {
        guard let luecke, luecke != 0 else { return false }
        func summe(_ t: [TransactionsResponse.Transaction]) -> Int { t.reduce(0) { $0 + Glatt.cents($1.parsedAmount) } }
        let vorgemerkt = buchungen.filter(\.istVorgemerkt)
        let ab = summe(vorgemerkt.filter { $0.parsedAmount < 0 && gehtBaldAb($0, stand: stand) })
        return luecke == -ab || luecke == -(ab + summe(vorgemerkt.filter { $0.parsedAmount > 0 }))
    }

    static func enthalten(_ buchungen: [TransactionsResponse.Transaction], slotId: String?) -> Bool {
        slotId.map { enthalten(buchungen, luecke: luecke(slotId: $0)) } ?? false
    }

    private static func lueckeSchluessel(_ slotId: String) -> String { "simplebanking.saldoLuecke.\(slotId)" }

    /// Merkt sich zum letzten Abruf, wie viele Cent zwischen dem gebuchten und dem gezeigten Stand liegen.
    static func merkeLuecke(_ antwort: BalancesResponse, slotId: String) {
        let cent = antwort.gebucht.flatMap { g in antwort.booked.map { Glatt.cents(AmountParser.parse(g.amount)) - Glatt.cents(AmountParser.parse($0.amount)) } }
        UserDefaults.standard.set(cent, forKey: lueckeSchluessel(slotId))
    }

    static func luecke(slotId: String) -> Int? {
        UserDefaults.standard.object(forKey: lueckeSchluessel(slotId)) as? Int
    }

    /// Σ of all pending debit amounts (negative). `0` when there are none — callers use this to
    /// decide whether to show the "Verfügbar" sub-line at all (only when the delta ≠ 0).
    ///
    /// Eine Terminüberweisung meldet die ING schon Wochen vorher als Vormerkung. Bis zum nächsten Banktag vor
    /// ihrer Fälligkeit ist das Geld noch da; sie zählt erst, wenn sie vor `ende` fällig ist. Wie auf dem iPhone.
    ///
    /// `enthalten`: Was bald abgeht, hat die Bank vom gezeigten Stand schon abgezogen.
    static func pendingDebitSum(_ pendingTx: [TransactionsResponse.Transaction],
                                stand: Date = Date(), bis ende: Date? = nil, enthalten: Bool = false) -> Double {
        pendingTx
            .filter { $0.istVorgemerkt && $0.parsedAmount < 0 }
            .filter { t in gehtBaldAb(t, stand: stand) ? !enthalten : ende.map { termin(t) < tag($0) } ?? false }
            .reduce(0.0) { $0 + $1.parsedAmount }
    }

    /// Geht sie bis zum nächsten Banktag ab?
    static func gehtBaldAb(_ t: TransactionsResponse.Transaction, stand: Date) -> Bool {
        termin(t) < tag(banktag(nach: stand, plus: 1))
    }

    private static func termin(_ t: TransactionsResponse.Transaction) -> String {
        [t.valueDate, t.bookingDate].compactMap { $0.map { String($0.prefix(10)) } }.max() ?? ""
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
