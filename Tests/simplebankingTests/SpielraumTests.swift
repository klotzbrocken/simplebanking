import XCTest
@testable import simplebanking

/// Centgenaue Referenzfälle aus dem Lastenheft simplesend, Abschnitt 8.4.
final class SpielraumTests: XCTestCase {
    private let s = Spielraum(stand: 486_256, dispo: 200_000, puffer: 50_000)

    func testReferenzfaelle() {
        XCTAssertEqual(s.ohnePuffer, 436_256)
        XCTAssertEqual(s.bisLimit, 686_256)
        let faelle: [(Int, Int, Spielraum.Lage)] = [
            (60_000, 426_256, .gut),                                // R01
            (436_256, 50_000, .gut),                                // R02
            (436_257, 49_999, .unterPuffer(1)),                     // R03
            (450_000, 36_256, .unterPuffer(13_744)),                // R04
            (486_256, 0, .unterPuffer(50_000)),                     // R05
            (486_257, -1, .nutztDispo(1)),                          // R06
            (500_000, -13_744, .nutztDispo(13_744)),                // R07
            (686_256, -200_000, .nutztDispo(200_000)),              // R08
            (686_257, -200_001, .ueber(1, guthaben: false)),        // R09
            (700_000, -213_744, .ueber(13_744, guthaben: false)),   // R10
        ]
        for (betrag, danach, lage) in faelle {
            XCTAssertEqual(s.danach(betrag), danach, "\(betrag)")
            XCTAssertEqual(s.lage(betrag), lage, "\(betrag)")
        }
    }

    func testGegenproben() {
        let minus = Spielraum(stand: -35_000, dispo: 200_000, puffer: 0)
        XCTAssertEqual(minus.bisLimit, 165_000)
        XCTAssertEqual(minus.lage(10_000), .nutztDispo(45_000))
        let ohneAlles = Spielraum(stand: 486_256, dispo: 0, puffer: 0)
        XCTAssertEqual(ohneAlles.lage(486_256), .gut)
        XCTAssertEqual(ohneAlles.lage(486_257), .ueber(1, guthaben: true))
    }

    func testCentOhneDoubleFehler() {
        XCTAssertEqual(Spielraum.cent(Decimal(string: "4862.56")!), 486_256)
        XCTAssertEqual(Spielraum.cent(Decimal(string: "0.1")! + Decimal(string: "0.2")!), 30)
    }

    func testHinweistexte() {
        let euro = { (c: Int) in "\(c)c" }
        XCTAssertNil(Spielraum.hinweis(.gut, euro: euro))
        XCTAssertTrue(Spielraum.hinweis(.ueber(5, guthaben: true), euro: euro)?.contains("5c") == true)
    }

    func testPufferWirdAltOhneFeldMitNullGelesen() throws {
        let alt = try JSONDecoder().decode(BankSlotSettings.self, from: Data(#"{"dispoLimit":2000}"#.utf8))
        XCTAssertEqual(alt.pufferCent, 0)
        XCTAssertEqual(alt.dispoLimit, 2000)
    }
}
