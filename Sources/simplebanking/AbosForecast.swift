import Foundation

/// A single subscription charge on the calendar — either an actual past booking (`isForecast == false`)
/// or a projected future one (`isForecast == true`).
struct UpcomingCharge: Equatable, Identifiable {
    var id: String { "\(groupKey)|\(AbosForecast.dayKey(date))|\(isForecast)" }
    let date: Date
    let merchant: String
    let amount: Double          // signed; negative = expense
    let frequency: PaymentFrequency
    let groupKey: String
    var isForecast: Bool = true
}

/// Projects the rows of „Abos & Verträge" (`Verpflichtungen`, mapped to `RecurringPayment`) forward in time so the
/// subscription calendar can show what's *coming*. Pure / deterministic — all reference dates are
/// passed in explicitly (no `Date()` inside) so it is fully testable.
///
/// Source is auto-detection only: subscriptions billed quarterly/yearly that fall outside the
/// visible transaction window simply won't be projected (manual marking is intentionally out of
/// scope for now). `.irregular` payments are never projected.
enum AbosForecast {

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        return c
    }()

    private static let dateParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Month delta between consecutive charges; `nil` for `.irregular` (not projectable).
    /// Negative means days: -7 is weekly (`Faelligkeit`).
    static func monthStep(_ frequency: PaymentFrequency) -> Int? {
        switch frequency {
        case .weekly:     return -7
        case .biweekly:   return -14
        case .monthly:    return 1
        case .bimonthly:  return 2
        case .quarterly:  return 3
        case .halfYearly: return 6
        case .yearly:     return 12
        case .irregular:  return nil
        }
    }

    /// Parse a `RecurringPayment.lastDate` ("yyyy-MM-dd") into a start-of-day `Date`.
    static func parseDate(_ s: String) -> Date? {
        dateParser.date(from: s).map { calendar.startOfDay(for: $0) }
    }

    static func dayKey(_ date: Date) -> String {
        dateParser.string(from: date)
    }

    /// First projected occurrence strictly after `after`, anchored on `lastDate` and stepped by
    /// the frequency. Returns `nil` for irregular/unparseable input.
    ///
    /// Jeder Termin wird von `lastDate` aus gezählt, nicht vom vorigen: Sonst bleibt ein
    /// Vertrag vom 31. nach dem Februar für immer am 28. (bis 2.5.1).
    static func nextPaymentDate(after: Date, lastDate: String, frequency: PaymentFrequency,
                                stichtag: Int? = nil) -> Date? {
        guard let step = monthStep(frequency), let anchor = parseDate(lastDate) else { return nil }
        let afterDay = calendar.startOfDay(for: after)
        let tag = stichtag ?? calendar.component(.day, from: anchor)
        var d = anchor
        var n = 0
        while d <= afterDay {
            n += 1
            d = step < 0 ? calendar.termin(tag, takt: step, mal: n, nach: anchor)
                         : calendar.folgetermin(tag, monate: step * n, nach: anchor)
        }
        return d
    }

    /// All expected charges in `(from, until]` for the given recurring payments.
    /// Sorted ascending by date. Payments below `minConfidence` or `.irregular` are skipped
    /// (same 0.6 threshold `LeftToPayCalculator` uses).
    static func project(
        payments: [RecurringPayment],
        from: Date,
        until: Date,
        minConfidence: Double = 0.6
    ) -> [UpcomingCharge] {
        let fromDay = calendar.startOfDay(for: from)
        let untilDay = calendar.startOfDay(for: until)
        guard fromDay <= untilDay else { return [] }

        var charges: [UpcomingCharge] = []
        for p in payments where p.frequency != .irregular && p.confidence >= minConfidence {
            guard let step = monthStep(p.frequency),
                  let erster = nextPaymentDate(after: fromDay, lastDate: p.lastDate, frequency: p.frequency,
                                               stichtag: p.stichtag),
                  let ende = calendar.date(byAdding: .day, value: 1, to: untilDay)
            else { continue }
            let tag = p.stichtag ?? parseDate(p.lastDate).map { calendar.component(.day, from: $0) } ?? 1
            for d in Faelligkeit.alle(ab: erster, tag: tag, monate: step, vor: ende, calendar) {
                charges.append(UpcomingCharge(
                    date: d,
                    merchant: p.merchant,
                    amount: -abs(p.averageAmount),
                    frequency: p.frequency,
                    groupKey: p.groupKey
                ))
            }
        }
        return charges.sorted { $0.date < $1.date }
    }

    /// Whole days from `from` to `to` (start-of-day granularity). May be negative.
    static func daysUntil(from: Date, to: Date) -> Int {
        let a = calendar.startOfDay(for: from)
        let b = calendar.startOfDay(for: to)
        return calendar.dateComponents([.day], from: a, to: b).day ?? 0
    }
}
