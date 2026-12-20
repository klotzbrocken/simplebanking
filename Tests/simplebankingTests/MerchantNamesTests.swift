import XCTest
@testable import simplebanking

final class MerchantNamesTests: XCTestCase {
    private func text(_ raw: String, _ ultimate: String? = nil) -> String? { MerchantNames.fragment(raw: raw, ultimate: ultimate)?.text }
    private func key(_ raw: String, _ ultimate: String? = nil) -> String? { MerchantNames.fragment(raw: raw, ultimate: ultimate)?.key }

    // A08 bis A10
    func testKartenkauf() {
        func karte(_ zeilen: String..., raw: String = "Muster Frischmarkt", bunq: Bool = false) -> Bool {
            MerchantNames.isCardPurchase(raw: raw, purpose: zeilen, bunqCard: bunq)
        }
        for z in ["Debitk. 1", "12345Kartenzahlung", "GIROCARD", "kontaktlos bezahlt", "Debit Mastercard 12"] { XCTAssertTrue(karte(z), z) }
        XCTAssertTrue(karte("Karten", "zahlung vom 3."), "Banken brechen mitten im Wort um")
        for z in ["", "Danke", "keine Kartenzahlung", "Kartenzahlung Storno", "Debitk. SEPA-Lastschrift", "Kartenzahlung Überweisung",
                  "Geldautomat girocard", "Kartenprüfung card payment"] { XCTAssertFalse(karte(z), z) }
        XCTAssertFalse(karte("Kartenzahlung", "Lastsch", "rift"))
        XCTAssertTrue(karte(raw: "CRV*Muster Frischmarkt"))
        XCTAssertFalse(karte(raw: "CRV*"), "Dahinter muss ein Name stehen")
        XCTAssertFalse(karte(raw: "Muster CRV*Markt"))
        XCTAssertTrue(karte("Muster Frischmarkt Musterstadt am Main, DE\n", bunq: true))
        for z in ["Muster Frischmarkt , DE", "Muster Frischmarkt, DE", "Rechnung Musterstadt, DE"] { XCTAssertFalse(karte(z, bunq: true), z) }
        XCTAssertFalse(karte("Muster Frischmarkt Musterstadt, DE"))
    }

    // A04, A05, A12, A13, T03, T04
    func testHaendlertext() {
        XCTAssertEqual(text("CRV*Beispiel Stadtmet"), "Beispiel Stadtmet")
        XCTAssertEqual(text("CRV.Beispiel  Stadtmet Amsterdam     NL"), "Beispiel Stadtmet")
        XCTAssertEqual(text("Cafe Amsterdam"), "Cafe Amsterdam")
        XCTAssertEqual(text("Adyen N.V.", "Muster Frischmarkt"), "Muster Frischmarkt")
        XCTAssertEqual(MerchantNames.fragment(raw: "Adyen N.V.", ultimate: "Muster Frischmarkt")?.via, "Adyen")
        XCTAssertNil(text("PayPal Europe"))
        XCTAssertNil(text("Adyen N.V.", "Adyen"))
        XCTAssertEqual(text("Nexita Moden"), "Nexita Moden", "nur an Wortgrenzen")
        XCTAssertEqual(text("Muster Frischmarkt//Musterstadt/DE"), "Muster Frischmarkt")
        XCTAssertEqual(text("CRV*Kaffee/Kuchen Muster"), "Kaffee/Kuchen Muster")
        XCTAssertEqual(text("Muster Frischmarkt 12345 GIR 12345678"), "Muster Frischmarkt")
        XCTAssertEqual(text("7eleven Muster"), "7eleven Muster")
        XCTAssertNotEqual(key("Blume 2000"), key("Blume 2001"))
        let genau = String(repeating: "ab ", count: 85) + "c"
        XCTAssertEqual(genau.utf8.count, 256)
        XCTAssertNotNil(text(genau))
        XCTAssertNil(text(genau + "d"), "nie passend kürzen")
    }

    // A14, A15, T10
    func testSchluesselTrenntAlles() {
        XCTAssertEqual(key("MUSTER  Bäckerei"), key("Muster Ba\u{308}ckerei"))
        for (a, b) in [("Muster Bäckerei", "Muster Baeckerei"), ("Muster Laden", "Musterl Aden"), ("Beispiel Stadtmet", "Beispiel Stadtmetz"),
                       ("Muster & Sohn", "Muster Sohn"), ("CRV*Muster Laden", "Muster Laden")] { XCTAssertNotEqual(key(a), key(b), a) }
    }

