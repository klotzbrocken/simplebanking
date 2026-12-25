import XCTest
@testable import simplebanking

// MARK: - Das SEPA-Mandat als Beleg einer Wiederkehr
//
// Frisch abgerufene SEPA-Lastschriften tragen eine Mandatsreferenz und eine Gläubiger-ID.
// Kartenzahlungen laufen über denselben Buchungsschlüssel (`GVC:106`), haben aber
// keines — richtig so.
//
// **Das Mandat gruppiert nicht, es belegt.** Eine Umstellung des Gruppenschlüssels
// zerrisse nach dem Update jeden Posten in zwei: Vor der Umstellung gespeicherte
// Buchungen tragen kein Mandat, frisch abgerufene schon, und das Feld kommt nur über
// einen neuen Abruf, also rund 90 Tage tief. Die Folge wären doppelte Posten und
// Sammeleinträge aus fremden Buchungen, sobald mandatlose Zeilen ein Mandat erben.
//
// Wozu es dann gut ist: Es macht eine **Preiserhöhung** unschädlich. Ohne das Mandat
// entwertet die Betragsabweichung die Gruppe, und genau die will man sehen: Über zwei
// Jahre ändern die meisten Verträge ihren Preis.

final class MandatsbelegTests: XCTestCase {

    private func lastschrift(_ betrag: Double, mandat: String?, glaeubiger: String = "DE98ZZZ09999999999")
    -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: "2026-11-01", valueDate: "2026-11-01", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR",
                                                amount: String(format: "%.2f", -betrag).replacingOccurrences(of: ".", with: ",")),
            creditor: TransactionsResponse.Party(name: "Versicherung AG", fullName: "Versicherung AG",
                                                 iban: "DE02120300000000202051", bic: nil),
            debtor: nil, remittanceInformation: ["Beitrag"], additionalInformation: "FOLGELASTSCHRIFT",
            purposeCode: nil, bankTransactionCode: "SWIFT:DDT;GVC:105",
            mandateId: mandat, creditorId: mandat == nil ? nil : glaeubiger)
    }

    // MARK: Mandatsschlüssel

    func test_schluesselBrauchtBeideTeile() {
        XCTAssertNotNil(SubscriptionDetector.mandatsschluessel(lastschrift(10, mandat: "M-1")))
        XCTAssertNil(SubscriptionDetector.mandatsschluessel(lastschrift(10, mandat: nil)))
        XCTAssertNil(SubscriptionDetector.mandatsschluessel(lastschrift(10, mandat: "   ")))
    }

    /// Die Mandatsreferenz ist nur **innerhalb** eines Gläubigers eindeutig: Zwei
    /// Anbieter dürfen dieselbe vergeben.
    func test_glaeubigerGehoertZumSchluessel() {
        let a = SubscriptionDetector.mandatsschluessel(lastschrift(10, mandat: "M-1", glaeubiger: "DE11ZZZ1"))
        let b = SubscriptionDetector.mandatsschluessel(lastschrift(10, mandat: "M-1", glaeubiger: "DE22ZZZ2"))
        XCTAssertNotEqual(a, b)
    }

    // MARK: Einigkeit in der Gruppe

    func test_einMandatBelegt() {
        XCTAssertTrue(SubscriptionDetector.istMandatsgruppe([
            lastschrift(20.00, mandat: "M-1"), lastschrift(20.00, mandat: "M-1"),
            lastschrift(30.00, mandat: "M-1"), lastschrift(30.00, mandat: "M-1"),
        ]))
    }

    /// Zwei Verträge beim selben Anbieter sind nicht ein Abo.
    func test_zweiMandateBelegenNichts() {
        XCTAssertFalse(SubscriptionDetector.istMandatsgruppe([
            lastschrift(7, mandat: "M-1"), lastschrift(7, mandat: "M-2"),
        ]))
    }

    func test_ohneMandatKeinBeleg() {
        XCTAssertFalse(SubscriptionDetector.istMandatsgruppe([
            lastschrift(25, mandat: nil), lastschrift(25, mandat: nil),
        ]))
    }

    // MARK: Stufen statt beliebiger Beträge

    /// Die Zahlen sind erfunden, die Muster kommen so vor.
    func test_stufenErkennung() {
        // Versicherung über zwei Jahre: 27 Buchungen, drei Beträge.
        let versicherung = Array(repeating: 20.00, count: 12)
            + Array(repeating: 24.00, count: 9) + Array(repeating: 30.00, count: 6)
        XCTAssertTrue(SubscriptionDetector.betraegeBildenStufen(versicherung))

        // Mobilfunk, eine Erhöhung in vier Buchungen.
        XCTAssertTrue(SubscriptionDetector.betraegeBildenStufen([7.00, 7.00, 10.00, 10.00]))

        // Die Sammelposten, die das Mandat sonst hereinholte.
        XCTAssertFalse(SubscriptionDetector.betraegeBildenStufen([5.00, 18.00, 60.00, 45.00, 9.00]),
                       "Fahrkarten: fuenf Buchungen, fuenf Betraege")
        XCTAssertFalse(SubscriptionDetector.betraegeBildenStufen([200.00, 5.00, 15.00, 25.00]),
                       "PayPal: vier Buchungen, vier Betraege")
    }

    /// Unter vier Buchungen taugt die Quote nicht, dort zählt die reine Anzahl.
    func test_kurzeGruppen() {
        XCTAssertTrue(SubscriptionDetector.betraegeBildenStufen([25.00, 25.00]))
        XCTAssertTrue(SubscriptionDetector.betraegeBildenStufen([20.00, 30.00]))
        XCTAssertFalse(SubscriptionDetector.betraegeBildenStufen([13.00, 48.00, 7.00]))
    }

    /// Ein Mandat mit beliebigen Beträgen belegt nichts — sonst holt es genau die
    /// Sammelposten herein, die es draußen halten soll.
    func test_mandatMitBeliebigenBetraegenBelegtNichts() {
        XCTAssertFalse(SubscriptionDetector.istMandatsgruppe([
            lastschrift(200, mandat: "M-1"), lastschrift(5, mandat: "M-1"),
            lastschrift(15, mandat: "M-1"), lastschrift(25, mandat: "M-1"),
        ]))
    }

    // MARK: Preisstufe

    private func tag(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        return f.date(from: s)!
    }

    /// Drei Niveaus über zwei Jahre, gemeldet wird das jüngste.
    func test_juengsteStufeWirdGemeldet() throws {
        let buchungen: [(datum: Date, betrag: Double)] = [
            (tag("2025-01-01"), 20.00), (tag("2025-02-01"), 20.00),
            (tag("2025-03-01"), 24.00), (tag("2025-04-01"), 24.00),
            (tag("2026-01-01"), 30.00), (tag("2026-02-01"), 30.00),
        ]
        let p = try XCTUnwrap(SubscriptionDetector.preisaenderung(buchungen))
        XCTAssertEqual(p.alt, 24.00, accuracy: 0.001)
        XCTAssertEqual(p.neu, 30.00, accuracy: 0.001)
        XCTAssertEqual(p.seit, tag("2026-01-01"))
        XCTAssertTrue(p.istErhoehung)
    }

    func test_senkungWirdAlsSolcheGemeldet() throws {
        let p = try XCTUnwrap(SubscriptionDetector.preisaenderung([
            (tag("2026-01-01"), 35.00), (tag("2026-02-01"), 28.00), (tag("2026-03-01"), 28.00),
        ]))
        XCTAssertFalse(p.istErhoehung)
        XCTAssertEqual(p.alt, 35.00, accuracy: 0.001)
    }

    /// Eine einzelne Abweichung ist eine Nachzahlung, keine Erhöhung. Als „teurer
    /// geworden" gemeldet wäre sie ein Fehlalarm im Monatsrhythmus.
    func test_einzelneAbweichungIstKeineStufe() {
        XCTAssertNil(SubscriptionDetector.preisaenderung([
            (tag("2026-01-01"), 25.00), (tag("2026-02-01"), 25.00), (tag("2026-03-01"), 80.00),
        ]))
    }

    func test_gleichbleibenderPreisMeldetNichts() {
        XCTAssertNil(SubscriptionDetector.preisaenderung([
            (tag("2026-01-01"), 25.00), (tag("2026-02-01"), 25.00), (tag("2026-03-01"), 25.00),
        ]))
    }

    /// Unter drei Buchungen ist jede Aussage geraten.
    func test_zweiBuchungenReichenNicht() {
        XCTAssertNil(SubscriptionDetector.preisaenderung([
            (tag("2026-01-01"), 20.00), (tag("2026-02-01"), 30.00),
        ]))
    }

    /// Centbeträge sind Rundung oder Gebührenanteil, kein Hinweis wert.
    func test_winzigeAenderungMeldetNichts() {
        XCTAssertNil(SubscriptionDetector.preisaenderung([
            (tag("2026-01-01"), 25.00), (tag("2026-02-01"), 25.10), (tag("2026-03-01"), 25.10),
        ]))
    }

    /// Die Reihenfolge der Eingabe darf nichts ändern — die Buchungen kommen aus der
    /// Datenbank absteigend.
    func test_reihenfolgeEgal() throws {
        let absteigend: [(datum: Date, betrag: Double)] = [
            (tag("2026-03-01"), 30.00), (tag("2026-02-01"), 30.00), (tag("2026-01-01"), 20.00),
        ]
        let p = try XCTUnwrap(SubscriptionDetector.preisaenderung(absteigend))
        XCTAssertEqual(p.alt, 20.00, accuracy: 0.001)
        XCTAssertEqual(p.seit, tag("2026-02-01"))
    }

    // MARK: Gegenprobe an einer zweiten Bank

    /// Dieselbe Regel gegen die Muster einer zweiten Bank. Sie trifft, ohne nachjustiert
    /// zu werden.
    ///
    /// Besonders die Sammelmandate: Bei PayPal oder Amazon trägt ein einziges Mandat viele
    /// Buchungen mit fast ebenso vielen Beträgen. Ohne die Stufenbedingung würde daraus
    /// das größte „Abo" der Liste.
    func test_stufenRegelGegenZweiteBank() {
        func stufen(_ anzahl: Int, _ verschieden: Int) -> Bool {
            // Beträge mit der gewünschten Anzahl Stufen nachbilden.
            let werte = (0..<anzahl).map { Double(10 + ($0 % verschieden)) }
            return SubscriptionDetector.betraegeBildenStufen(werte)
        }
        // Abos: wenige Stufen, viele Buchungen.
        XCTAssertTrue(stufen(12, 3), "drei Preisstufen")
        XCTAssertTrue(stufen(12, 2), "einmal teurer")
        XCTAssertTrue(stufen(10, 1), "unverändert")
        XCTAssertTrue(stufen(8, 1), "unverändert, kürzer")

        // Sammelmandate und Einkäufe: so viele Beträge wie Buchungen.
        XCTAssertFalse(stufen(100, 70), "PayPal: ein Mandat, viele Beträge")
        XCTAssertFalse(stufen(80, 75), "Marktplatz, fast jeder Betrag anders")
        XCTAssertFalse(stufen(9, 9), "Versandhandel")
        XCTAssertFalse(stufen(4, 4), "Baumarkt, vier Einkäufe")
    }

    // MARK: Dauerauftrag, wie die Banken ihn wirklich schreiben

    /// Fünf Schreibweisen, die bei Banken vorkommen.
    ///
    /// Der Dauerauftrag ist der stärkste Beleg, den die Erkennung kennt: Er allein
    /// genügt, wo sonst zwei Buchungen nötig sind. Umso wichtiger, dass keine
    /// Schreibweise durchfällt.
    func test_dauerauftragJeBank() {
        // Sparkasse über die Schnittstelle. Bis heute **nur** über das Wort erkannt:
        // `SWIFT:` ist kein `ISO:`, und 117 stand nicht in der Liste.
        XCTAssertTrue(BookingType.isStandingOrder(code: "SWIFT:STO;GVC:117"))
        XCTAssertTrue(BookingType.isStandingOrder(text: "DAUERAUFTRAG"))

        // Aus dem MoneyMoney-Import, alles in einem Wort. Trifft, weil Ziffern als
        // Wortgrenze zählen.
        XCTAssertTrue(BookingType.isStandingOrder(text: "RINPSTO117997DAUERAUFTRAG"))

        // Commerzbank schreibt die Umsatzart aus.
        XCTAssertTrue(BookingType.isStandingOrder(text: "Dauerauftrag"))

        // Die internationalen Formen.
        XCTAssertTrue(BookingType.isStandingOrder(code: "ISO:PMNT/ICDT/STDO"))
        XCTAssertTrue(BookingType.isStandingOrder(code: "GVC:52"))
    }

    /// Was **kein** Dauerauftrag ist. `SWIFT:` trägt viele Typen, nur einer zählt.
    func test_keinDauerauftrag() {
        XCTAssertFalse(BookingType.isStandingOrder(code: "SWIFT:DDT;GVC:105"), "Lastschrift")
        XCTAssertFalse(BookingType.isStandingOrder(code: "ISO:PMNT/RCDT/ESCT"), "Ueberweisung")
        XCTAssertFalse(BookingType.isStandingOrder(code: "GVC:106"), "Kartenzahlung")
        XCTAssertFalse(BookingType.isStandingOrder(text: "FOLGELASTSCHRIFT"))
        XCTAssertFalse(BookingType.isStandingOrder(text: nil))
    }
}
