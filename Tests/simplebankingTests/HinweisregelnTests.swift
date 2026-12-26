import XCTest
@testable import simplebanking

/// Was in den eigenen Buchungen auffällt. Dieselben Tests stehen im iPhone-Repo.
final class HinweisregelnTests: XCTestCase {
    private let kalender: Calendar = {
        var k = Calendar(identifier: .gregorian)
        k.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return k
    }()

    private func tag(_ monat: Int, _ tag: Int, _ jahr: Int = 2026) -> Date {
        kalender.date(from: DateComponents(year: jahr, month: monat, day: tag))!
    }

    /// Eine Rate im Monat, ab Januar 2025.
    private func raten(_ cent: Int...) -> [Hinweisregeln.Rate] {
        cent.enumerated().map { .init(datum: tag(1 + $0.offset % 12, 5, 2025 + $0.offset / 12), cent: $0.element) }
    }

    // MARK: - Preis

    func test_neuerPreisAbDerZweitenRate() throws {
        let p = try XCTUnwrap(Hinweisregeln.preis(raten(1000, 1000, 1200, 1200), proJahr: 12))
        XCTAssertEqual(p, .init(alt: 1000, neu: 1200, seit: tag(3, 5, 2025), bestaetigt: true, imJahr: 2400))
        // Billiger ist auch ein neuer Preis.
        XCTAssertEqual(Hinweisregeln.preis(raten(1200, 1200, 1000, 1000), proJahr: 12)?.imJahr, -2400)
        // Von drei Preisen zählen die letzten beiden.
        XCTAssertEqual(Hinweisregeln.preis(raten(800, 800, 1000, 1000, 1200, 1200), proJahr: 12)?.alt, 1000)
        // Die Umsätze beginnen erst mit der letzten alten Rate.
        XCTAssertEqual(Hinweisregeln.preis(raten(1000, 1200, 1200), proJahr: 12)?.alt, 1000)
    }

    func test_ersteTeurereRateHeisstNurDiesmal() throws {
        XCTAssertEqual(try XCTUnwrap(Hinweisregeln.preis(raten(1000, 1000, 1300), proJahr: 12)).bestaetigt, false)
        // Einmal weniger ist kein Hinweis, und zwei Raten sind zu wenig für einen festen Preis.
        XCTAssertNil(Hinweisregeln.preis(raten(1300, 1300, 1000), proJahr: 12))
        XCTAssertNil(Hinweisregeln.preis(raten(1000, 1300), proJahr: 12))
    }

    func test_wasSchwanktHatKeinenPreis() {
        XCTAssertNil(Hinweisregeln.preis(raten(8000, 8400, 7900, 9000), proJahr: 12))
        XCTAssertNil(Hinweisregeln.preis(raten(8000, 8400, 8200, 8200), proJahr: 12))
        // Nach einer Nachzahlung ist der alte Preis auch der neue.
        XCTAssertNil(Hinweisregeln.preis(raten(2500, 2500, 8000, 2500, 2500), proJahr: 12))
    }

    func test_abFuenfzigCentImMonat() {
        XCTAssertNil(Hinweisregeln.preis(raten(1000, 1000, 1049, 1049), proJahr: 12))
        XCTAssertNotNil(Hinweisregeln.preis(raten(1000, 1000, 1050, 1050), proJahr: 12))
        XCTAssertNil(Hinweisregeln.preis(raten(6000, 6000, 6599), proJahr: 1))
        XCTAssertNotNil(Hinweisregeln.preis(raten(6000, 6000, 6600), proJahr: 1))
    }

    // MARK: - Verlauf

    func test_verlaufErstNachEinemJahr() {
        let r = raten(900, 900, 900, 900, 900, 900, 900, 900, 900, 900, 1100, 1100, 1100, 1100)
        func verlauf(_ beginn: Date, _ heute: Date) -> Hinweisregeln.Verlauf? { Hinweisregeln.verlauf(r, proJahr: 12, beginn: beginn, heute: heute, kalender) }
        // Am 20.2.2026 ist die Rate vom 5.2.2025 die letzte, die ein Jahr her ist.
        XCTAssertEqual(verlauf(tag(6, 1, 2024), tag(2, 20)), .init(seit: tag(1, 5, 2025), mindestens: false, vorEinemJahr: 900))
        XCTAssertEqual(verlauf(tag(1, 2, 2025), tag(2, 20)), .init(seit: tag(1, 5, 2025), mindestens: true, vorEinemJahr: 900))
        XCTAssertNil(verlauf(tag(3, 1, 2025), tag(2, 20)))
        // Vor einem Jahr gab es ihn noch nicht.
        XCTAssertEqual(verlauf(tag(6, 1, 2024), tag(1, 4))?.vorEinemJahr, .some(nil))
    }

