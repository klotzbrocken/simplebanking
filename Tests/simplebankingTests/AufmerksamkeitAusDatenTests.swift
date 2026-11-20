import XCTest
@testable import simplebanking

// MARK: - Zwei Karten, die aus den Messungen vom 19.11.2026 kommen
//
// **Preisstufe statt Mittelwert.** Bis 2.3.0 verglich `detectSubscriptionIncrease` die
// jüngste Buchung mit dem Mittelwert der Gruppe. Das meldete eine einmalige Nachzahlung
// als Erhöhung, und nach einer echten Erhöhung feuerte es monatelang weiter, weil der
// Mittelwert langsam nachzieht. Beide Fälle stehen unten als Test.
//
// **Die wenigen Händler.** 80 % des nicht zugeordneten Geldes steckten in 5 von 55
// Händlern. Die Karte verspricht „fünf Regeln statt 55" und darf deshalb nur erscheinen,
// wenn der Satz stimmt.

final class AufmerksamkeitAusDatenTests: XCTestCase {

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.leeren()
    }

    private func buchung(_ betrag: Double,
                         datum: String,
                         empfaenger: String,
                         mandat: String? = nil,
                         iban: String = "DE02120300000000202051")
    -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(
                currency: "EUR",
                amount: String(format: "%.2f", -betrag).replacingOccurrences(of: ".", with: ",")),
            creditor: TransactionsResponse.Party(name: empfaenger, fullName: empfaenger,
                                                 iban: iban, bic: nil),
            debtor: nil, remittanceInformation: ["Beitrag"],
            additionalInformation: mandat == nil ? nil : "FOLGELASTSCHRIFT",
            purposeCode: nil,
            bankTransactionCode: mandat == nil ? nil : "SWIFT:DDT;GVC:105",
            mandateId: mandat, creditorId: mandat == nil ? nil : "DE98ZZZ09999999999")
    }

    /// Eine Lastschriftreihe mit einem Mandat, monatlich, zuletzt auf neuem Niveau.
    private func reihe(alt: Double, neu: Double, neueAnzahl: Int) -> [TransactionsResponse.Transaction] {
        let monate = ["2026-05-03", "2026-06-03", "2026-07-03", "2026-08-03",
                      "2026-09-03", "2026-10-03", "2026-11-03"]
        let betraege = Array(repeating: alt, count: monate.count - neueAnzahl)
            + Array(repeating: neu, count: neueAnzahl)
        return zip(monate, betraege).map {
            buchung($0.1, datum: $0.0, empfaenger: "Versicherung AG", mandat: "M-1")
        }
    }

    // MARK: Preisstufe

    func test_erhoehungWirdGemeldet() {
        let karten = AttentionInboxDetector.detectSubscriptionIncrease(
            history: reihe(alt: 21.48, neu: 33.27, neueAnzahl: 2))

        XCTAssertEqual(karten.count, 1)
        XCTAssertEqual(karten.first?.type, .subscriptionPriceIncrease)
        XCTAssertTrue(karten.first?.detail.contains("33,27") == true, karten.first?.detail ?? "")
        XCTAssertTrue(karten.first?.detail.contains("21,48") == true, karten.first?.detail ?? "")
    }

    /// Der Fehler der alten Regel, Teil eins: Eine einzelne Abweichung ist eine
    /// Nachzahlung und keine Erhöhung. Über dem Mittelwert liegt sie trotzdem.
    func test_einzelneNachzahlungIstKeineErhoehung() {
        XCTAssertTrue(AttentionInboxDetector.detectSubscriptionIncrease(
            history: reihe(alt: 21.48, neu: 60.00, neueAnzahl: 1)).isEmpty)
    }

    /// Der Fehler der alten Regel, Teil zwei: Steht der neue Preis schon lange, ist er
    /// keine Nachricht mehr. Der Mittelwert hinkte hier noch monatelang nach und meldete
    /// jede Folgebuchung erneut.
    func test_langeStehenderPreisMeldetNichtMehr() {
        XCTAssertTrue(AttentionInboxDetector.detectSubscriptionIncrease(
            history: reihe(alt: 21.48, neu: 33.27, neueAnzahl: 7)).isEmpty)
    }

    func test_senkungIstKeinHinweis() {
        XCTAssertTrue(AttentionInboxDetector.detectSubscriptionIncrease(
            history: reihe(alt: 33.27, neu: 21.48, neueAnzahl: 2)).isEmpty)
    }

    /// Ohne Mandat kein Beleg, dass die Gruppe überhaupt ein Vertrag ist, und damit auch
    /// kein Preisvergleich. Siehe `MandatsbelegTests`.
    func test_ohneMandatKeineKarte() {
        let ohne = reihe(alt: 21.48, neu: 33.27, neueAnzahl: 2).map {
            buchung(abs($0.parsedAmount), datum: $0.bookingDate ?? "", empfaenger: "Versicherung AG")
        }
        XCTAssertTrue(AttentionInboxDetector.detectSubscriptionIncrease(history: ohne).isEmpty)
    }

    /// Der Schlüssel trägt den neuen Betrag: Wer eine Stufe wegklickt, soll bei der
    /// nächsten Erhöhung wieder einen Hinweis bekommen.
    func test_snoozeSchluesselHaengtAmBetrag() {
        let a = AttentionInboxDetector.detectSubscriptionIncrease(
            history: reihe(alt: 21.48, neu: 33.27, neueAnzahl: 2)).first?.snoozeKey
        let b = AttentionInboxDetector.detectSubscriptionIncrease(
            history: reihe(alt: 21.48, neu: 39.90, neueAnzahl: 2)).first?.snoozeKey
        XCTAssertNotNil(a)
        XCTAssertNotEqual(a, b)
    }

    // MARK: Die wenigen Händler

    /// Verteilung nach dem Muster der echten Messung: fünf Große, der Rest Kleinvieh.
    private func unbekannte(grosse: [Double], kleine: Int) -> [TransactionsResponse.Transaction] {
        var alle: [TransactionsResponse.Transaction] = []
        for (i, betrag) in grosse.enumerated() {
            alle.append(buchung(betrag, datum: "2026-11-0\(i + 1)",
                                empfaenger: "Zahlungsempfaenger G\(i)",
                                iban: "DE021203000000002020\(50 + i)"))
        }
        for i in 0..<kleine {
            alle.append(buchung(3.00, datum: "2026-10-01",
                                empfaenger: "Zahlungsempfaenger K\(i)",
                                iban: "DE021203000000002021\(10 + i)"))
        }
        return alle
    }

    /// Genannt werden so wenige wie nötig, nicht fünf um jeden Preis: Hier reichen vier
    /// Händler für 86 % des unbekannten Geldes, also endet die Aufzählung dort.
    func test_soWenigeHaendlerWieNoetig() {
        let karten = AttentionInboxDetector.detectUnknownMerchants(
            history: unbekannte(grosse: [300, 200, 150, 120, 100], kleine: 10))

        XCTAssertEqual(karten.count, 1)
        XCTAssertEqual(karten.first?.type, .unknownMerchants)
        XCTAssertTrue(karten.first?.title.hasPrefix("4 Händler") == true, karten.first?.title ?? "")
    }

    /// Die Obergrenze: Auch wenn fünf nicht reichen, bleibt die Aufzählung bei fünf.
    func test_hoechstensFuenf() {
        let karten = AttentionInboxDetector.detectUnknownMerchants(
            history: unbekannte(grosse: [200, 190, 180, 170, 160], kleine: 30))

        XCTAssertEqual(karten.count, 1)
        XCTAssertTrue(karten.first?.title.hasPrefix("5 Händler") == true, karten.first?.title ?? "")
    }

    /// Unter acht Händlern ordnet man ohnehin alle zu, da hilft kein Hinweis.
    func test_wenigeHaendlerKeineKarte() {
        XCTAssertTrue(AttentionInboxDetector.detectUnknownMerchants(
            history: unbekannte(grosse: [300, 200, 150], kleine: 2)).isEmpty)
    }

    /// Breit verteiltes Geld: Die fünf Größten tragen weniger als die Hälfte, also wäre
    /// das Versprechen „zuordnen und fertig" falsch.
    func test_breitVerteiltKeineKarte() {
        XCTAssertTrue(AttentionInboxDetector.detectUnknownMerchants(
            history: unbekannte(grosse: [20, 20, 20, 20, 20], kleine: 60)).isEmpty)
    }

    func test_kleinbetraegeKeineKarte() {
        XCTAssertTrue(AttentionInboxDetector.detectUnknownMerchants(
            history: unbekannte(grosse: [5, 4, 3, 2, 1], kleine: 5)).isEmpty)
    }

    /// Einnahmen haben in dieser Karte nichts zu suchen.
    func test_einnahmenZaehlenNicht() {
        let einnahmen = (0..<10).map { i in
            TransactionsResponse.Transaction(
                bookingDate: "2026-11-01", valueDate: "2026-11-01", status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "250,00"),
                creditor: nil,
                debtor: TransactionsResponse.Party(name: "Quelle \(i)", fullName: "Quelle \(i)",
                                                   iban: "DE021203000000002030\(i)", bic: nil),
                remittanceInformation: ["Gutschrift"], additionalInformation: nil, purposeCode: nil)
        }
        XCTAssertTrue(AttentionInboxDetector.detectUnknownMerchants(history: einnahmen).isEmpty)
    }
}

