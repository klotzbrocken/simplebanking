import XCTest
@testable import simplebanking

/// Filterpillen im schmalen Fenster brechen um, statt seitlich zu scrollen (06.12.2026).
final class UmbruchreiheTests: XCTestCase {

    func test_brichtUmWennBreiteNichtReicht() {
        // 100 + 6 + 100 = 206 passt in 210, die dritte nicht mehr.
        XCTAssertEqual(Umbruchreihe.zeilen(breiten: [100, 100, 100], verfuegbar: 210, abstand: 6), [0, 0, 1])
    }

    func test_zuBreitesElementBekommtEigeneZeileOhneLeereZeileDavor() {
        XCTAssertEqual(Umbruchreihe.zeilen(breiten: [300, 50], verfuegbar: 200, abstand: 6), [0, 1])
    }

    func test_allesInEinerZeileWennPlatzReicht() {
        XCTAssertEqual(Umbruchreihe.zeilen(breiten: [40, 40, 40], verfuegbar: .infinity, abstand: 6), [0, 0, 0])
    }
}