    // MARK: - Doppelt

    private func kauf(_ name: String, _ cent: Int, _ datum: Date, _ zweck: String? = "Rechnung 7", code: String? = nil) -> Regelbuchung {
        Regelbuchung(cent: cent, datum: datum, name: name, gegenseite: name, zweck: zweck, code: code)
    }

    func test_doppeltIstGleicherTagBetragUndText() {
        let d = tag(11, 12), einmal = kauf("Zwölfender", -2500, d)
        func funde(_ dazu: Regelbuchung...) -> [[Int]] { Hinweisregeln.doppelt([einmal] + dazu, kalender) }
        XCTAssertEqual(funde(einmal), [[0, 1]])
        XCTAssertEqual(funde(kauf("Zwölfender", -2500, tag(11, 13))), [])
        XCTAssertEqual(funde(kauf("Zwölfender", -2510, d)), [])
        XCTAssertEqual(funde(kauf("Zwölfender", -2500, d, "Rechnung 8")), [])
        XCTAssertEqual(funde(kauf("Elfender", -2500, d)), [])
        // Unter 10 €, ohne Text oder am Automaten ist nichts belegt.
        XCTAssertEqual(Hinweisregeln.doppelt([kauf("Zwölfender", -999, d), kauf("Zwölfender", -999, d)], kalender), [])
        XCTAssertEqual(Hinweisregeln.doppelt([kauf("Zwölfender", -2500, d, nil), kauf("Zwölfender", -2500, d, nil)], kalender), [])
        XCTAssertEqual(Hinweisregeln.doppelt(Array(repeating: kauf("Zwölfender", -5000, d, code: "GVC:083"), count: 2), kalender), [])
    }

    func test_doppeltAberSchonZurueckOderImmerSo() {
        let d = tag(11, 12), b = kauf("Zwölfender", -2500, d)
        XCTAssertEqual(Hinweisregeln.doppelt([b, b, kauf("Zwölfender", 2500, tag(11, 14), "Danke")], kalender), [])
        // Eine Gutschrift von früher gehört zu etwas anderem.
        XCTAssertEqual(Hinweisregeln.doppelt([b, b, kauf("Zwölfender", 2500, tag(11, 2), "Danke")], kalender).count, 1)
        // Zwei gleiche Verträge gehen jeden Monat zweimal ab.
        let oktober = kauf("Zwölfender", -2500, tag(10, 12), "Rechnung 6")
        XCTAssertEqual(Hinweisregeln.doppelt([oktober, oktober, b, b], kalender), [])
    }

    // MARK: - Mehr als sonst

    func test_deutlichUeberDemUeblichen() {
        XCTAssertEqual(Hinweisregeln.ueblich(26_000, davor: [20_000, 10_000, 90_000]), 20_000)
        XCTAssertNil(Hinweisregeln.ueblich(25_999, davor: [20_000, 10_000, 90_000]))
        // 30 % allein reichen nicht, es müssen auch 50 € sein.
        XCTAssertNil(Hinweisregeln.ueblich(10_000, davor: [5_100, 5_100, 5_100]))
        XCTAssertNil(Hinweisregeln.ueblich(90_000, davor: [20_000, 10_000]))
    }

    // MARK: - Neue Abbucher

    private func abbuchung(_ name: String, _ id: String?, _ datum: Date, iban: String? = nil, code: String = "GVC:105") -> Regelbuchung {
        Regelbuchung(cent: -1990, datum: datum, name: name, gegenseite: name, iban: iban, code: code, glaeubigerID: id)
    }

    func test_neuerAbbucherUeberDieGanzeHistorie() {
        let (strom, funk) = ("DE11ZZZ00000000001", "DE22ZZZ00000000002"), dienst = "Sammelkonto"
        let alt = abbuchung("Wolkenstrom", strom, tag(2, 3), iban: dienst)
        func neu(_ dazu: Regelbuchung..., beginn: Date? = nil) -> [Int] {
            Hinweisregeln.neueAbbucher([alt] + dazu, ab: tag(11, 6), beginn: beginn ?? tag(1, 2), kalender)
        }
        XCTAssertEqual(neu(abbuchung("Fabelfunk", funk, tag(11, 12))), [1])
        // Neun Monate Pause machen niemanden neu, und zweimal ist einmal neu.
        XCTAssertEqual(neu(abbuchung("Wolkenstrom", strom, tag(11, 12))), [])
        XCTAssertEqual(neu(abbuchung("Fabelfunk", funk, tag(11, 13)), abbuchung("Fabelfunk", funk, tag(11, 12))), [2])
        // Zwei Gläubiger können über dasselbe Konto einziehen. Ohne ID entscheiden Name und IBAN.
        XCTAssertEqual(neu(abbuchung("Fabelfunk", funk, tag(11, 12), iban: dienst)), [1])
        XCTAssertEqual(neu(abbuchung("Wolkenstrom", nil, tag(11, 12))), [])
        XCTAssertEqual(neu(abbuchung("Wolke", nil, tag(11, 12), iban: dienst)), [])
        // Mit Karte bezahlt man selbst.
        XCTAssertEqual(neu(abbuchung("Fabelfunk", nil, tag(11, 12), code: "GVC:106")), [])
        XCTAssertEqual(neu(abbuchung("Fabelfunk", funk, tag(11, 12)), beginn: tag(8, 20)), [])
    }

