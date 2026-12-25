import XCTest
@testable import simplebanking

// MARK: - AttentionInboxDetector Tests
//
// These tests exercise the REAL production code in AttentionInboxDetector.swift
// and SalaryProgressCalculator via `@testable import simplebanking`.
//
// Previously this file contained mirror implementations (copy-pasted algorithms)
// because SPM executable targets couldn't be imported. That generated false-green
// tests whenever production drifted from the mirror. Example found during the
// migration: the three-Netflix-payments duplicate test passed against the mirror
// but would have failed against production (known-subscription filter at
// AttentionInboxDetector.swift:165-166 excludes known subs under €30).
//
// If you need date injection for new tests, prefer adding a `now: Date = Date()`
// default parameter to the production function (see detectSalaryMissing).

final class AttentionInboxDetectorTests: XCTestCase {

    // MARK: - Gehalt fehlt

    private func gehalt(_ tage: String...) -> [TransactionsResponse.Transaction] {
        tage.map { makeTx(bookingDate: $0, merchant: "Beispiel GmbH", amount: 2500, endToEndId: "gehalt-\($0)",
                          additionalInformation: "LOHN/GEHALT", purposeCode: "SALA") }
    }

    private func fehlt(_ buchungen: [TransactionsResponse.Transaction], am jahr: Int, _ monat: Int, _ tag: Int) -> Bool {
        !AttentionInboxDetector.detectSalaryMissing(history: buchungen, now: makeDate(year: jahr, month: monat, day: tag)).isEmpty
    }

    /// Bis 2.5.2 blieb der Hinweis aus, solange das alte Gehalt noch zur laufenden Periode zählte.
    func test_gehaltFehlt_dreiBanktageNachDemTermin() {
        let bisher = gehalt("2026-08-25", "2026-09-25", "2026-10-26")
        XCTAssertFalse(fehlt(bisher, am: 2026, 11, 30), "drei Banktage nach dem 25.11. ist der 30.11.")
        XCTAssertTrue(fehlt(bisher, am: 2026, 12, 1))
        XCTAssertFalse(fehlt(bisher, am: 2027, 1, 10), "nach zwei Monaten ist das kein Muster mehr")
    }

    /// Wer kein Gehalt bekommt, sah den Hinweis jeden Monat.
    func test_gehaltFehlt_nurMitErkanntemMuster() {
        XCTAssertFalse(fehlt([], am: 2026, 12, 1))
        XCTAssertFalse(fehlt(gehalt("2026-09-25", "2026-10-26"), am: 2026, 12, 1), "zwei Eingänge sind noch kein Muster")
        XCTAssertFalse(fehlt(gehalt("2026-03-25", "2026-06-25", "2026-09-25"), am: 2026, 10, 29), "vierteljährlich")
    }

    func test_gehaltFehlt_schweigtWennEsDaIst() {
        XCTAssertFalse(fehlt(gehalt("2026-08-25", "2026-09-25", "2026-10-26", "2026-11-20"), am: 2026, 12, 1), "früher gekommen")
        XCTAssertFalse(fehlt(gehalt("2026-08-25", "2026-09-25", "2026-10-26", "2026-11-30"), am: 2026, 12, 1), "später gekommen")
    }

    /// Eine Nachzahlung kurz nach dem Gehalt ist nicht das nächste Gehalt.
    func test_gehaltFehlt_trotzNachzahlung() {
        XCTAssertTrue(fehlt(gehalt("2026-08-25", "2026-09-25", "2026-10-26", "2026-11-02"), am: 2026, 12, 1))
    }

    /// Regression: isolated Test der darunterliegenden `detectedIncome`-Funktion.
    /// Diese wird auch außerhalb des Detectors verwendet (BalanceBar, SettingsPanel,
    /// TransactionsPanelView) — wenn sie den Bugcase nicht erkennt, fallen andere
    /// UI-Indikatoren ebenfalls auf „kein Gehalt" zurück.
    func test_regression_detectedIncome_earlyPayment28_countedAsCurrent() {
        let today = makeDate(year: 2026, month: 4, day: 5)
        let salary = makeTx(
            bookingDate: "2026-03-28", merchant: "Arbeitgeber",
            amount: 2500.0, endToEndId: "sal-28"
        )
        let detected = SalaryProgressCalculator.detectedIncome(
            salaryDay: 1, tolerance: 4, transactions: [salary], now: today
        )
        XCTAssertEqual(detected, 2500.0,
            "Gehalt am 28.3. mit salaryDay=1 und tolerance=4 muss als aktuelle Periode erkannt werden")
    }

