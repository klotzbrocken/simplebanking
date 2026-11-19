import XCTest
@testable import simplebanking

// MARK: - Das SEPA-Mandat als Beleg einer Wiederkehr
//
// Gemessen am 19.11.2026: Von 110 frisch abgerufenen SEPA-Lastschriften der Sparkasse
// tragen **110** eine Mandatsreferenz und eine Gläubiger-ID, bei C24 4 von 4.
// Kartenzahlungen laufen über denselben Buchungsschlüssel (`GVC:106`), haben aber
// keines — richtig so.
//
// **Das Mandat gruppiert nicht, es belegt.** Eine Umstellung des Gruppenschlüssels
// zerrisse nach dem Update jeden Posten in zwei: Vor der Umstellung gespeicherte
// Buchungen tragen kein Mandat, frisch abgerufene schon, und das Feld kommt nur über
// einen neuen Abruf, also rund 90 Tage tief. Gemessen: vier doppelte Posten an einem
// Konto, und ein Sammeleintrag aus 23 fremden Buchungen, sobald mandatlose Zeilen ein
// Mandat erben durften.
//
// Wozu es dann gut ist: Es macht eine **Preiserhöhung** unschädlich. Ohne das Mandat
// entwertet die Betragsabweichung die Gruppe, und genau die will man sehen. Im
// 2-Jahres-Export haben 17 von 28 wiederkehrenden Mandaten den Betrag geändert, zwei
// Krankenversicherungen um 55 % und 64 %.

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
            lastschrift(21.48, mandat: "M-1"), lastschrift(21.48, mandat: "M-1"),
            lastschrift(33.27, mandat: "M-1"), lastschrift(33.27, mandat: "M-1"),
        ]))
    }

    /// Zwei Verträge beim selben Anbieter sind nicht ein Abo.
    func test_zweiMandateBelegenNichts() {
        XCTAssertFalse(SubscriptionDetector.istMandatsgruppe([
            lastschrift(6.99, mandat: "M-1"), lastschrift(6.99, mandat: "M-2"),
        ]))
    }

    func test_ohneMandatKeinBeleg() {
        XCTAssertFalse(SubscriptionDetector.istMandatsgruppe([
            lastschrift(25, mandat: nil), lastschrift(25, mandat: nil),
        ]))
    }

    // MARK: Stufen statt beliebiger Beträge

    /// Die Zahlen stammen aus echten Gruppen vom 19.11.2026.
    func test_stufenErkennung() {
        // Versicherung über zwei Jahre: 27 Buchungen, drei Beträge.
        let versicherung = Array(repeating: 21.48, count: 12)
            + Array(repeating: 25.90, count: 9) + Array(repeating: 33.27, count: 6)
        XCTAssertTrue(SubscriptionDetector.betraegeBildenStufen(versicherung))

        // Mobilfunk, eine Erhöhung in vier Buchungen.
        XCTAssertTrue(SubscriptionDetector.betraegeBildenStufen([6.99, 6.99, 9.99, 9.99]))

        // Die Sammelposten, die das Mandat sonst hereinholte.
        XCTAssertFalse(SubscriptionDetector.betraegeBildenStufen([4.90, 17.30, 61.20, 44.73, 9.00]),
                       "BahnCard: fuenf Buchungen, fuenf Betraege")
        XCTAssertFalse(SubscriptionDetector.betraegeBildenStufen([195.72, 4.99, 14.71, 23.99]),
                       "PayPal: vier Buchungen, vier Betraege")
    }

    /// Unter vier Buchungen taugt die Quote nicht, dort zählt die reine Anzahl.
    func test_kurzeGruppen() {
        XCTAssertTrue(SubscriptionDetector.betraegeBildenStufen([25.00, 25.00]))
        XCTAssertTrue(SubscriptionDetector.betraegeBildenStufen([21.48, 33.27]))
        XCTAssertFalse(SubscriptionDetector.betraegeBildenStufen([12.90, 48.10, 7.00]))
    }

    /// Ein Mandat mit beliebigen Beträgen belegt nichts — sonst holt es genau die
    /// Sammelposten herein, die es draußen halten soll.
    func test_mandatMitBeliebigenBetraegenBelegtNichts() {
        XCTAssertFalse(SubscriptionDetector.istMandatsgruppe([
            lastschrift(195.72, mandat: "M-1"), lastschrift(4.99, mandat: "M-1"),
            lastschrift(14.71, mandat: "M-1"), lastschrift(23.99, mandat: "M-1"),
        ]))
    }

    // MARK: Preisstufe

    private func tag(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        return f.date(from: s)!
    }

    /// Der Fall aus dem 2-Jahres-Export: drei Niveaus über zwei Jahre, gemeldet wird
    /// das jüngste.
    func test_juengsteStufeWirdGemeldet() throws {
        let buchungen: [(datum: Date, betrag: Double)] = [
            (tag("2025-01-01"), 21.48), (tag("2025-02-01"), 21.48),
            (tag("2025-03-01"), 25.90), (tag("2025-04-01"), 25.90),
            (tag("2026-01-01"), 33.27), (tag("2026-02-01"), 33.27),
        ]
        let p = try XCTUnwrap(SubscriptionDetector.preisaenderung(buchungen))
        XCTAssertEqual(p.alt, 25.90, accuracy: 0.001)
        XCTAssertEqual(p.neu, 33.27, accuracy: 0.001)
        XCTAssertEqual(p.seit, tag("2026-01-01"))
        XCTAssertTrue(p.istErhoehung)
    }

    func test_senkungWirdAlsSolcheGemeldet() throws {
        let p = try XCTUnwrap(SubscriptionDetector.preisaenderung([
            (tag("2026-01-01"), 35.08), (tag("2026-02-01"), 29.99), (tag("2026-03-01"), 29.99),
        ]))
        XCTAssertFalse(p.istErhoehung)
        XCTAssertEqual(p.alt, 35.08, accuracy: 0.001)
    }

    /// Eine einzelne Abweichung ist eine Nachzahlung, keine Erhöhung. Als „teurer
    /// geworden" gemeldet wäre sie ein Fehlalarm im Monatsrhythmus.
    func test_einzelneAbweichungIstKeineStufe() {
        XCTAssertNil(SubscriptionDetector.preisaenderung([
            (tag("2026-01-01"), 25.00), (tag("2026-02-01"), 25.00), (tag("2026-03-01"), 81.40),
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
            (tag("2026-01-01"), 21.48), (tag("2026-02-01"), 33.27),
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
            (tag("2026-03-01"), 33.27), (tag("2026-02-01"), 33.27), (tag("2026-01-01"), 21.48),
        ]
        let p = try XCTUnwrap(SubscriptionDetector.preisaenderung(absteigend))
        XCTAssertEqual(p.alt, 21.48, accuracy: 0.001)
        XCTAssertEqual(p.seit, tag("2026-02-01"))
    }

    // MARK: Gegenprobe an einer zweiten Bank

    /// Dieselbe Regel gegen 9 Mandatsgruppen aus einem Commerzbank-Export
    /// (11 Monate, 287 Lastschriften, 26 Mandate). Kalibriert war sie an fünf Gruppen
    /// einer Sparkasse — hier trifft sie, ohne nachjustiert zu werden.
    ///
    /// Besonders die ersten beiden Zeilen: Ein einziges Mandat trägt bei PayPal 120
    /// Buchungen mit 80 verschiedenen Beträgen, bei Amazon 85 mit 81. Ohne die
    /// Stufenbedingung wäre daraus das größte „Abo" der Liste geworden.
    func test_stufenRegelGegenZweiteBank() {
        func stufen(_ anzahl: Int, _ verschieden: Int) -> Bool {
            // Beträge mit der gemessenen Anzahl Stufen nachbilden.
            let werte = (0..<anzahl).map { Double(10 + ($0 % verschieden)) }
            return SubscriptionDetector.betraegeBildenStufen(werte)
        }
        // Abos: wenige Stufen, viele Buchungen.
        XCTAssertTrue(stufen(11, 3), "Alarmanlage, 3 Preisstufen")
        XCTAssertTrue(stufen(11, 2), "Künstlersozialkasse, 847,71 -> 957,32")
        XCTAssertTrue(stufen(10, 2), "Strom, 70,00 -> 92,00")
        XCTAssertTrue(stufen(10, 1), "Mobilfunk, unverändert")
        XCTAssertTrue(stufen(7, 1), "Rentenversicherung")

        // Sammelmandate und Einkäufe: so viele Beträge wie Buchungen.
        XCTAssertFalse(stufen(120, 80), "PayPal: ein Mandat, 80 Beträge")
        XCTAssertFalse(stufen(85, 81), "Amazon Payments")
        XCTAssertFalse(stufen(8, 8), "Amazon EU")
        XCTAssertFalse(stufen(4, 4), "Baumarkt, vier Einkäufe")
    }

    // MARK: Dauerauftrag, wie die Banken ihn wirklich schreiben

    /// Alle fünf Formen stammen aus echten Daten vom 19.11.2026.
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
