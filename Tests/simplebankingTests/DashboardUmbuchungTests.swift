import XCTest
@testable import simplebanking

// MARK: - Was die Auswertungen zählen und was nicht
//
// Die Summen im Dashboard rechnen ohne Überträge zwischen eigenen Konten. Mitgezählt
// blähen sie die Monatsausgaben auf und erfinden Einnahmen.
//
// Geprüft wird hier das Modell, nicht die Ansicht: `auswertbareTransaktionen` ist die
// Liste, die jeder rechnende Reiter bekommt, und `umbuchungenImSnapshot` die Zahl in
// der Hinweiszeile darüber.

@MainActor
final class DashboardUmbuchungTests: XCTestCase {

    private let eigeneIban = "DE73460500010001234567"
    private let zweiteIban = "DE65500240242345678912"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([
            (slotId: "a", iban: eigeneIban, inhaber: "Karl Mustermann"),
            (slotId: "b", iban: zweiteIban, inhaber: "Karl Mustermann"),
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
            buchung("-800,00", empfaenger: "Karl Mustermann", empfaengerIban: zweiteIban),
            buchung("800,00", empfaenger: nil, empfaengerIban: nil,
                    absender: nil, absenderIban: eigeneIban),
            buchung("3000,00", empfaenger: nil, empfaengerIban: nil,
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
            buchung("-800,00", empfaenger: "Karl Mustermann", empfaengerIban: zweiteIban),
        ], slot: nil, isUnified: false)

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
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: eigeneIban, inhaber: "Karl Mustermann")])

        let rate = TransactionsResponse.Transaction(
            bookingDate: "2026-10-15", valueDate: "2026-10-15", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-400,00"),
            creditor: TransactionsResponse.Party(name: "Karl Mustermann", fullName: "Karl Mustermann",
                                                 iban: "DE24460500010765432198", bic: nil),
            debtor: TransactionsResponse.Party(name: "KARL MUSTERMANN", fullName: "KARL MUSTERMANN",
                                               iban: eigeneIban, bic: nil),
            remittanceInformation: ["Rechnung Darl-Leist. 765432198"],
            additionalInformation: nil, purposeCode: nil,
            bankTransactionCode: "ISO:PMNT/RDDT/ESDD")

        let model = DashboardModel(transactions: [rate])
        XCTAssertEqual(model.umbuchungenImSnapshot, 0,
                       "die Lastschrift wurde als Uebertrag aussortiert")
        XCTAssertEqual(model.auswertbareTransaktionen.count, 1)
    }

    // MARK: - Geparkt (Entscheidung vom 20.11.2026)

    /// Ein Übertrag auf ein eigenes Konto **außerhalb** der App (Broker) bleibt in der
    /// Auswertung und zählt als geparkt. Zwischen App-Konten bleibt er
    /// neutral, eingehende Überträge ebenfalls.
    func test_uebertragNachAussenBleibtUndIstGeparkt() {
        let broker = "DE74110101018912345678"   // kein Konto in der App
        let nachAussen = buchung("-200,00", empfaenger: "Karl Mustermann", empfaengerIban: broker)
        let zwischenAppKonten = buchung("-800,00", empfaenger: "Karl Mustermann", empfaengerIban: zweiteIban)
        let herein = buchung("500,00", empfaenger: nil, empfaengerIban: nil,
                             absender: "Karl Mustermann", absenderIban: broker)
        let einkauf = buchung("-42,00", empfaenger: "Rewe", empfaengerIban: "DE02120300000000202051")

        let model = DashboardModel(transactions: [nachAussen, zwischenAppKonten, herein, einkauf])
        XCTAssertEqual(model.auswertbareTransaktionen.count, 2, "Broker-Uebertrag und Einkauf bleiben")
        XCTAssertTrue(TransactionCategorizer.istAbgangNachAussen(nachAussen))
        XCTAssertFalse(TransactionCategorizer.istAbgangNachAussen(zwischenAppKonten))
        XCTAssertFalse(TransactionCategorizer.istAbgangNachAussen(herein))
    }

    /// An die eigene Kreditkarte: Das ist Konsum, der dort schon stattgefunden hat. Als Empfänger steht dabei der eigene
    /// Name. Vorher fiel die Zahlung als Übertrag ganz aus der Auswertung. Wie sie zählt, prüft
    /// `BalancebarTests.test_sparrateKeineAusgabeKreditkarteSchon`.
    func test_eigeneKreditkarteBleibtInDerAuswertung() {
        let karte = buchung("-600,00", empfaenger: "Karl Mustermann", empfaengerIban: "NO4893579123456")
        XCTAssertEqual(DashboardModel(transactions: [karte]).auswertbareTransaktionen.count, 1)
    }

    // MARK: Wochenende im Kalender

    func test_schmalesWochenende_nurWennDortKaumGebuchtWird() {
        // Der 2.11.2026 ist ein Montag, der 7. ein Samstag, der 8. ein Sonntag.
        func tage(_ werktage: Int, _ wochenende: String...) -> [Date] {
            (Array(repeating: "2026-11-02", count: werktage) + wochenende).compactMap(AbosForecast.parseDate)
        }
        XCTAssertTrue(CalendarHeatmapView.schmalesWochenende(tage(19, "2026-11-07")))
        XCTAssertFalse(CalendarHeatmapView.schmalesWochenende(tage(18, "2026-11-07", "2026-11-08")))

        for schmal in [true, false] {
            let s = CalendarHeatmapView.spalten(840, schmalesWochenende: schmal)
            XCTAssertEqual(s.reduce(0, +), 840, accuracy: 0.01)
            XCTAssertEqual(s[5] / s[0], schmal ? 0.5 : 1, accuracy: 0.001)
        }
    }
}
