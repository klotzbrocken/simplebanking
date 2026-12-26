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
// default parameter to the production function (see `aufgaben`).

final class AttentionInboxDetectorTests: XCTestCase {

    // MARK: - Aufgaben
    //
    // Die Regeln selbst prüft `HinweisregelnTests`, hier nur, was davon in welchen Worten ankommt.

    private func aufgaben(_ buchungen: [TransactionsResponse.Transaction], am tag: String, stand: String? = nil, erwartet: [String: Double] = [:], heikles: Bool = false) -> [AttentionCard] {
        let heute = AbosForecast.parseDate(tag)!
        return AttentionInboxDetector.aufgaben(buchungen, vertraege: SubscriptionDetector.detect(in: buchungen, jetzt: heute), erwartet: erwartet, heikles: heikles,
                                               stand: { _ in stand == "" ? nil : stand.flatMap(AbosForecast.parseDate) ?? heute }, now: heute)
    }

    private func gehalt(_ tage: String...) -> [TransactionsResponse.Transaction] {
        tage.map { makeTx(bookingDate: $0, merchant: "Beispiel GmbH", amount: 2500, endToEndId: "gehalt-\($0)",
                          additionalInformation: "LOHN/GEHALT", purposeCode: "SALA") }
    }

    /// Bis 2.5.2 blieb der Hinweis aus, solange das alte Gehalt noch zur laufenden Periode zählte, und wer keins bekommt, sah ihn
    /// jeden Monat.
    func test_gehaltFehltDreiBanktageNachDemTermin() throws {
        let bisher = gehalt("2026-07-24", "2026-08-25", "2026-09-25", "2026-10-26")
        XCTAssertTrue(aufgaben(bisher, am: "2026-11-30").isEmpty, "drei Banktage nach dem 25.11. ist der 30.11.")
        let karte = try XCTUnwrap(aufgaben(bisher, am: "2026-12-01").first)
        XCTAssertEqual(karte.type, .incomeMissing)
        XCTAssertEqual(karte.title, "Gehalt noch nicht da")
        XCTAssertTrue(karte.body.hasSuffix("kam sonst um den 25. Heute ist der 1."), karte.body)
        // Ohne Abruf seither fehlt nichts, es ist nur noch nicht geholt.
        XCTAssertTrue(aufgaben(bisher, am: "2026-12-01", stand: "2026-11-27").isEmpty)
        XCTAssertTrue(aufgaben(bisher, am: "2026-12-01", stand: "").isEmpty)
        XCTAssertTrue(aufgaben(Array(bisher.dropFirst()), am: "2026-12-01").isEmpty, "dreimal ist noch kein Beleg")
        XCTAssertTrue(aufgaben(bisher + gehalt("2026-11-20"), am: "2026-12-01").isEmpty, "früher gekommen")
    }

    func test_zurueckgegangeneZahlungNenntHaendlerUndEntgelt() throws {
        func tx(_ tag: String, _ betrag: Double, _ name: String, _ text: String, _ code: String?, _ referenz: String = "RATE-4711-11") -> TransactionsResponse.Transaction {
            var t = makeTx(bookingDate: tag, merchant: name, amount: betrag, endToEndId: referenz, additionalInformation: text)
            t.bankTransactionCode = code
            return t
        }
        let alle = [tx("2026-11-03", -45, "Fabelfunk", "FOLGELASTSCHRIFT", "GVC:105"), tx("2026-11-05", 45, "Musterbank", "RÜCKLASTSCHRIFT", "GVC:181"),
                    tx("2026-11-05", -3.5, "Musterbank", "ENTGELT RÜCKLASTSCHRIFT", "GVC:808", "NOTPROVIDED")]
        let karte = try XCTUnwrap(aufgaben(alle, am: "2026-11-10").first)
        XCTAssertEqual(karte.type, .returned)
        XCTAssertEqual(karte.body, "Die Abbuchung von Fabelfunk ging zurück und ist wohl noch offen. Deine Bank nahm dafür 3,50\u{A0}€.")
    }

    /// Erinnert wird nach zwei Wochen, und eine Gutschrift desselben Händlers schließt den Punkt von selbst.
    func test_erwarteteErstattung() {
        let kauf = makeTx(bookingDate: "2026-11-03", merchant: "Zwölfender", amount: -89, endToEndId: "k1"), davor = Erstattungswunsch.alle
        defer { if davor.isEmpty { Erstattungswunsch.setze(kauf, false) } }
        Erstattungswunsch.setze(kauf, true, jetzt: AbosForecast.parseDate("2026-11-10")!)
        func faellig(_ dazu: TransactionsResponse.Transaction..., am tag: String = "2026-11-24") -> [AttentionCardType] {
            aufgaben([kauf] + dazu, am: tag, erwartet: Erstattungswunsch.alle).map(\.type)
        }
        XCTAssertEqual(faellig(am: "2026-11-23"), [])
        XCTAssertEqual(faellig(), [.refundExpected])
        XCTAssertEqual(faellig(makeTx(bookingDate: "2026-11-20", merchant: "Zwölfender", amount: 89, endToEndId: "g1")), [])
        Erstattungswunsch.setze(kauf, false)
        XCTAssertEqual(faellig(), [])
    }

