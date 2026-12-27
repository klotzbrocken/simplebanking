import XCTest
@testable import simplebanking

/// Der Kalender in „Abos & Verträge": was gebucht ist und was noch kommt. Die Termine selbst prüft `RechenfaelleTests`.
final class AbosForecastTests: XCTestCase {

    private let heute = AbosForecast.parseDate("2026-11-20")!, leer = RecurringAssignments.decode("")

    private func vertrag(_ name: String, _ betrag: Double, _ tage: [String], takt: PaymentFrequency = .monthly,
                         sparen: Bool = false, konfidenz: Int = 12) -> SubscriptionCandidate {
        let buchungen = tage.reversed().map {
            TransactionsResponse.Transaction(
                bookingDate: $0, valueDate: $0, status: "booked", endToEndId: nil,
                amount: .init(currency: "EUR", amount: String(format: "%.2f", -betrag)),
                creditor: .init(name: name, fullName: name, iban: nil, bic: nil), debtor: nil,
                remittanceInformation: [name], additionalInformation: nil, purposeCode: nil)
        }
        return SubscriptionCandidate(id: name, displayName: name, averageAmount: betrag, lastAmount: betrag,
                                     lastDate: AbosForecast.parseDate(tage.last!)!, cadence: takt, occurrences: tage.count, confidence: konfidenz,
                                     hasCancellationLink: false, cancellationEntry: nil, category: sparen ? .finance : .other,
                                     matchedTransactions: buchungen, istUmbuchung: sparen)
    }

    private func tage(_ konten: [[SubscriptionCandidate]], erwartet: Bool) -> [String] {
        AbosForecast.charges(konten, zuordnung: leer, heute: heute).filter { $0.isForecast == erwartet }.map { AbosForecast.dayKey($0.date) }
    }

    func test_gebuchtUndErwartetBisZumZwoelftenMonat() {
        let konten = [[vertrag("Netz", 20, ["2026-09-07", "2026-10-07", "2026-11-09"])]]
        XCTAssertEqual(tage(konten, erwartet: false), ["2026-11-09", "2026-10-07", "2026-09-07"])
        let kommt = tage(konten, erwartet: true)
        XCTAssertEqual(kommt.first, "2026-12-07")
        XCTAssertEqual(kommt.last, "2027-11-08", "der 7. ist ein Sonntag")
        XCTAssertEqual(kommt.count, 12)
    }

    /// Bis 2.5.2 ging ein gekündigter Vertrag im Kalender ewig weiter, während „Fixkosten offen" ihn längst nicht mehr zählte.
    func test_beendetesKommtNichtMehr() {
        XCTAssertEqual(tage([[vertrag("Alt", 20, ["2026-07-06", "2026-08-06", "2026-09-07"])]], erwartet: true), [])
    }

    /// Drei Tage überfällig: „Fixkosten offen" rechnet damit, also steht es auch im Kalender, heute statt in der Vergangenheit.
    func test_ueberfaelligesStehtHeute() {
        XCTAssertEqual(tage([[vertrag("Spät", 20, ["2026-08-17", "2026-09-17", "2026-10-19"])]], erwartet: true).first, "2026-11-20")
    }

    func test_nurBestaetigtesUndSparenGetrennt() {
        let tage = ["2026-09-07", "2026-10-07", "2026-11-09"]
        let c = AbosForecast.charges([[vertrag("Netz", 20, tage), vertrag("Depot", 50, tage, sparen: true), vertrag("Vielleicht", 5, tage, konfidenz: 5),
                                       vertrag("Mal so mal so", 9, tage, takt: .irregular)]], zuordnung: leer, heute: heute)
        XCTAssertEqual(Set(c.map(\.merchant)), ["Netz", "Depot", "Mal so mal so"])
        XCTAssertTrue(c.allSatisfy { $0.sparen == ($0.merchant == "Depot") && $0.amount < 0 })
        XCTAssertFalse(c.contains { $0.merchant == "Mal so mal so" && $0.isForecast }, "ohne Takt gibt es keinen Termin")
    }

    /// Zwei Konten beim selben Anbieter sind zwei Verträge.
    func test_gleicherVertragAufZweiKonten() {
        let netz = vertrag("Netz", 20, ["2026-09-07", "2026-10-07", "2026-11-09"])
        XCTAssertEqual(tage([[netz], [netz]], erwartet: true).filter { $0 == "2026-12-07" }.count, 2)
    }

    /// Von Hand zerlegt statt mit einem `DateFormatter`: für jeden Tag dasselbe Ergebnis, und was es nicht gibt, bleibt `nil`.
    func test_parseDateWieEinFormatierer() {
        let f = DateFormatter()
        (f.locale, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd")
        let kalender = Calendar(identifier: .gregorian), start = f.date(from: "2023-12-30")!
        for n in 0..<1100 {
            let tag = f.string(from: kalender.date(byAdding: .day, value: n, to: start)!)
            XCTAssertEqual(AbosForecast.parseDate(tag), f.date(from: tag), tag)
        }
        for falsch in ["", "2026-11", "2026-02-30", "2026-02-29", "2026-13-01", "2026-00-10", "2026-11-00", "14.11.2026", "2026-11-14T10:00:00Z", "2026-11-14-1"] {
            XCTAssertNil(AbosForecast.parseDate(falsch), falsch)
            XCTAssertNil(f.date(from: falsch), falsch)
        }
    }
}