// MARK: - „Gelesen" vergisst wieder
//
// Gemessen am 19.11.2026 an einem echten Konto: 15 weggeklickte Schlüssel, alle
// dauerhaft, darunter `cat-spike:Mobilitaet`. Der Kommentar am Quelltext behauptete
// schon „persists until midnight next day", der Code hielt sich nicht daran.

final class AufmerksamkeitSnoozeTests: XCTestCase {

    private func datum(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.timeZone = TimeZone.current
        return f.date(from: s)!
    }

    /// Weggeklickt am Donnerstagmittag, zurück am Samstag um null Uhr.
    func test_verfallAmEndeDesFolgetages() {
        let verfall = AttentionSnooze.verfall(ab: datum("2026-11-19 12:00"))
        XCTAssertEqual(verfall, datum("2026-11-21 00:00"))
    }

    /// Nicht die nächste Mitternacht: Ein Klick um 23:50 soll nicht zehn Minuten
    /// später dieselbe Karte wieder zeigen.
    func test_spaeterKlickBleibtEinenGanzenTagStill() {
        let verfall = AttentionSnooze.verfall(ab: datum("2026-11-19 23:50"))
        XCTAssertGreaterThan(verfall.timeIntervalSince(datum("2026-11-19 23:50")), 86_400)
    }