    /// Glaube, Partei, Gewerkschaft und Gesundheit nur auf Wunsch.
    func test_heiklesNurAufWunsch() {
        let beitraege = ["2026-06-10", "2026-07-10", "2026-08-10", "2026-09-10"].map {
            makeTx(bookingDate: $0, merchant: "Pfarrei Musterdorf", amount: 40, endToEndId: "p-\($0)")
        }
        XCTAssertTrue(aufgaben(beitraege, am: "2026-10-20").isEmpty)
        XCTAssertEqual(aufgaben(beitraege, am: "2026-10-20", heikles: true).map(\.type), [.incomeMissing])
    }

    // MARK: - Mitteilungen

    func test_hoechstensEineMitteilungAmTagUndJedeNurEinmal() {
        let jetzt = makeDate(year: 2026, month: 11, day: 10)
        func karte(_ s: String, _ prio: Int, vorTagen tage: Double?) -> AttentionCard {
            AttentionCard(type: .returned, priority: prio, title: s, body: "", detail: "", relatedTxId: nil, snoozeKey: s,
                          seit: tage.map { jetzt.addingTimeInterval(-$0 * 86400) })
        }
        func naechste(_ karten: [AttentionCard], _ gemeldet: [String: Double] = [:]) -> String? {
            Hinweismitteilung.naechste(karten, gemeldet: gemeldet, jetzt: jetzt)?.title
        }
        let karten = [karte("Preis", 2, vorTagen: 1), karte("Rücklauf", 1, vorTagen: 3), karte("alt", 1, vorTagen: 20), karte("Vermutung", 1, vorTagen: nil)]
        let gestern = jetzt.addingTimeInterval(-86400).timeIntervalSinceReferenceDate
        XCTAssertEqual(naechste(karten), "Rücklauf")
        XCTAssertEqual(naechste(karten, ["Rücklauf": gestern]), "Preis")
        XCTAssertNil(naechste(karten, ["Rücklauf": jetzt.timeIntervalSinceReferenceDate]), "heute kam schon eine")
        XCTAssertNil(naechste(karten, ["Rücklauf": gestern, "Preis": gestern]))
    }