    // MARK: - duplicates (real API via AttentionInboxDetector.analyze)
    //
    // analyze() looks at recentExpenses7 (< 7 days, negative amount) for duplicates.
    // We pass an empty history to silence other cards.

    func test_duplicates_sameMerchantAndAmount_detected() {
        let aral1 = makeTx(bookingDate: isoDay(0),  merchant: "Aral", amount: -78.50, endToEndId: "aral-1")
        let aral2 = makeTx(bookingDate: isoDay(-1), merchant: "Aral", amount: -78.50, endToEndId: "aral-2")

        let cards = AttentionInboxDetector.analyze(
            recent: [aral1, aral2], history: []
        )
        XCTAssertTrue(
            cards.contains { $0.type == .possibleDuplicate },
            "Two identical Aral expenses within 7 days must be flagged"
        )
    }

    func test_duplicates_differentAmount_notFlagged() {
        let rewe1 = makeTx(bookingDate: isoDay(0),  merchant: "REWE", amount: -45.30, endToEndId: "rewe-1")
        let rewe2 = makeTx(bookingDate: isoDay(-1), merchant: "REWE", amount: -62.10, endToEndId: "rewe-2")

        let cards = AttentionInboxDetector.analyze(
            recent: [rewe1, rewe2], history: []
        )
        XCTAssertFalse(cards.contains { $0.type == .possibleDuplicate })
    }

    func test_duplicates_differentMerchant_notFlagged() {
        let rewe  = makeTx(bookingDate: isoDay(0),  merchant: "REWE",  amount: -45.30, endToEndId: "rewe")
        let edeka = makeTx(bookingDate: isoDay(-1), merchant: "Edeka", amount: -45.30, endToEndId: "edeka")

        let cards = AttentionInboxDetector.analyze(
            recent: [rewe, edeka], history: []
        )
        XCTAssertFalse(cards.contains { $0.type == .possibleDuplicate })
    }

    /// Replaces the old mirror test `test_duplicates_threeOccurrences_stillFlagged` which
    /// used Netflix 19.99 × 3 and passed against the mirror — but would FAIL against the
    /// real code because `isKnownSub = FixedCostsAnalyzer.categoryForMerchant(name) != .other
    /// && amount < 30` suppresses those (AttentionInboxDetector.swift:165-166).
    /// The production rule is: known subscription < €30 → NOT flagged as duplicate.
    func test_duplicates_knownSubscriptionUnderThreshold_notFlagged() {
        let nf1 = makeTx(bookingDate: isoDay(0),  merchant: "Netflix", amount: -19.99, endToEndId: "nf-1")
        let nf2 = makeTx(bookingDate: isoDay(-1), merchant: "Netflix", amount: -19.99, endToEndId: "nf-2")
        let nf3 = makeTx(bookingDate: isoDay(-2), merchant: "Netflix", amount: -19.99, endToEndId: "nf-3")

        let cards = AttentionInboxDetector.analyze(
            recent: [nf1, nf2, nf3], history: []
        )
        XCTAssertFalse(
            cards.contains { $0.type == .possibleDuplicate },
            "Known subscriptions below €30 must not be flagged as duplicate (production rule)"
        )
    }

    // MARK: - newDirectDebit (real API via analyze)
    //
    // analyze() builds knownIBANs from `history` older than 14 days. A debit in `recent`
    // with an IBAN that is NOT in knownIBANs and `isDebit == true` must surface as
    // .newDirectDebit. isDebit requires purposeCode "DBIT" or "LASTSCHRIFT"/"SEPA" in
    // additionalInformation/remittanceInformation — see AttentionInboxDetector.swift:255-260.
    // Recent dates are within the 14-day window so they aren't filtered out upstream.

    func test_newDirectDebit_ibanNotInHistory_flaggedAsNew() {
        let newDebit = makeTx(
            bookingDate: isoDay(-3), merchant: "AcmeCorp",
            amount: -49.00, endToEndId: "acme-1",
            iban: "DE99TEST00000000000001",
            additionalInformation: "SEPA LASTSCHRIFT AcmeCorp",
            purposeCode: "DBIT"
        )
        let cards = AttentionInboxDetector.analyze(
            recent: [newDebit], history: []
        )
        XCTAssertTrue(
            cards.contains { $0.type == .newDirectDebit },
            "A SEPA debit with an IBAN never seen before (empty history) must be flagged as new"
        )
    }

