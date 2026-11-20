import Foundation
@testable import simplebanking

/// Die älteren Tests für „Fixkosten offen" sind mit `RecurringPayment` geschrieben, aus
/// der Zeit, als ein zweiter Erkenner die Zahl lieferte. Seit 2.3.1 rechnet
/// `LeftToPayCalculator.offen` mit der gemeinsamen Liste (`Verpflichtungen`). Dieser
/// Adapter schickt die alten Fälle durch die neue Rechnung, damit ihre Regeln weiter am
/// Code geprüft werden, der tatsächlich läuft.
enum OffenAdapter {

    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Konfidenz ab 0,6 hieß „zählt"; in der Liste heißt das „bestätigt".
    static func kandidat(_ p: RecurringPayment) -> SubscriptionCandidate {
        SubscriptionCandidate(id: p.groupKey, displayName: p.merchant, averageAmount: p.averageAmount,
                              lastAmount: p.averageAmount, lastDate: iso.date(from: p.lastDate) ?? .distantPast,
                              cadence: p.frequency, occurrences: p.occurrences,
                              confidence: p.confidence >= 0.6 ? 12 : 8,
                              hasCancellationLink: false, cancellationEntry: nil, category: p.category,
                              matchedTransactions: [])
    }

    static func countedPayments(payments: [RecurringPayment], cycleStart: Date, cycleEnd: Date) -> [RecurringPayment] {
        let offen = LeftToPayCalculator.offen(kandidaten: payments.map(kandidat),
                                              zuordnung: RecurringAssignments.decode(""),
                                              cycleStart: cycleStart, cycleEnd: cycleEnd)
        let ids = Set(offen.posten.map(\.id))
        return payments.filter { ids.contains($0.groupKey) }
    }

    static func compute(payments: [RecurringPayment], salaryDay: Int,
                        toleranceBefore: Int = 0, toleranceAfter: Int = 0, today: Date = Date()) -> Double {
        let start = LeftToPayCalculator.cycleStart(salaryDay: salaryDay, toleranceBefore: toleranceBefore, today: today)
        let ende = LeftToPayCalculator.cycleEnd(salaryDay: salaryDay, toleranceBefore: toleranceBefore,
                                                toleranceAfter: toleranceAfter, today: today)
        return countedPayments(payments: payments, cycleStart: start, cycleEnd: ende)
            .reduce(0) { $0 + $1.averageAmount }
    }
}