    // MARK: - Zurückgegangen

    func test_zurueckgegangenUndNochOffen() {
        let zahlung = Regelbuchung(cent: -4500, datum: tag(11, 3), name: "Fabelfunk", gegenseite: "Fabelfunk", code: "GVC:105",
                                   glaeubigerID: "DE22ZZZ00000000002", referenz: "RATE-4711-11")
        func zurueck(_ zweck: String = "") -> Regelbuchung {
            Regelbuchung(cent: 4500, datum: tag(11, 5), name: "Musterbank", gegenseite: "Musterbank", zweck: zweck,
                         buchungstext: "Rücklastschrift", code: "GVC:181", referenz: "RATE-4711-11")
        }
        func offen(_ b: Regelbuchung...) -> [Hinweisregeln.Rueckgabe] { Hinweisregeln.zurueckgegangen(b, ab: tag(10, 1), kalender) }
        func spaeter(_ cent: Int, _ datum: Date) -> Regelbuchung { Regelbuchung(cent: cent, datum: datum, name: "Fabelfunk", gegenseite: "Fabelfunk") }
        XCTAssertEqual(offen(zahlung, zurueck()), [.init(eingang: 1, zahlung: 0, entgelt: 0)])
        let entgelt = Regelbuchung(cent: -350, datum: tag(11, 6), name: "Musterbank", zweck: "Entgelt Rücklastschrift")
        XCTAssertEqual(offen(zahlung, zurueck(), entgelt), [.init(eingang: 1, zahlung: 0, entgelt: 350)])
        // Inzwischen bezahlt, auch mit Aufschlag. Weniger reicht nicht.
        XCTAssertEqual(offen(zahlung, zurueck(), spaeter(-4800, tag(11, 9))), [])
        XCTAssertEqual(offen(zahlung, zurueck(), spaeter(-1000, tag(11, 9))).count, 1)
        // Die eigene Rückgabe ist keine Nachricht, und eine alte auch nicht.
        XCTAssertEqual(offen(zahlung, zurueck("Grund MD06 Widerspruch durch Zahler")), [])
        XCTAssertEqual(Hinweisregeln.zurueckgegangen([zahlung, zurueck()], ab: tag(11, 6), kalender), [])
        // Ohne die alte Zahlung bleibt nur die Gutschrift.
        XCTAssertEqual(offen(zurueck()), [.init(eingang: 0, zahlung: nil, entgelt: 0)])
    }

    // MARK: - Geld, das fehlt

    func test_ausgebliebenAbDemViertenMalNachDreiBanktagen() {
        func geld(_ monate: ClosedRange<Int>, _ cent: Int = 30_000, _ name: String = "Oma Erna", gehalt: Bool = false) -> [Eingaenge.Eingang] {
            monate.map { .init(name: name, datum: tag($0, 10), cent: cent, gehalt: gehalt) }
        }
        func fehlt(_ e: [Eingaenge.Eingang], _ stand: Date) -> Int { Hinweisregeln.ausgeblieben(e, stand: stand, kalender).count }
        // Der 10.10.2026 ist ein Samstag, der dritte Banktag danach der 14.
        XCTAssertEqual(fehlt(geld(6...9), tag(10, 14)), 0)
        XCTAssertEqual(fehlt(geld(6...9), tag(10, 15)), 1)
        XCTAssertEqual(fehlt(geld(7...9), tag(10, 15)), 0)
        XCTAssertEqual(fehlt(geld(6...9), tag(11, 11)), 0)
        // Es kam, nur in anderer Höhe.
        XCTAssertEqual(fehlt(geld(6...9) + geld(10...10, 90_000), tag(10, 15)), 0)
        // Ein neuer Arbeitgeber zahlt jetzt.
        let bisher = geld(6...9, 200_000, "Alt GmbH", gehalt: true)
        XCTAssertEqual(fehlt(bisher, tag(10, 15)), 1)
        XCTAssertEqual(fehlt(bisher + geld(10...10, 210_000, "Neu GmbH", gehalt: true), tag(10, 15)), 0)
    }