    func test_newDirectDebit_ibanInOldHistory_notFlagged() {
        // Same IBAN in history older than 14 days → "known" → not flagged.
        let oldDebit = makeTx(
            bookingDate: isoDay(-30), merchant: "AcmeCorp",
            amount: -49.00, endToEndId: "acme-old",
            iban: "DE00KNOWN0000000000001",
            additionalInformation: "SEPA LASTSCHRIFT AcmeCorp",
            purposeCode: "DBIT"
        )
        let newDebit = makeTx(
            bookingDate: isoDay(-3), merchant: "AcmeCorp",
            amount: -49.00, endToEndId: "acme-new",
            iban: "DE00KNOWN0000000000001",
            additionalInformation: "SEPA LASTSCHRIFT AcmeCorp",
            purposeCode: "DBIT"
        )
        let cards = AttentionInboxDetector.analyze(
            recent: [newDebit], history: [oldDebit]
        )
        XCTAssertFalse(
            cards.contains { $0.type == .newDirectDebit },
            "IBAN already known from history older than 14 days must NOT be flagged as new"
        )
    }

    func test_newDirectDebit_emptyIban_notFlagged() {
        // SEPA debit with empty IBAN → must never produce a newDirectDebit card.
        let noIban = makeTx(
            bookingDate: isoDay(-3), merchant: "CashPayment",
            amount: -20.00, endToEndId: "cash-1",
            iban: nil,
            additionalInformation: "SEPA LASTSCHRIFT CashPayment",
            purposeCode: "DBIT"
        )
        let cards = AttentionInboxDetector.analyze(
            recent: [noIban], history: []
        )
        XCTAssertFalse(cards.contains { $0.type == .newDirectDebit })
    }

    // MARK: - Stumme Hinweise

    /// Bis 2.5.2 wurde erst auf fünf gekürzt und dann gefiltert. Weggeklickte Hinweise verdeckten so die übrigen.
    func test_stummeHinweiseBelegenKeinenPlatz() {
        let doppelt = ["Alphawerk", "Betawerk", "Deltawerk", "Epsilonwerk", "Gammawerk", "Zetawerk"].enumerated().flatMap { i, name in
            [0, -1].map { makeTx(bookingDate: isoDay($0), merchant: name, amount: -Double(40 + i), endToEndId: "\(name)\($0)") }
        }
        let gezeigt = AttentionInboxDetector.analyze(recent: doppelt, history: [])
        XCTAssertEqual(gezeigt.count, 5)
        let danach = AttentionInboxDetector.analyze(recent: doppelt, history: [], stumm: Set(gezeigt.map(\.snoozeKey)))
        XCTAssertTrue(danach.contains { $0.type == .possibleDuplicate }, "der sechste rückt nach")
    }

    func test_stummeLastschriftenMachenDerDrittenPlatz() {
        let neu = ["Nord", "Ost", "West"].enumerated().map { i, ort in
            makeTx(bookingDate: isoDay(-3), merchant: "Musterverein \(ort)", amount: -Double(20 + i), endToEndId: "verein-\(i)",
                   iban: "DE00TEST0000000000000\(i)", additionalInformation: "SEPA LASTSCHRIFT", purposeCode: "DBIT")
        }
        let zuerst = AttentionInboxDetector.analyze(recent: neu, history: []).filter { $0.type == .newDirectDebit }
        XCTAssertEqual(zuerst.count, 2)
        let danach = AttentionInboxDetector.analyze(recent: neu, history: [], stumm: Set(zuerst.map(\.snoozeKey)))
        XCTAssertEqual(danach.filter { $0.type == .newDirectDebit }.count, 1)
        XCTAssertTrue(Set(danach.flatMap(\.merchants)).isDisjoint(with: zuerst.flatMap(\.merchants)),
                      "weggeklickt heißt nicht: als „Erster Einkauf“ zurück")
    }

    // MARK: - Kategorie deutlich höher

    /// 51 statt 30 Euro sind das 1,7-Fache, nicht „1,7× mehr“.
    func test_kategorieHoeher_nenntDasVielfache() throws {
        let frueher = [-35, -70].map { makeTx(bookingDate: isoDay($0), merchant: "Netflix", amount: -30, endToEndId: "n\($0)") }
        let heute = makeTx(bookingDate: AbosForecast.dayKey(Date()), merchant: "Netflix", amount: -51, endToEndId: "n0")
        let karte = try XCTUnwrap(AttentionInboxDetector.analyze(recent: [heute], history: frueher).first { $0.type == .categorySpike })
        XCTAssertTrue(karte.body.contains("etwa das 1,7-Fache des Üblichen"), karte.body)
    }
}

// MARK: - SalaryProgressCalculator Tests (real API)

final class SalaryProgressCalculatorTests: XCTestCase {

    /// salaryDay=1, today=15th → salary was 15 days ago → daysLeft non-negative
    func test_progress_salaryDayInPast_daysLeftIsZero() {
        let today = makeDate(year: 2026, month: 4, day: 15)
        let result = SalaryProgressCalculator.progress(salaryDay: 1, tolerance: 0, from: today)
        XCTAssertGreaterThanOrEqual(result.daysLeft, 0, "daysLeft must never be negative")
    }

