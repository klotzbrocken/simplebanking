import XCTest
@testable import simplebanking

/// Auf welches Geld Verlass ist. Dieselben Tests stehen im iPhone-Repo.
final class EingaengeTests: XCTestCase {
    private let kalender: Calendar = {
        var k = Calendar(identifier: .gregorian)
        k.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return k
    }()

    private func tag(_ monat: Int, _ tag: Int, _ jahr: Int = 2026) -> Date {
        kalender.date(from: DateComponents(year: jahr, month: monat, day: tag))!
    }

    private func reihen(_ e: [Eingaenge.Eingang], _ heute: Date) -> [Eingaenge.Reihe] { Eingaenge.reihen(e, heute: heute, kalender) }

    func test_dreiMonateHintereinanderSindEineReihe() throws {
        let miete = [(8, 41000), (9, 40000), (10, 42000)].map { Eingaenge.Eingang(name: "Untermieter", datum: tag($0.0, 3), cent: $0.1) }
        let r = try XCTUnwrap(reihen(miete, tag(10, 20)).first)
        XCTAssertEqual(r, .init(letzte: 2, alle: [0, 1, 2], mal: 3, cent: 40000, tag: 3, termin: tag(11, 3), vorbei: false))
        // Fünf Tage überfällig zählt noch, sechs nicht mehr.
        XCTAssertEqual(reihen(miete, tag(11, 8)).first?.vorbei, false)
        XCTAssertEqual(reihen(miete, tag(11, 9)).first?.vorbei, true)
        XCTAssertEqual(reihen(Array(miete.dropFirst()), tag(10, 20)), [])
        // Kam nach der abgerissenen Reihe noch etwas, gilt sie nicht mehr.
        XCTAssertEqual(reihen(miete + [.init(name: "Untermieter", datum: tag(12, 28), cent: 41000)], tag(12, 30)), [])
        // Ein Viertel mehr oder weniger ist noch dieselbe Zahlung, mehr nicht.
        XCTAssertEqual(reihen([.init(name: "Untermieter", datum: tag(7, 3), cent: 31500)] + miete, tag(10, 20)).first?.mal, 4)
        XCTAssertEqual(reihen([.init(name: "Untermieter", datum: tag(7, 3), cent: 31499)] + miete, tag(10, 20)).first?.mal, 3)
    }

    func test_bisZumGehaltMeintDenHauptjob() {
        func zahlt(_ name: String, _ monate: [Int], _ cent: Int) -> [Eingaenge.Eingang] {
            monate.map { .init(name: name, datum: tag($0, 27), cent: cent, gehalt: true) }
        }
        let haupt = zahlt("Werkstatt", [8, 9, 10], 240000), neben = zahlt("Kino", [8, 9, 10], 45000)
        XCTAssertEqual(Eingaenge.gehaelter(neben + haupt, heute: tag(11, 5)), [3, 4, 5])
        // Nach dem Wechsel gilt der neue Arbeitgeber, auch wenn er weniger zahlt.
        let neu = [Eingaenge.Eingang(name: "Labor", datum: tag(11, 27), cent: 210000, gehalt: true)]
        XCTAssertEqual(Eingaenge.gehaelter(haupt + neu, heute: tag(11, 28)), [3])
        XCTAssertEqual(Eingaenge.gehaelter([.init(name: "Flohmarkt", datum: tag(10, 27), cent: 9000)], heute: tag(11, 5)), [])
    }

    /// Ein „Reicht“ darf nur auf Geld bauen, das mindestens viermal kam: mit dem kleinsten der letzten drei Beträge, einen Tag später.
    func test_verlassIstErstAbDemViertenMal() throws {
        let heute = tag(11, 10)
        let lohn = [(7, 250000), (8, 230000), (9, 240000), (10, 235000)].map { Eingaenge.Eingang(name: "Werkstatt", datum: tag($0.0, 25), cent: $0.1, gehalt: true) }
        let miete = [7, 8, 9, 10].map { Eingaenge.Eingang(name: "Untermieter", datum: tag($0, 12), cent: 40000) }
        func posten(_ lohn: [Eingaenge.Eingang], _ miete: [Eingaenge.Eingang], termin: Date? = nil, tage: Int = 30) -> [Vorschau.Posten]? {
            Eingaenge.verlaesslich(reihen(miete, heute), gehalt: (lohn, termin ?? tag(11, 25), 25), tage: tage, heute: heute, kalender)
        }
        let nebenbei = [7, 8, 9, 10].map { Eingaenge.Eingang(name: "Hausverwaltung", datum: tag($0, 28), cent: 25000) }
        XCTAssertEqual(posten(lohn, nebenbei), [.init(tag: 16, cent: 230000), .init(tag: 19, cent: 25000)])
        XCTAssertEqual(posten(lohn, Array(nebenbei.dropFirst())), [.init(tag: 16, cent: 230000)])
        // Vor dem Gehalt zählt nichts, so wie im Urteil bis zum Gehalt. Ohne Gehalt zählt der ganze Zeitraum.
        XCTAssertEqual(posten(lohn, miete), [.init(tag: 16, cent: 230000)])
        XCTAssertEqual(Eingaenge.verlaesslich(reihen(miete, heute), gehalt: nil, tage: 30, heute: heute, kalender), [.init(tag: 3, cent: 40000)])
        XCTAssertNil(posten(Array(lohn.dropFirst()), miete), "nach drei Gehältern reicht das Urteil nur bis zum nächsten")
        // Am letzten Tag käme das Geld zu spät.
        XCTAssertEqual(posten(lohn, [], tage: 16), [])
        // Ein überfälliges Gehalt zählt erst zum nächsten Termin.
        XCTAssertEqual(posten(lohn, [], termin: tag(11, 9)), [])
        XCTAssertEqual(Eingaenge.verlaesslich([], gehalt: nil, tage: 30, heute: heute, kalender), [])
    }

    /// Für die Kurve: Wer in zwei Monaten gezahlt hat, zahlt vermutlich wieder. Alles andere war einmalig oder hat einen Termin.
    func test_sonstigeEinnahmen() {
        let heute = tag(11, 10)
        let miete = [8, 9, 10].map { Eingaenge.Eingang(name: "Untermieter", datum: tag($0, 12), cent: 40000) }
        let e = miete + [.init(name: "Flohmarkt", datum: tag(9, 2), cent: 3000), .init(name: "Flohmarkt", datum: tag(10, 30), cent: 8000),
                         .init(name: "Tante", datum: tag(10, 1), cent: 5000), .init(name: "Tante", datum: tag(10, 20), cent: 5000),
                         .init(name: "Verein", datum: tag(3, 1), cent: 7000), .init(name: "Verein", datum: tag(10, 5), cent: 7000),
                         .init(name: "Werkstatt", datum: tag(9, 25), cent: 240000, gehalt: true), .init(name: "Werkstatt", datum: tag(10, 25), cent: 240000, gehalt: true)]
        XCTAssertEqual(Eingaenge.sonstige(e, reihen(e, heute), heute: heute, kalender), [3, 4])
    }
}