    func test_gutschriftSchliesstDieErwartung() {
        let kauf = kauf("Zwölfender", -8900, tag(11, 3))
        func da(_ cent: Int, _ datum: Date, _ name: String = "Zwölfender") -> Bool {
            Hinweisregeln.gutschrift(zu: kauf, vorgemerkt: tag(11, 10), in: [kauf, self.kauf(name, cent, datum, "Danke")]) != nil
        }
        XCTAssertTrue(da(8900, tag(11, 12)))
        // Ein Teil reicht, wenn er nach dem Vormerken kam. Davor muss es der ganze Betrag sein.
        XCTAssertTrue(da(2000, tag(11, 12)))
        XCTAssertFalse(da(2000, tag(11, 5)))
        XCTAssertTrue(da(8900, tag(11, 5)))
        XCTAssertFalse(da(8900, tag(11, 2)))
        XCTAssertFalse(da(8900, tag(11, 12), "Elfender"))
    }

    func test_ueberfaelligBisZumNaechstenTermin() {
        func seit(_ letzte: Date, _ stand: Date, monate: Int = 1) -> Date? {
            let davor = (1...2).map { kalender.date(byAdding: .month, value: -$0 * abs(monate), to: letzte)! }.reversed()
            return Faelligkeit.ueberfaellig(davor + [letzte], tag: 5, monate: monate, stand: stand, kalender)
        }
        XCTAssertNil(seit(tag(10, 5), tag(11, 10)))
        XCTAssertEqual(seit(tag(10, 5), tag(11, 11)), tag(11, 5))
        XCTAssertEqual(seit(tag(10, 5), tag(12, 4)), tag(11, 5))
        XCTAssertNil(seit(tag(10, 5), tag(12, 5)))
        XCTAssertNil(seit(tag(8, 5), tag(11, 20), monate: 3))
        XCTAssertEqual(seit(tag(8, 5), tag(11, 21), monate: 3), tag(11, 5))
        // Nach zwei Monaten ist auch ein Jahresvertrag beendet.
        XCTAssertEqual(seit(tag(9, 5, 2025), tag(11, 4), monate: 12), tag(9, 5))
        XCTAssertNil(seit(tag(9, 5, 2025), tag(11, 5), monate: 12))
        XCTAssertNil(seit(tag(11, 2), tag(11, 20), monate: -7))
        // Wer mal so, mal so abbucht, ist nicht überfällig. Zweimal ist noch kein Beleg.
        for tage in [[tag(8, 5), tag(9, 20), tag(10, 5)], [tag(9, 5), tag(10, 5)]] {
            XCTAssertNil(Faelligkeit.ueberfaellig(tage, tag: 5, monate: 1, stand: tag(11, 20), kalender))
        }
    }

    // MARK: - Dispo und Heikles

    func test_dauerhaftImDispoErstNachSechsMonaten() {
        let tage = Array(repeating: -80_000, count: 184)
        XCTAssertTrue(Hinweisregeln.dauerhaftImDispo(tage, dispo: 100_000))
        XCTAssertFalse(Hinweisregeln.dauerhaftImDispo(tage, dispo: 110_000))
        XCTAssertFalse(Hinweisregeln.dauerhaftImDispo(tage, dispo: 0))
        XCTAssertFalse(Hinweisregeln.dauerhaftImDispo(Array(tage.dropLast()), dispo: 100_000))
        XCTAssertFalse(Hinweisregeln.dauerhaftImDispo(tage.dropLast() + [0], dispo: 100_000))
    }

    func test_heikelSindGlaubeParteiUndGewerkschaft() {
        func heikel(_ name: String) -> Bool { Hinweisregeln.heikel(kauf(name, -1000, tag(11, 3))) }
        for n in ["Ev. Kirchengemeinde Musterdorf", "Stadtkirche Musterdorf", "Erzbistum Musterstadt", "Jüdische Gemeinde", "SPD Ortsverein",
                  "BÜNDNIS 90/DIE GRÜNEN", "ver.di", "IG Metall", "Gewerkschaft der Beispiele"] { XCTAssertTrue(heikel(n), n) }
        for n in ["Supermarkt Kirchheim", "Bäckerei Neunkirchen", "Trattoria Verdi", "Mehrparteienhaus", "Big Metall", "Linkeweg 4"] { XCTAssertFalse(heikel(n), n) }
    }
}
