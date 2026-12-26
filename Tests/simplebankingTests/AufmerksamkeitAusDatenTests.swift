import XCTest
@testable import simplebanking

// MARK: - Preisstufe und die wenigen Händler
//
// **Preisstufe statt Mittelwert.** Bis 2.3.0 verglich `detectSubscriptionIncrease` die
// jüngste Buchung mit dem Mittelwert der Gruppe. Das meldete eine einmalige Nachzahlung
// als Erhöhung, und nach einer echten Erhöhung feuerte es monatelang weiter, weil der
// Mittelwert langsam nachzieht. Beide Fälle stehen unten als Test.
//
// **Die wenigen Händler.** Das nicht zugeordnete Geld steckt meist bei wenigen Händlern.
// Die Karte verspricht „wenige Regeln genügen" und darf deshalb nur erscheinen, wenn der
// Satz stimmt.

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

    private func hinweise(_ history: [TransactionsResponse.Transaction]) -> [AttentionCard] {
        let heute = AbosForecast.parseDate("2026-11-10")!
        return AttentionInboxDetector.detectSubscriptionIncrease(SubscriptionDetector.detect(in: history, jetzt: heute), now: heute)
    }

    func test_erhoehungWirdGemeldet() {
        let karten = hinweise(reihe(alt: 20, neu: 30, neueAnzahl: 2))

        XCTAssertEqual(karten.count, 1)
        XCTAssertEqual(karten.first?.type, .subscriptionPriceIncrease)
        XCTAssertTrue(karten.first?.detail.contains("30,00") == true, karten.first?.detail ?? "")
        XCTAssertTrue(karten.first?.detail.contains("20,00") == true, karten.first?.detail ?? "")
    }

    /// Der Fehler der alten Regel, Teil eins: Eine einzelne Abweichung ist eine
    /// Nachzahlung und keine Erhöhung. Über dem Mittelwert liegt sie trotzdem.
    func test_einzelneNachzahlungIstKeineErhoehung() {
        XCTAssertTrue(hinweise(reihe(alt: 20, neu: 60, neueAnzahl: 1)).isEmpty)
    }

    /// Der Fehler der alten Regel, Teil zwei: Nach der dritten Abbuchung ist der neue Preis
    /// keine Nachricht mehr. Der Mittelwert hinkte hier noch monatelang nach und meldete
    /// jede Folgebuchung erneut.
    func test_langeStehenderPreisMeldetNichtMehr() {
        XCTAssertTrue(hinweise(reihe(alt: 20, neu: 30, neueAnzahl: 3)).isEmpty)
    }

    /// Abgelehnt bleibt abgelehnt.
    func test_ausgeblendeterVertragMeldetNichts() throws {
        let davor = UserDefaults.standard.string(forKey: RecurringAssignments.storageKey)
        defer { UserDefaults.standard.set(davor, forKey: RecurringAssignments.storageKey) }
        let reihe = reihe(alt: 20, neu: 30, neueAnzahl: 2), id = try XCTUnwrap(SubscriptionDetector.detect(in: reihe, jetzt: AbosForecast.parseDate("2026-11-10")!).first?.id)
        RecurringAssignments().setting(id) { $0.state = .excluded }.save()
        XCTAssertTrue(hinweise(reihe).isEmpty)
    }

    func test_senkungIstKeinHinweis() {
        XCTAssertTrue(hinweise(reihe(alt: 30, neu: 20, neueAnzahl: 2)).isEmpty)
    }

    /// Ohne Mandat kein Beleg, dass die Gruppe überhaupt ein Vertrag ist, und damit auch
    /// kein Preisvergleich. Siehe `MandatsbelegTests`.
    func test_ohneMandatKeineKarte() {
        let ohne = reihe(alt: 20, neu: 30, neueAnzahl: 2).map {
            buchung(abs($0.parsedAmount), datum: $0.bookingDate ?? "", empfaenger: "Versicherung AG")
        }
        XCTAssertTrue(hinweise(ohne).isEmpty)
    }

    /// Der Schlüssel trägt den neuen Betrag: Wer eine Stufe wegklickt, soll bei der
    /// nächsten Erhöhung wieder einen Hinweis bekommen.
    func test_snoozeSchluesselHaengtAmBetrag() {
        let a = hinweise(reihe(alt: 20, neu: 30, neueAnzahl: 2)).first?.snoozeKey
        let b = hinweise(reihe(alt: 20, neu: 40, neueAnzahl: 2)).first?.snoozeKey
        XCTAssertNotNil(a)
        XCTAssertNotEqual(a, b)
    }

    // MARK: Händler ohne sichere Kategorie

    /// Je Händler zwei Einkäufe mit Karte, die niemand kennt. Wer gefragt wird, prüft `FragerundeTests`.
    private func unbekannte(_ anzahl: Int) -> [TransactionsResponse.Transaction] {
        (0..<anzahl).flatMap { i in ["2026-10-01", "2026-11-01"].map { buchung(12, datum: $0, empfaenger: "Zahlungsempfaenger G\(i)") } }
    }

    func test_eineKarteFuerDieFragerunde() throws {
        let karte = try XCTUnwrap(AttentionInboxDetector.detectUnknownMerchants(unbekannte(12)).first)
        XCTAssertEqual(karte.type, .unknownMerchants)
        XCTAssertTrue(karte.title.hasPrefix("10 Händler"), karte.title)
        XCTAssertTrue(karte.body.contains("20 Buchungen"), karte.body)
        XCTAssertFalse(karte.body.contains("Zahlungsempfaenger"), "keine Namen: Darunter kann Heikles sein")
        // Der Schlüssel hängt an keinem Händler, sonst käme eine stumm geschaltete Karte mit dem nächsten wieder.
        XCTAssertEqual(AttentionInboxDetector.detectUnknownMerchants(unbekannte(6)).first?.snoozeKey, karte.snoozeKey)
        XCTAssertTrue(AttentionInboxDetector.detectUnknownMerchants(unbekannte(4)).isEmpty)
    }
}

// MARK: - „Gelesen" vergisst wieder
//
// Weggeklickte Schlüssel blieben dauerhaft weg. Der Kommentar am Quelltext behauptete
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
        let still = AttentionSnooze.ergaenzt([:], um: ["einzeln"], tage: 7, jetzt: datum("2026-11-19 12:00"))
        XCTAssertEqual(AttentionSnooze.gueltige(still, jetzt: datum("2026-11-26 11:00")), ["einzeln"])
        XCTAssertTrue(AttentionSnooze.gueltige(still, jetzt: datum("2026-11-26 13:00")).isEmpty)

        XCTAssertEqual(Set(neu.keys), ["neu"])
    }
}

// MARK: - Eine Buchung, eine Karte
//
// Gemeldet am 19.11.2026: Derselbe Anbieter stand als „Neue Lastschrift" **und** als
// „Erster Einkauf" nebeneinander, beide Male dieselbe Buchung. Bei fünf Plätzen kostet
// das einen anderen Hinweis.

final class AufmerksamkeitEntdopplungTests: XCTestCase {

    private func lastschrift(_ name: String, iban: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: "2026-11-10", valueDate: "2026-11-10", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-12,34"),
            creditor: TransactionsResponse.Party(name: name, fullName: name, iban: iban, bic: nil),
            debtor: nil, remittanceInformation: ["Rechnung"],
            additionalInformation: "SEPA LASTSCHRIFT", purposeCode: nil)
    }

    func test_neuerHaendlerSchweigtWennDieLastschriftSchonMeldet() {
        let tx = lastschrift("Telekom", iban: "DE74512108004321987654")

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