    // A06, A07, A11
    func testNurUnterscheidbaresWirdGemerkt() {
        for t in ["Restaurant", "Restaurant Bar", "Restaurant Köln", "Hotel 12", "Frankfurt am Main", "Musterstr. 12", "Am Musterweg 3a",
                  "12345 Musterstadt", "laden@example.com", "TX123456", "123456789", "unbekannt", "nicht angegeben", "Issuer 1234",
                  "B?ckerei Muster", "M\u{FFFD}ller Muster", "Laden", "Mu St", "Abcde", String(repeating: "x", count: 161)] {
            XCTAssertFalse(MerchantNames.isSpecific(t), t)
        }
        for t in ["Beispiel Stadtmet", "Restaurant Musterhof", "7eleven", "25hours", "Blume 2000", "Abcdef", "Muster Berlin",
                  String(repeating: "x", count: 160)] { XCTAssertTrue(MerchantNames.isSpecific(t), t) }
    }

    // A20 bis A22
    func testEingabe() throws {
        XCTAssertEqual(try MerchantNames.check("  Müller's „Eck“ ").get(), "Müller's „Eck“")
        for (t, p) in [("", MerchantNames.Problem.empty), ("   ", .empty), (" .,- ", .symbols), ("a\nb", .control), ("a\u{202E}b", .control),
                       ("a\tb", .control), (String(repeating: "ü", count: 128) + "a", .long)] {
            XCTAssertThrowsError(try MerchantNames.check(t).get(), t) { XCTAssertEqual($0 as? MerchantNames.Problem, p) }
        }
        XCTAssertNoThrow(try MerchantNames.check(String(repeating: "ü", count: 128)).get())
    }

    // A46, A48, A50, A51 und die Grenzen aus L04
    func testHinweise() throws {
        func f(_ t: String) throws -> MerchantFragment { try XCTUnwrap(MerchantNames.fragment(raw: t)) }
        func hinweis(_ kurz: String, _ lang: String...) throws -> String? {
            var m = MerchantMemory()
            for l in lang { m.learn(previous: try f(kurz), booked: try f(l)) }
            return m.hint(for: try f(kurz))
        }
        XCTAssertEqual(try hinweis("Beispiel Stadtmet", "Beispiel Stadtmetzgerei"), "Beispiel Stadtmetzgerei")
        XCTAssertEqual(try hinweis("Beispiel Stadtmet", "Beispiel Stadtmetzgerei", "BEISPIEL Stadtmetzgerei"), "Beispiel Stadtmetzgerei")
        XCTAssertNil(try hinweis("Beispiel Stadtmet", "Beispiel Stadtmetzgerei", "Beispiel Stadtmetzger", "Beispiel Stadtmetzgerei"))
        for (a, b) in [("Beispiel Laden", "Beispiel Laden Musterstadt"), ("Beispiel Laden Gmb", "Beispiel Laden GmbH"), ("Beispiel Laden", "Beispiel Laden2"),
                       ("Beispiel St", "Beispiel Stadt"), ("Beispiel Stadtmet", "CRV*Beispiel Stadtmetzgerei"), ("Muster Lad", "Muster Laden")] {
            XCTAssertNil(try hinweis(a, b), a)
        }
        XCTAssertNotNil(try hinweis("Musters Lade", "Musters Laden"), "elf Zeichen")
        XCTAssertNotNil(try hinweis("Beispiel Stadt", "Beispiel Stadt" + String(repeating: "x", count: 16)))
        XCTAssertNil(try hinweis("Beispiel Stadt", "Beispiel Stadt" + String(repeating: "x", count: 17)))
        var m = MerchantMemory()
        let kurz = try f("Beispiel Stadtmet"), lang = try f("Beispiel Stadtmetzgerei")
        m.learn(previous: kurz, booked: lang)
        m.hide(kurz)
        m.learn(previous: kurz, booked: lang)
        XCTAssertNil(m.hint(for: kurz))
        XCTAssertNil(m.name(for: kurz))
    }

    // A53
    func testVolleAblageVerdraengtNichts() throws {
        var m = MerchantMemory()
        for i in 0..<MerchantMemory.limit { XCTAssertTrue(m.confirm(try XCTUnwrap(MerchantNames.fragment(raw: "Muster Laden \(i)")), name: "L\(i)")) }
        let neu = try XCTUnwrap(MerchantNames.fragment(raw: "Noch ein Laden")), alt = try XCTUnwrap(MerchantNames.fragment(raw: "Muster Laden 0"))
        XCTAssertFalse(m.confirm(neu, name: "Neu"))
        XCTAssertTrue(m.confirm(alt, name: "Anders"))
        XCTAssertEqual(m.name(for: alt), "Anders")
        m.forget(key: alt.key)
        XCTAssertTrue(m.confirm(neu, name: "Neu"))
    }
}
