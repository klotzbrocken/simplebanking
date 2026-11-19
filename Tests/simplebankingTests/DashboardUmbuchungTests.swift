import XCTest
@testable import simplebanking

// MARK: - Was die Auswertungen zählen und was nicht
//
// Die Summen im Dashboard rechnen ohne Überträge zwischen eigenen Konten. Mitgezählt
// verschoben sie an 2.293 echten Buchungen 42 % der Monatsausgaben (12.262 statt 7.046
// EUR) und erfanden 48 Einnahmen.
//
// Geprüft wird hier das Modell, nicht die Ansicht: `auswertbareTransaktionen` ist die
// Liste, die jeder rechnende Reiter bekommt, und `umbuchungenImSnapshot` die Zahl in
// der Hinweiszeile darüber.

@MainActor
final class DashboardUmbuchungTests: XCTestCase {

    private let eigeneIban = "DE83460500010001808336"
    private let zweiteIban = "DE08500240247929453801"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([
            (slotId: "a", iban: eigeneIban, inhaber: "Maik Klotz"),
            (slotId: "b", iban: zweiteIban, inhaber: "Maik Klotz"),
        ])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func buchung(_ betrag: String,
                         empfaenger: String?,
                         empfaengerIban: String?,
                         absender: String? = nil,
                         absenderIban: String? = nil) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: "2026-11-01", valueDate: "2026-11-01", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: betrag),
            creditor: empfaenger == nil && empfaengerIban == nil ? nil
                : TransactionsResponse.Party(name: empfaenger, fullName: empfaenger,
                                             iban: empfaengerIban, bic: nil),
            debtor: absender == nil && absenderIban == nil ? nil
                : TransactionsResponse.Party(name: absender, fullName: absender,
                                             iban: absenderIban, bic: nil),
            remittanceInformation: ["Test"], additionalInformation: nil, purposeCode: nil)
    }

    func test_umbuchungenFliegenAusDenSummen() {
        let model = DashboardModel(transactions: [
            buchung("-42,00", empfaenger: "Rewe", empfaengerIban: "DE02120300000000202051"),
            buchung("-1200,00", empfaenger: "Maik Klotz", empfaengerIban: zweiteIban),
            buchung("1200,00", empfaenger: nil, empfaengerIban: nil,
                    absender: nil, absenderIban: eigeneIban),
            buchung("3200,00", empfaenger: nil, empfaengerIban: nil,
                    absender: "Arbeitgeber GmbH", absenderIban: "DE02120300000000202051"),
        ])

        XCTAssertEqual(model.transactions.count, 4, "die Liste selbst bleibt vollstaendig")
        XCTAssertEqual(model.auswertbareTransaktionen.count, 2)
        XCTAssertEqual(model.umbuchungenImSnapshot, 2)
    }

    /// Ohne Überträge keine Hinweiszeile — dafür steht die Null.
    func test_ohneUmbuchungenKeinHinweis() {
        let model = DashboardModel(transactions: [
            buchung("-42,00", empfaenger: "Rewe", empfaengerIban: "DE02120300000000202051"),
        ])
        XCTAssertEqual(model.umbuchungenImSnapshot, 0)
        XCTAssertEqual(model.auswertbareTransaktionen.count, 1)
    }

    /// `apply` ist der zweite Einstieg (Slot-Wechsel, Refresh bei offenem Fenster). Er
    /// muss dieselbe Trennung vornehmen wie der Konstruktor, sonst zeigt ein
    /// Kontowechsel wieder die alten, zu hohen Zahlen.
    func test_applyTrenntEbenfalls() {
        let model = DashboardModel(transactions: [])
        XCTAssertEqual(model.umbuchungenImSnapshot, 0)

        model.apply(transactions: [
            buchung("-42,00", empfaenger: "Rewe", empfaengerIban: "DE02120300000000202051"),
            buchung("-1200,00", empfaenger: "Maik Klotz", empfaengerIban: zweiteIban),
        ], balance: 100, slot: nil, isUnified: false)

        XCTAssertEqual(model.auswertbareTransaktionen.count, 1)
        XCTAssertEqual(model.umbuchungenImSnapshot, 1)
    }

    /// Gemeldet am 19.11.2026: Die Kreditrate stand in keinem Reiter.
    ///
    /// Der Dashboard-Filter rief `istUmbuchung` ohne das Lastschrift-Merkmal auf. Mit
    /// dem gelernten Kontoinhaber wurde die Darlehens-Lastschrift damit zur Umbuchung
    /// und flog aus dem Schnappschuss, **bevor** die Abo-Erkennung sie zu sehen bekam.
    /// Der Vorgabewert des Parameters hat das verdeckt; er ist jetzt weg.
    func test_kreditrateBleibtImSchnappschuss() {
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: eigeneIban, inhaber: "Maik Klotz")])

        let rate = TransactionsResponse.Transaction(
            bookingDate: "2026-10-30", valueDate: "2026-10-30", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-687,42"),
            creditor: TransactionsResponse.Party(name: "Maik Klotz", fullName: "Maik Klotz",
                                                 iban: "DE63460500010641886767", bic: nil),
            debtor: TransactionsResponse.Party(name: "MAIK KLOTZ", fullName: "MAIK KLOTZ",
                                               iban: eigeneIban, bic: nil),
            remittanceInformation: ["Rechnung Darl-Leist. 641886767"],
            additionalInformation: nil, purposeCode: nil,
            bankTransactionCode: "ISO:PMNT/RDDT/ESDD")

        let model = DashboardModel(transactions: [rate])
        XCTAssertEqual(model.umbuchungenImSnapshot, 0,
                       "die Lastschrift wurde als Uebertrag aussortiert")
        XCTAssertEqual(model.auswertbareTransaktionen.count, 1)
    }
}