    /// salaryDay=28, today=10th → 18 days until salary
    func test_progress_salaryDayInFuture_daysLeftPositive() {
        let today = makeDate(year: 2026, month: 4, day: 10)
        let result = SalaryProgressCalculator.progress(salaryDay: 28, tolerance: 0, from: today)
        XCTAssertGreaterThan(result.daysLeft, 0)
    }

    /// On payday: lastSalary=today → elapsed=0, daysLeft=totalDays (counting to NEXT payday)
    func test_progress_salaryDayToday_cycleJustStarted() {
        let today = makeDate(year: 2026, month: 4, day: 1)
        let result = SalaryProgressCalculator.progress(salaryDay: 1, tolerance: 0, from: today)
        XCTAssertEqual(result.elapsed, 0, "elapsed=0 on payday itself")
        XCTAssertEqual(result.daysLeft, result.totalDays, "daysLeft=totalDays on payday")
    }

    func test_progress_totalDaysIsPositive() {
        let today = makeDate(year: 2026, month: 4, day: 10)
        let result = SalaryProgressCalculator.progress(salaryDay: 1, tolerance: 0, from: today)
        XCTAssertGreaterThan(result.totalDays, 0)
    }

    func test_progress_elapsedNeverExceedsTotalDays() {
        for day in [1, 10, 20, 28, 30] {
            let today = makeDate(year: 2026, month: 4, day: day)
            let result = SalaryProgressCalculator.progress(salaryDay: 1, tolerance: 0, from: today)
            XCTAssertLessThanOrEqual(result.elapsed, result.totalDays,
                "elapsed (\(result.elapsed)) must not exceed totalDays (\(result.totalDays)) on day \(day)")
        }
    }

    /// salaryDay=5, tolerance=3, today=2nd → within tolerance window → salary "arrived"
    /// lastSalary = this month's 5th, nextSalary = next month's 5th → daysLeft > 0
    func test_progress_withTolerance_salaryConsideredArrivedEarly() {
        let today = makeDate(year: 2026, month: 4, day: 2)
        let result = SalaryProgressCalculator.progress(salaryDay: 5, tolerance: 3, from: today)
        XCTAssertGreaterThan(result.daysLeft, 0)
    }

    /// April has 30 days; salaryDay=31 → clamped to 30; today=28 → 2 days left
    func test_progress_salaryDayClampsToMonthEnd() {
        let today = makeDate(year: 2026, month: 4, day: 28)
        let result = SalaryProgressCalculator.progress(salaryDay: 31, tolerance: 0, from: today)
        XCTAssertEqual(result.daysLeft, 2)
    }
}

// MARK: - Shared test helpers

private func makeDate(year: Int, month: Int, day: Int) -> Date {
    var c = DateComponents()
    c.year = year; c.month = month; c.day = day
    c.hour = 12; c.minute = 0; c.second = 0
    return Calendar.current.date(from: c)!
}

/// Returns an ISO yyyy-MM-dd string for `Date() + offsetDays`.
private func isoDay(_ offsetDays: Int) -> String {
    let d = Calendar.current.date(byAdding: .day, value: offsetDays, to: Date())!
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(secondsFromGMT: 0)
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
}

/// Builds a minimal TransactionsResponse.Transaction for AttentionInboxDetector tests.
/// merchant → creditor.name (expense, amount < 0) or debtor.name (income, amount > 0).
/// Pass `purposeCode: "DBIT"` (or set `additionalInformation` to include "LASTSCHRIFT"/"SEPA")
/// to have detectNewDirectDebit recognise the transaction as a direct debit.
private func makeTx(
    bookingDate: String,
    merchant: String,
    amount: Double,
    endToEndId: String,
    iban: String? = nil,
    additionalInformation: String? = nil,
    purposeCode: String? = nil
) -> TransactionsResponse.Transaction {
    let amt = TransactionsResponse.Amount(
        currency: "EUR",
        amount: String(format: "%.2f", amount)
    )
    let party = TransactionsResponse.Party(name: merchant, iban: iban, bic: nil)
    return TransactionsResponse.Transaction(
        bookingDate: bookingDate,
        valueDate: bookingDate,
        status: "booked",
        endToEndId: endToEndId,
        amount: amt,
        creditor: amount < 0 ? party : nil,
        debtor:  amount > 0 ? party : nil,
        remittanceInformation: [merchant],
        additionalInformation: additionalInformation ?? merchant,
        purposeCode: purposeCode
    )
}
