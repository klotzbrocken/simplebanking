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
    private static func artSchluessel(_ slotId: String) -> String { "simplebanking.saldoart.\(slotId)" }

    /// Merkt sich zum letzten Abruf, wie viele Cent zwischen dem gebuchten und dem gezeigten Stand liegen, und ob der
    /// gezeigte der verfügbare ist (1), bei dem die Bank auch zum Dispo schweigt (2).
    static func merkeLuecke(_ antwort: BalancesResponse, slotId: String) {
        let cent = antwort.gebucht.flatMap { g in antwort.booked.map { Glatt.cents(AmountParser.parse(g.amount)) - Glatt.cents(AmountParser.parse($0.amount)) } }
        UserDefaults.standard.set(cent, forKey: lueckeSchluessel(slotId))
        let art = antwort.booked?.balanceType != "Available" ? 0 : antwort.booked?.creditLimitIncluded == nil ? 2 : 1
        UserDefaults.standard.set(art, forKey: artSchluessel(slotId))
    }

    /// Verschweigt die Bank, ob Vorgemerktes oder ein Dispo im Stand steckt? Dann verbietet sich ein „Reicht“.
    /// Dieselbe Regel wie auf dem iPhone (`Ausblick.unsicher`).
    static func unklar(_ buchungen: [TransactionsResponse.Transaction], slotId: String, stand: Date = Date()) -> Bool {
        let art = UserDefaults.standard.integer(forKey: artSchluessel(slotId)), luecke = luecke(slotId: slotId)
        if art == 0 || luecke == 0 || enthalten(buchungen, luecke: luecke, stand: stand) { return false }
        return art == 2 || buchungen.contains { $0.istVorgemerkt && $0.parsedAmount < 0 && gehtBaldAb($0, stand: stand) }
    }

    /// Im Stand steckt ein Dispo, dessen Höhe niemand kennt.
    static func dispoOffen(_ cfg: BankSlotSettings, slotId: String) -> Bool {
        cfg.dispoLimit == 0 && (cfg.creditLimitIncluded || UserDefaults.standard.bool(forKey: "simplebanking.bankReportsCreditLimitIncluded.\(slotId)"))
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
        termin(t) <= tag(Calendar.current.banktag(nach: stand))
    }

    static func faellig(_ t: TransactionsResponse.Transaction) -> Date? { AbosForecast.parseDate(termin(t)) }

    private static func termin(_ t: TransactionsResponse.Transaction) -> String {
        [t.valueDate, t.bookingDate].compactMap { $0.map { String($0.prefix(10)) } }.max() ?? ""
    }

    /// Als „yyyy-MM-dd" in der Zeitzone des Macs, so wie die Bank die Tage schickt. Zeichenketten vergleichen reicht dann.
    private static func tag(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