    func test_gueltigeFallenMitDerZeitWeg() {
        let jetzt = datum("2026-11-19 12:00")
        let stand = AttentionSnooze.ergaenzt([:], um: ["cat-spike:Mobilitaet"], jetzt: jetzt)

        XCTAssertEqual(AttentionSnooze.gueltige(stand, jetzt: jetzt), ["cat-spike:Mobilitaet"])
        XCTAssertEqual(AttentionSnooze.gueltige(stand, jetzt: datum("2026-11-20 23:00")),
                       ["cat-spike:Mobilitaet"], "am Folgetag noch still")
        XCTAssertTrue(AttentionSnooze.gueltige(stand, jetzt: datum("2026-11-21 00:01")).isEmpty,
                      "danach kommt die Karte zurueck")
    }

    /// Ein zweiter Klick verlängert nicht die alten Schlüssel, er räumt sie auf.
    func test_ergaenzenRaeumtAbgelaufeneWeg() {
        let alt = AttentionSnooze.ergaenzt([:], um: ["alt"], jetzt: datum("2026-11-01 12:00"))
        let neu = AttentionSnooze.ergaenzt(alt, um: ["neu"], jetzt: datum("2026-11-19 12:00"))

        XCTAssertEqual(Set(neu.keys), ["neu"])
    }
}

// MARK: - Eine Buchung, eine Karte
//
// Gemeldet am 19.11.2026 aus dem laufenden Programm: Telekom stand als „Neue
// Lastschrift" **und** als „Erster Einkauf" nebeneinander, 6,96 EUR, 18.11., beide
// Male dieselbe Buchung. Bei fünf Plätzen kostet das einen anderen Hinweis.

final class AufmerksamkeitEntdopplungTests: XCTestCase {

    private func lastschrift(_ name: String, iban: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: "2026-11-18", valueDate: "2026-11-18", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-6,96"),
            creditor: TransactionsResponse.Party(name: name, fullName: name, iban: iban, bic: nil),
            debtor: nil, remittanceInformation: ["Rechnung"],
            additionalInformation: "SEPA LASTSCHRIFT", purposeCode: nil)
    }

    func test_neuerHaendlerSchweigtWennDieLastschriftSchonMeldet() {
        let tx = lastschrift("Telekom", iban: "DE07512108001095000911")

        let ohne = AttentionInboxDetector.detectNewMerchant(recent: [tx], knownMerchants: [])
        XCTAssertEqual(ohne.count, 1, "ohne Entdopplung meldet er")

        let mit = AttentionInboxDetector.detectNewMerchant(
            recent: [tx], knownMerchants: [], bereitsGemeldet: ["Telekom"])
        XCTAssertTrue(mit.isEmpty)
    }

    /// Ein anderer Händler bleibt unberührt.
    func test_andereHaendlerMeldenWeiter() {
        let karten = AttentionInboxDetector.detectNewMerchant(
            recent: [lastschrift("Anthropic", iban: "DE02120300000000202051")],
            knownMerchants: [], bereitsGemeldet: ["Telekom"])
        XCTAssertEqual(karten.count, 1)
        XCTAssertEqual(karten.first?.merchants, ["Anthropic"])
    }
}
