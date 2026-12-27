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
    /// „Sparen" zählt nicht zu den Fixkosten, geht aber vom Konto. Der Kalender nennt es deshalb getrennt.
    var sparen: Bool = false
}

/// Puts the rows of „Abos & Verträge" (`Verpflichtungen`) on the days of the subscription calendar, booked ones and
/// what's *coming*. Contracts billed quarterly/yearly that fall outside the loaded transactions are missing here.
/// `.irregular` payments are never projected.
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

    /// Parse a booking day ("yyyy-MM-dd") into a start-of-day `Date`; `nil` for days that don't exist (30 February).
    /// By hand, because this runs several times for every booking and a `DateFormatter` takes 50 times as long.
    static func parseDate(_ s: String) -> Date? {
        let t = s.split(separator: "-", omittingEmptySubsequences: false)
        guard t.count == 3, let year = Int(t[0]), let month = Int(t[1]), let day = Int(t[2]), (1...12).contains(month),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.day, from: date) == day else { return nil }
        return calendar.startOfDay(for: date)
    }

    static func dayKey(_ date: Date) -> String {
        dateParser.string(from: date)
    }

    /// Every booked and expected charge of the confirmed contracts, from the lists of `Verpflichtungen.jeKonto`, up to
    /// and including the twelfth month after this one. Expected dates are the ones „Fixkosten offen" counts
    /// (`offeneTermine`): an overdue one stands on today, a pending one is expected until the bank has booked it.
    static func charges(_ konten: [[SubscriptionCandidate]], zuordnung: RecurringAssignments, heute: Date = Date()) -> [UpcomingCharge] {
        let bis = calendar.termin(1, monate: 13, nach: heute), tag = calendar.startOfDay(for: heute)
        return konten.flatMap { liste in
            let amWochenende = liste.buchenAmWochenende
            return liste.filter { Verpflichtungen.istBestaetigt($0, zuordnung: zuordnung) }.flatMap { k in
                let sparen = Verpflichtungen.reiter(k, zuordnung: zuordnung) == .sparen
                func charge(_ datum: Date, _ betrag: Double, erwartet: Bool) -> UpcomingCharge {
                    UpcomingCharge(date: datum, merchant: k.displayName, amount: -abs(betrag), frequency: k.cadence,
                                   groupKey: k.id, isForecast: erwartet, sparen: sparen)
                }
                return k.matchedTransactions.filter { $0.parsedAmount < 0 && !$0.istVorgemerkt }.compactMap { t in
                    parseDate(String((t.bookingDate ?? t.valueDate ?? "").prefix(10))).map { charge($0, t.parsedAmount, erwartet: false) }
                } + k.offeneTermine(vor: bis, heute: heute, amWochenende: amWochenende).map { charge(max($0, tag), k.lastAmount, erwartet: true) }
            }
        }
    }
}
