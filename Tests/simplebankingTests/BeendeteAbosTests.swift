import XCTest
@testable import simplebanking

// MARK: - Ein gekündigtes Abo verschwindet
//
// Gemeldet am 19.11.2026: Ein Dienst, der seit Monaten nichts mehr abbucht, stand
// weiter in „Abos & Verträge" und zählte in jeder Summe mit. Die Erkennung sieht nur
// auf die Vergangenheit und fragte nie, ob seitdem noch etwas gekommen ist.
//
// Gemessen wird am **eigenen** Rhythmus: Ein Jahresbeitrag ist nach vier Monaten
// Stille pünktlich, nicht beendet.

final class BeendeteAbosTests: XCTestCase {

    private func tag(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)!
    }

    // MARK: Die reine Regel

    /// Eine ausgefallene Buchung ist noch kein Ende: Der Einzug kann sich verspäten.
    func test_eineAusgefalleneBuchungZaehltNochNicht() {
        XCTAssertFalse(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-09-20"), abstandTage: 30, jetzt: tag("2026-11-19")))
    }

    /// Zwei ausgefallene schon.
    func test_zweiAusgefalleneBuchungenBeendenDenPosten() {
        XCTAssertTrue(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-09-01"), abstandTage: 30, jetzt: tag("2026-11-19")))
    }

    /// Ein Jahresbeitrag darf nicht an der Zwei-Monats-Untergrenze scheitern.
    func test_jahresbeitragUeberlebtDieStillenMonate() {
        XCTAssertFalse(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-03-01"), abstandTage: 365, jetzt: tag("2026-11-19")))
    }

    /// Ohne gemessenen Abstand (eine einzige Buchung) gilt die Untergrenze.
    func test_ohneAbstandGiltDieUntergrenze() {
        XCTAssertFalse(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-10-01"), abstandTage: 0, jetzt: tag("2026-11-19")))
        XCTAssertTrue(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-07-01"), abstandTage: 0, jetzt: tag("2026-11-19")))
    }

    // MARK: Der Weg durch die Erkennung

    private func abo(_ daten: [String]) -> [TransactionsResponse.Transaction] {
        daten.map { datum in
            TransactionsResponse.Transaction(
                bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "-14,99"),
                creditor: TransactionsResponse.Party(name: "Juniper Systems", fullName: "Juniper Systems",
                                                     iban: "DE02120300000000202051", bic: nil),
                debtor: nil, remittanceInformation: ["Mitgliedsbeitrag"],
                additionalInformation: "SEPA LASTSCHRIFT", purposeCode: nil)
        }
    }

    func test_laufendesAboBleibt() {
        let treffer = SubscriptionDetector.detect(
            in: abo(["2026-09-15", "2026-10-15", "2026-11-15"]), jetzt: tag("2026-11-19"))
        XCTAssertEqual(treffer.count, 1)
    }

    /// Derselbe Posten, nur vier Monate alt: weg aus der Ansicht und aus den Summen.
    func test_beendetesAboVerschwindet() {
        let treffer = SubscriptionDetector.detect(
            in: abo(["2026-05-15", "2026-06-15", "2026-07-15"]), jetzt: tag("2026-11-19"))
        XCTAssertTrue(treffer.isEmpty)
    }
}
