import XCTest
@testable import simplebanking

final class MMIPeriodTests: XCTestCase {

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    // MARK: cutoffDate

    func test_month_cutoff_isOneMonthBack() {
        let now = date(2026, 6, 15)
        let cutoff = MMIPeriod.month.cutoffDate(asOf: now, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.year, .month, .day], from: cutoff),
                       DateComponents(year: 2026, month: 5, day: 15))
    }

    func test_quarter_cutoff_isThreeMonthsBack() {
        let now = date(2026, 6, 15)
        let cutoff = MMIPeriod.quarter.cutoffDate(asOf: now, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.year, .month, .day], from: cutoff),
                       DateComponents(year: 2026, month: 3, day: 15))
    }

    func test_max_cutoff_isStartOfCurrentYear() {
        let now = date(2026, 6, 15)
        let cutoff = MMIPeriod.max.cutoffDate(asOf: now, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.year, .month, .day], from: cutoff),
                       DateComponents(year: 2026, month: 1, day: 1))
    }

    func test_max_cutoff_earlyJanuary_staysInYear() {
        let now = date(2026, 1, 10)
        let cutoff = MMIPeriod.max.cutoffDate(asOf: now, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.year, .month, .day], from: cutoff),
                       DateComponents(year: 2026, month: 1, day: 1))
        XCTAssertTrue(cutoff <= now)
    }

    // MARK: monthsSpan

    func test_monthsSpan() {
        XCTAssertEqual(MMIPeriod.month.monthsSpan(asOf: date(2026, 6, 15), calendar: cal), 1, accuracy: 0.001)
        XCTAssertEqual(MMIPeriod.quarter.monthsSpan(asOf: date(2026, 6, 15), calendar: cal), 3, accuracy: 0.001)
        XCTAssertEqual(MMIPeriod.max.monthsSpan(asOf: date(2026, 6, 15), calendar: cal), 6, accuracy: 0.001)
        XCTAssertEqual(MMIPeriod.max.monthsSpan(asOf: date(2026, 1, 31), calendar: cal), 1, accuracy: 0.001)
        XCTAssertEqual(MMIPeriod.max.monthsSpan(asOf: date(2026, 12, 1), calendar: cal), 12, accuracy: 0.001)
    }

    // MARK: cases / labels

    func test_allCases_andLabels() {
        XCTAssertEqual(MMIPeriod.allCases, [.month, .quarter, .max])
        // „Max" begann am 1. Januar, der Name sagt es jetzt (UX-Audit 30.11.2026).
        XCTAssertEqual(MMIPeriod.max.label, L10n.t("Seit Jahresbeginn", "Year to date"))
    }

    // MARK: bufferMonths uses periodMonths

    func test_bufferMonths_usesPeriodMonths() {
        // 1200 € Ausgaben über 6 Monate = 200 €/Monat; 600 € Saldo → 3 Monate Puffer.
        let c = MMIComponents(income: 2000, expenses: 1200, savings: 0, balance: 600, periodMonths: 6)
        XCTAssertEqual(c.bufferMonths, 3, accuracy: 0.001)
    }

    // MARK: - Audit vom 20.11.2026

    /// 2.000 Einkommen, 1.500 Verbrauch, 200 in den Sparplan. Das Gesparte steckt nicht
    /// in den Ausgaben, also ist der Überschuss 25 %. Die alte Formel zählte es dazu
    /// und kam auf 35 %.
    func test_ueberschussZaehltGesparteNichtDoppelt() {
        let c = MMIComponents(income: 2000, expenses: 1500, savings: 200, balance: 3000, periodMonths: 1)
        XCTAssertEqual(c.savingsRate, 0.25, accuracy: 0.0001)
    }

    /// Verschieben eigener Mittel ändert die Quote nicht: Gespartes ist kein Verbrauch.
    func test_sparenAendertDenUeberschussNicht() {
        let ohne = MMIComponents(income: 2000, expenses: 1500, savings: 0, balance: 3000, periodMonths: 1)
        let mit  = MMIComponents(income: 2000, expenses: 1500, savings: 400, balance: 3000, periodMonths: 1)
        XCTAssertEqual(ohne.savingsRate, mit.savingsRate, accuracy: 0.0001)
    }

    /// Ohne Ausgaben wurde der Puffer unendlich und der Score 1,00, gemessen an nichts.
    func test_ohneAusgabenNichtBewertbar() {
        let c = MMIComponents(income: 0, expenses: 0, savings: 0, balance: 5000, periodMonths: 3)
        XCTAssertFalse(c.bewertbar)
    }

    func test_unterEinemMonatNichtBewertbar() {
        let c = MMIComponents(income: 2000, expenses: 300, savings: 0, balance: 5000, periodMonths: 0.4)
        XCTAssertFalse(c.bewertbar)
        XCTAssertTrue(MMIComponents(income: 2000, expenses: 300, savings: 0, balance: 5000, periodMonths: 1).bewertbar)
    }

    /// Ohne abgerufenen Kontostand stand der Score auf 0,00 wie bei leerem Konto (Audit 04.12.2026).
    func test_ohneKontostandNichtBewertbar() {
        var c = MMIComponents(income: 2000, expenses: 300, savings: 0, balance: 0, periodMonths: 3)
        XCTAssertTrue(c.bewertbar, "ein echter Nullsaldo bleibt bewertbar")
        c.balanceBekannt = false
        XCTAssertFalse(c.bewertbar)
    }

    /// „Max" teilte im November durch 11, auch wenn nur zwei Monate Buchungen da waren.
    /// Jetzt zählt, was die Daten abdecken.
    func test_maxTeiltDurchDieAbgedeckteSpanne() {
        let iso = DateFormatter()
        iso.locale = Locale(identifier: "en_US_POSIX")
        iso.dateFormat = "yyyy-MM-dd"
        let buchungen = [-60, -45, -30, -15, -1].map { tage -> TransactionsResponse.Transaction in
            let tag = iso.string(from: Calendar.current.date(byAdding: .day, value: tage, to: Date())!)
            return TransactionsResponse.Transaction(
                bookingDate: tag, valueDate: tag, status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "-100,00"),
                creditor: TransactionsResponse.Party(name: "Laden \(tage)", fullName: nil, iban: nil, bic: nil),
                debtor: nil, remittanceInformation: ["Einkauf"], additionalInformation: nil, purposeCode: nil)
        }
        let c = MMIViewModel.computeComponents(transactions: buchungen, balance: 1000, period: .max)
        // Rund zwei Monate, nicht die Monatsnummer.
        XCTAssertEqual(c.periodMonths, 60.0 / 30.44, accuracy: 0.1)
    }
}
