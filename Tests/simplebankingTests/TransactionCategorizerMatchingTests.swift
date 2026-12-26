import XCTest
@testable import simplebanking

// MARK: - Keyword-Matching des Kategorisierers
//
// Regression: Die Regeln matchten Keywords mit blankem `contains`. Kurze Marken-Tokens
// zündeten dadurch mitten in längeren Wörtern — eine PayPal-Lastschrift mit
// Verwendungszweck „J.P. Morgan Mobility Payments Solutions" landete als Baumarkt-
// Einkauf (OBI) in Shopping. Da `normalize()` zusätzlich Diakritika faltet, traf
// „uber" außerdem jedes „Überweisung".

final class TransactionCategorizerMatchingTests: XCTestCase {

    // MARK: Ganzes Wort (Marken, kurze Abkürzungen)

    func test_asWord_rejectsSubstringInsideWord() {
        // Der gemeldete Fall.
        XCTAssertFalse(WordMatch.asWord(
            "2345678912345/. j.p. morgan mobility payments solutions s.a", "obi"))
        // Umlaut-Faltung: „Überweisung" → „uberweisung".
        XCTAssertFalse(WordMatch.asWord("dauerauftrag uberweisung", "uber"))
        XCTAssertFalse(WordMatch.asWord("sublime text lizenz", "lime"))
        XCTAssertFalse(WordMatch.asWord("thunderbolt kabel", "bolt"))
        XCTAssertFalse(WordMatch.asWord("google groups", "ups"))
        XCTAssertFalse(WordMatch.asWord("neon software gmbh", "eon"))
    }

    func test_asWord_stillMatchesRealBrands() {
        XCTAssertTrue(WordMatch.asWord("obi markt musterstadt", "obi"))
        XCTAssertTrue(WordMatch.asWord("obi-markt musterstadt", "obi"))
        XCTAssertTrue(WordMatch.asWord("fahrt mit uber", "uber"))
        XCTAssertTrue(WordMatch.asWord("ups paketdienst", "ups"))
        // Ziffern sind keine Buchstaben → weiterhin Wortgrenze.
        XCTAssertTrue(WordMatch.asWord("obi1234 filiale", "obi"))
    }

    /// Marken mit Satzzeichen am Rand dürfen an der Grenzprüfung nicht scheitern.
    func test_asWord_punctuationEdgedNeedles() {
        XCTAssertTrue(WordMatch.asWord("rtl+premium abo", "rtl+"))
        XCTAssertTrue(WordMatch.asWord("h&m sagt danke", "h&m"))
        XCTAssertTrue(WordMatch.asWord("e.on energie deutschland", "e.on"))
    }

    // MARK: Wortanfang (deutsche Komposita)

    func test_atWordStart_allowsCompounds() {
        XCTAssertTrue(WordMatch.atWordStart("versicherungsbeitrag q3", "versicherung"))
        XCTAssertTrue(WordMatch.atWordStart("mietzahlung juli", "miet"))
        XCTAssertTrue(WordMatch.atWordStart("tankstelle jet 24h", "tankstelle"))
        XCTAssertTrue(WordMatch.atWordStart("stromabschlag august", "strom"))
    }

    func test_atWordStart_rejectsMidWord() {
        XCTAssertFalse(WordMatch.atWordStart("hochstromleitung", "strom"))
    }

    func test_emptyNeedle() {
        XCTAssertFalse(WordMatch.asWord("irgendwas", ""))
        XCTAssertFalse(WordMatch.atWordStart("irgendwas", ""))
    }

    // MARK: End-to-End über die echten Regeln aus categories_de.json

    func test_paypalMobilityIsNotShopping() {
        let category = kategorie(-12.34, "PayPal Europe S.a.r.l. et Cie S.C.A",
                                 "2345678912345/. J.P. Morgan Mobility Payments Solutions S.A, "
                                     + "Ihr Einkauf bei J.P. Morgan Mobility Payments Solutions S.A")
        XCTAssertNotEqual(category, .shopping, "obi darf nicht in Mobility zuenden")
    }

    func test_realObiBookingStillLandsInShopping() {
        let category = kategorie(-50, "OBI Markt GmbH & Co. Deutschland KG", "OBI Markt Musterstadt")
        XCTAssertEqual(category, .shopping)
    }

    // MARK: Erstattungen

    private func eingang(_ absender: String, _ zweck: String) -> TransactionCategory {
        kategorie(16.99, absender, zweck, buchungstext: "Überweisung")
    }

    private func kategorie(_ betrag: Double, _ gegenseite: String, _ zweck: String, buchungstext: String? = nil) -> TransactionCategory {
        let seite = TransactionsResponse.Party(name: gegenseite, iban: nil, bic: nil)
        return TransactionCategorizer.neu(TransactionsResponse.Transaction(
            bookingDate: "2026-12-01", valueDate: nil, status: "booked", endToEndId: nil,
            amount: .init(currency: "EUR", amount: "\(betrag)"), creditor: betrag < 0 ? seite : nil, debtor: betrag < 0 ? nil : seite,
            remittanceInformation: [zweck], additionalInformation: buchungstext, purposeCode: nil))
    }

    /// Community-Meldung vom 18.12.2026: Amazon-Rückerstattungen landeten unter Einkommen.
    func test_amazonErstattungIstKeinEinkommen() {
        XCTAssertEqual(eingang("Amazon Payments", "123-1234567-1234567 AMZN Mktp DE ABC123DEF456"), .shopping)
    }

    func test_gehaltVomHaendlerIstGehalt() {
        XCTAssertEqual(eingang("Amazon Deutschland Services GmbH", "Lohn/Gehalt 12/2026"), .gehalt)
    }

    func test_gewoehnlicherEingangBleibtEinkommen() {
        XCTAssertEqual(eingang("Max Mustermann", "Danke fürs Auslegen"), .einkommen)
    }
}
