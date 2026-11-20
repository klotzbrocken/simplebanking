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

// MARK: - Der monatliche Übertrag aufs eigene Konto
//
// Gemeldet am 19.11.2026: „Ich buche jeden Monat 1000 auf Haushaltsgeld, das ist auch
// ein Fixkost." Beide Konten stehen in der App, also ist es ein Übertrag und zählt in
// keiner Ausgabensumme mit — sonst kehrten die 42 % erfundener Monatsausgaben zurück,
// die 2.3.1 gerade beseitigt hat. Sichtbar sein muss er trotzdem: 1.000 EUR sind jeden
// Monat weg von diesem Konto. Deshalb der Reiter „Sparen", und wer es anders sieht,
// schiebt ihn über das Kontextmenü.

final class UebertragAlsPostenTests: XCTestCase {

    private let eigeneIban = "DE83460500010001808336"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: eigeneIban, inhaber: "Maik Klotz")])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func uebertrag(_ datum: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-1000,00"),
            creditor: TransactionsResponse.Party(name: "Maik Klotz", fullName: "Maik Klotz",
                                                 iban: eigeneIban, bic: nil),
            debtor: nil, remittanceInformation: ["Haushaltsgeld"],
            additionalInformation: nil, purposeCode: nil)
    }

    func test_uebertragStehtUnterSparen() throws {
        let treffer = SubscriptionDetector.detect(
            in: [uebertrag("2026-09-15"), uebertrag("2026-10-15"), uebertrag("2026-11-15")],
            jetzt: stichtag("2026-11-19"))

        let posten = try XCTUnwrap(treffer.first, "der Uebertrag fehlt in der Ansicht")
        XCTAssertTrue(posten.istUmbuchung)
        XCTAssertEqual(posten.defaultTab, .sparen)
    }

    /// Die Gegenprobe: In den Fixkosten hat er nichts verloren, dort wird gerechnet.
    func test_uebertragZaehltNichtAlsFixkosten() {
        let ergebnis = FixedCostsAnalyzer.analyze(
            transactions: [uebertrag("2026-09-15"), uebertrag("2026-10-15"), uebertrag("2026-11-15")],
            jetzt: stichtag("2026-11-19"))
        XCTAssertTrue(ergebnis.isEmpty)
    }

    /// Ein echter Empfänger bleibt, was er war.
    func test_fremderEmpfaengerIstKeinUebertrag() throws {
        let miete = ["2026-09-01", "2026-10-01", "2026-11-01"].map { datum in
            TransactionsResponse.Transaction(
                bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "-1000,00"),
                creditor: TransactionsResponse.Party(name: "Erika Beispiel", fullName: "Erika Beispiel",
                                                     iban: "DE02120300000000202051", bic: nil),
                debtor: nil, remittanceInformation: ["Miete"],
                additionalInformation: nil, purposeCode: nil)
        }
        let posten = try XCTUnwrap(SubscriptionDetector.detect(in: miete, jetzt: stichtag("2026-11-19")).first)
        XCTAssertFalse(posten.istUmbuchung)
        XCTAssertNotEqual(posten.defaultTab, .sparen)
    }
}
