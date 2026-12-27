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
        XCTAssertEqual(r, .init(letzte: 2, alle: [0, 1, 2], mal: 3, tag: 3, termin: tag(11, 3), vorbei: false))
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

    /// Wer jede Woche mal mehr, mal weniger überweist, trifft irgendwann dreimal denselben Tag. Fest ist das nicht.
    func test_werOefterZahltHatKeinenFestenTag() {
        let woche = (0..<14).map { Eingaenge.Eingang(name: "Kurierdienst", datum: kalender.date(byAdding: .day, value: 7 * $0, to: tag(7, 2))!, cent: [4000, 5000, 4500][$0 % 3]) }
        XCTAssertEqual(reihen(woche, tag(10, 5)), [])
        let miete = (7...10).map { Eingaenge.Eingang(name: "Untermieter", datum: tag($0, 3), cent: 40000) }
        func dazu(_ cent: Int...) -> Int? {
            reihen(miete + cent.enumerated().map { .init(name: "Untermieter", datum: tag(9, 13 + 7 * $0.offset), cent: $0.element) }, tag(10, 20)).first?.mal
        }
        XCTAssertEqual([dazu(40000), dazu(19999, 19999), dazu(20000, 20000)], [4, 4, nil], "einmal extra oder etwas Kleines ändert nichts")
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

    // MARK: - Gehaltstag

    /// Vor einem Wochenende oder Feiertag kommt es früher. Vereinbart ist also der späteste der letzten sechs Tage.
    func test_gehaltstagAusDenEingaengen() {
        func erkannt(_ d: [Date]) -> Int? { Faelligkeit.gehaltstag(d, kalender) }
        XCTAssertEqual(erkannt([tag(6, 25), tag(7, 24), tag(8, 25), tag(9, 25), tag(10, 23)]), 25, "der 25. Oktober war ein Sonntag")
        XCTAssertEqual(erkannt([tag(9, 1), tag(10, 1), tag(10, 30), tag(12, 1), tag(12, 31)]), 1, "auch über den Monatswechsel")
        XCTAssertEqual(erkannt([tag(6, 30), tag(7, 31), tag(8, 31), tag(9, 30)]), 31)
        XCTAssertEqual(erkannt([tag(7, 1), tag(8, 3), tag(9, 15), tag(10, 15)]), 15, "nach einem Wechsel gilt der neue")
        XCTAssertEqual(erkannt([tag(1, 14), tag(2, 11), tag(3, 11), tag(4, 10), tag(5, 11), tag(6, 11), tag(7, 10)]), 11, "sechs Monate reichen zurück")
        XCTAssertNil(erkannt([]))
        // Ein gewählter Tag bis zu fünf Tage daneben meint dasselbe Gehalt.
        XCTAssertEqual([(15, 12), (15, 9), (1, 31), (28, nil)].map { Faelligkeit.gehaltstag(gewaehlt: $0.0, erkannt: $0.1) }, [12, 15, 31, 28])
    }

    func test_gehaltKommtAmBanktagDavor() {
        func naechstes(_ t: Int, _ heute: Date, _ letztes: Date? = nil) -> Date { Faelligkeit.gehalt(tag: t, heute: heute, letzterEingang: letztes, kalender) }
        XCTAssertEqual(naechstes(15, tag(11, 10)), tag(11, 13), "der 15. ist ein Sonntag")
        XCTAssertEqual(naechstes(25, tag(12, 10)), tag(12, 24), "Weihnachten")
        XCTAssertEqual(naechstes(31, tag(2, 1, 2027)), tag(2, 26, 2027), "Monatsende am Sonntag")
        XCTAssertEqual([tag(12, 30), tag(12, 31)].map { naechstes(1, $0) }, [tag(12, 31), tag(2, 1, 2027)], "Neujahr")
        XCTAssertEqual(naechstes(1, tag(12, 31), tag(12, 31)), tag(2, 1, 2027))
        // Am 13. fällig und nicht da: fünf Tage bleibt es dabei.
        XCTAssertEqual([14, 18, 19].map { naechstes(15, tag(11, $0), tag(10, 15)) }, [tag(11, 13), tag(11, 13), tag(12, 15)])
        // Kommt das Geld sonst um den 15. und eingestellt ist der 1., fehlt am 2. nichts.
        XCTAssertEqual(naechstes(1, tag(12, 2), tag(11, 13)), tag(12, 31))
        XCTAssertEqual(Faelligkeit.gehaelter(ab: tag(12, 31), tag: 1, vor: tag(3, 2, 2027), kalender), [tag(12, 31), tag(2, 1, 2027), tag(3, 1, 2027)], "keins doppelt")
    }
}