    func test_knappMeldetNurDenWechsel() {
        let jetzt = makeDate(year: 2026, month: 11, day: 10), t = jetzt.timeIntervalSinceReferenceDate
        XCTAssertEqual(Hinweismitteilung.knappSeit(nil, knapp: true, jetzt: jetzt), 1, "beim ersten Blick still")
        XCTAssertEqual(Hinweismitteilung.knappSeit(0, knapp: true, jetzt: jetzt), t)
        XCTAssertEqual(Hinweismitteilung.knappSeit(t - 99, knapp: true, jetzt: jetzt), t - 99, "schon gemeldet")
        XCTAssertEqual(Hinweismitteilung.knappSeit(t, knapp: false, jetzt: jetzt), 0)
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
    // Die Regel selbst prüft `HinweisregelnTests`, hier nur, dass ihre Funde ankommen.

    func test_duplicates_sameMerchantAndAmount_detected() {
        func hinweise(_ tage: Int...) -> Int {
            let aral = tage.enumerated().map { makeTx(bookingDate: isoDay($0.element), merchant: "Aral", amount: -78.50, endToEndId: "aral-\($0.offset)") }
            return AttentionInboxDetector.analyze(recent: aral, history: aral).count { $0.type == .possibleDuplicate }
        }
        XCTAssertEqual(hinweise(-1, -1), 1)
        XCTAssertEqual(hinweise(0, -1), 0, "an zwei Tagen sind es zwei Einkäufe")
        XCTAssertEqual(hinweise(-20, -20), 0, "nach zwei Wochen steht es nur noch in der Statistik")
    }

    func test_duplicates_differentAmount_notFlagged() {
        let rewe1 = makeTx(bookingDate: isoDay(-1), merchant: "REWE", amount: -45.30, endToEndId: "rewe-1")
        let rewe2 = makeTx(bookingDate: isoDay(-1), merchant: "REWE", amount: -62.10, endToEndId: "rewe-2")

        let cards = AttentionInboxDetector.analyze(
            recent: [rewe1, rewe2], history: [rewe1, rewe2]
        )
        XCTAssertFalse(cards.contains { $0.type == .possibleDuplicate })
    }

    func test_duplicates_differentMerchant_notFlagged() {
        let rewe  = makeTx(bookingDate: isoDay(-1), merchant: "REWE",  amount: -45.30, endToEndId: "rewe")
        let edeka = makeTx(bookingDate: isoDay(-1), merchant: "Edeka", amount: -45.30, endToEndId: "edeka")

        let cards = AttentionInboxDetector.analyze(
            recent: [rewe, edeka], history: [rewe, edeka]
        )
        XCTAssertFalse(cards.contains { $0.type == .possibleDuplicate })
    }

    // MARK: - Neue Lastschrift

    /// Eine Lastschrift vor `tage` Tagen. Der Anfang der Historie liegt weit genug zurück, sonst schwiege die Regel.
    private func lastschrift(_ tage: Int, _ name: String, _ betrag: Double = -49, iban: String? = nil) -> TransactionsResponse.Transaction {
        makeTx(bookingDate: isoDay(-tage), merchant: name, amount: betrag, endToEndId: "\(name)-\(tage)", iban: iban, additionalInformation: "SEPA LASTSCHRIFT")
    }
    private var anfang: TransactionsResponse.Transaction { makeTx(bookingDate: isoDay(-200), merchant: "Edeka", amount: -20, endToEndId: "anfang") }

    func test_neueLastschriftMitRueckgabefrist() throws {
        func neu(_ buchungen: TransactionsResponse.Transaction...) -> [AttentionCard] {
            AttentionInboxDetector.analyze(recent: buchungen, history: [anfang] + buchungen).filter { $0.type == .newDirectDebit }
        }
        let karte = try XCTUnwrap(neu(lastschrift(3, "Fabelfunk")).first)
        let bis = Calendar.current.date(byAdding: .day, value: 56, to: AbosForecast.parseDate(isoDay(-3))!)!
        XCTAssertEqual(karte.body, "In deinen Umsätzen hat Fabelfunk bisher nie abgebucht. Zurückgeben kannst du sie 8 Wochen ohne Gründe, rechnerisch bis \(BalanceSubMetricsLabel.kurzdatum(bis))")
        XCTAssertTrue(neu(lastschrift(150, "Fabelfunk"), lastschrift(3, "Fabelfunk")).isEmpty, "auch nach Monaten Pause bekannt")
        XCTAssertTrue(neu(lastschrift(20, "Fabelfunk")).isEmpty, "nach zwei Wochen keine Nachricht mehr")
    }

    // MARK: - Stumme Hinweise

    /// Bis 2.5.2 wurde erst auf fünf gekürzt und dann gefiltert. Weggeklickte Hinweise verdeckten so die übrigen.
    func test_stummeHinweiseBelegenKeinenPlatz() {
        let doppelt = ["Alphawerk", "Betawerk", "Deltawerk", "Epsilonwerk", "Gammawerk", "Zetawerk"].enumerated().flatMap { i, name in
            [1, 2].map { makeTx(bookingDate: isoDay(-1), merchant: name, amount: -Double(40 + i), endToEndId: "\(name)\($0)") }
        }
        let gezeigt = AttentionInboxDetector.analyze(recent: doppelt, history: doppelt)
        XCTAssertEqual(gezeigt.count, 5)
        let danach = AttentionInboxDetector.analyze(recent: doppelt, history: doppelt, stumm: Set(gezeigt.map(\.snoozeKey)))
        XCTAssertTrue(danach.contains { $0.type == .possibleDuplicate }, "der sechste rückt nach")
    }

    func test_stummeLastschriftenMachenDerDrittenPlatz() {
        let neu = ["Nord", "Ost", "West"].enumerated().map { i, ort in
            makeTx(bookingDate: isoDay(-3), merchant: "Musterverein \(ort)", amount: -Double(20 + i), endToEndId: "verein-\(i)",
                   iban: "DE00TEST0000000000000\(i)", additionalInformation: "SEPA LASTSCHRIFT", purposeCode: "DBIT")
        }
        let zuerst = AttentionInboxDetector.analyze(recent: neu, history: [anfang] + neu).filter { $0.type == .newDirectDebit }
        XCTAssertEqual(zuerst.count, 2)
        let danach = AttentionInboxDetector.analyze(recent: neu, history: [anfang] + neu, stumm: Set(zuerst.map(\.snoozeKey)))
        XCTAssertEqual(danach.filter { $0.type == .newDirectDebit }.count, 1)
        XCTAssertTrue(Set(danach.flatMap(\.merchants)).isDisjoint(with: zuerst.flatMap(\.merchants)),
                      "weggeklickt heißt nicht: als „Erster Einkauf“ zurück")
    }

    // MARK: - Kategorie deutlich höher

    /// Verglichen wird der laufende Monat mit den ganzen davor, und beide Beträge stehen da.
    func test_kategorieHoeher() throws {
        func karten(_ dezember: Double, ab erste: Int = 8) -> [AttentionCard] {
            let davor = (erste...11).map { makeTx(bookingDate: String(format: "2026-%02d-01", $0), merchant: "Netflix", amount: -30, endToEndId: "n\($0)") }
            let jetzt = makeTx(bookingDate: "2026-12-05", merchant: "Netflix", amount: -dezember, endToEndId: "n12")
            return AttentionInboxDetector.detectCategorySpike(davor + [jetzt], now: AbosForecast.parseDate("2026-12-10")!)
        }
        XCTAssertEqual(try XCTUnwrap(karten(80).first).body, "Du hast bisher 80,00\u{A0}€ ausgegeben. Üblich sind 30,00\u{A0}€ im ganzen Monat.")
        XCTAssertTrue(karten(79).isEmpty, "unter 50 € mehr")
        XCTAssertTrue(karten(80, ab: 10).isEmpty, "erst zwei ganze Monate")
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
