import XCTest
@testable import simplebanking

/// Woran die Apps einen Händler wiedererkennen, was sie sich dazu merken und wonach sie fragen. Dieselben Tests stehen im iPhone-Repo.
final class FragerundeTests: XCTestCase {
    private let iban = "DE00100000000000000001"

    private func buchung(_ cent: Int, _ name: String?, tag: Int = 1, bei: String? = nil, iban: String? = nil, id: String? = nil, code: String? = nil) -> Regelbuchung {
        Regelbuchung(cent: cent, datum: Date(timeIntervalSinceReferenceDate: Double(tag) * 86400), name: name, gegenseite: bei ?? name, iban: iban, code: code, glaeubigerID: id)
    }

    // MARK: - Schlüssel

    func test_schluesselVomGenauestenZumNamen() {
        let s = Haendlerschluessel(buchung(-1990, "Fabelfunk", iban: iban, id: "DE98ZZZ09999999999"))
        XCTAssertEqual(s.genau, ["-id:DE9809999999999|fabelfunk", "-iban:\(iban)|fabelfunk", "-fabelfunk"])
        XCTAssertEqual(s.verwandt, ["-id:DE9809999999999", "-iban:\(iban)"])
        XCTAssertEqual(s.name, "-fabelfunk")
        // Was von dort kommt, ist etwas anderes.
        XCTAssertEqual(Haendlerschluessel(buchung(1990, "Fabelfunk")).alle, ["+fabelfunk"])
        // Die Stellen 5 bis 7 vergibt der Gläubiger selbst, etwa je Filiale.
        XCTAssertEqual(Haendlerschluessel.glaeubiger("DE98 ABC 09999999999"), Haendlerschluessel.glaeubiger("de98zzz09999999999"))
    }

    /// An der Kasse und hinter einem Zahlungsdienst gehören Gläubiger-ID und IBAN dem Abwickler.
    func test_abwicklerZaehltNicht() {
        XCTAssertEqual(Haendlerschluessel(buchung(-1990, "Wollstube", bei: "PayPal Europe", iban: iban)).alle, ["-wollstube"])
        XCTAssertEqual(Haendlerschluessel(buchung(-1990, "Wollstube", iban: iban, code: "GVC:106")).alle, ["-wollstube"])
        XCTAssertEqual(Haendlerschluessel(buchung(-1990, "Wollstube", iban: iban, code: "GVC:107")).alle, ["-wollstube"])
    }

    func test_ohneHaendlerKeinSchluessel() {
        for name in [nil, "", " ", "Kartenzahlung", "Kartenzahlung (Intermediaer)", "PayPal", "Klarna (Intermediaer)", "SumUp"] {
            XCTAssertEqual(Haendlerschluessel(buchung(-500, name, iban: iban)).alle, [], name ?? "nil")
        }
        // Nur am Wortanfang: Das ist ein Händler.
        XCTAssertNotNil(Haendlerschluessel(buchung(-500, "Stripes Modehaus")).name)
    }

    /// Am Geldautomaten steht irgendeine Bank. Gefragt wird einmal, nicht je Automat.
    func test_bargeldZaehltGleichAnJedemAutomaten() {
        for b in [buchung(-5000, "Musterbank", iban: iban, code: "GVC:083"), buchung(-2000, "Bargeldabhebung")] {
            XCTAssertEqual(Haendlerschluessel(b).alle, [Haendlerschluessel.bargeld])
        }
    }

    // MARK: - Merken

    func test_gemerktGiltFuerDenHaendler() {
        var gemerkt: [String: String] = [:]
        gemerkt.merke("freizeit", Haendlerschluessel(buchung(-1990, "Fabelfunk", iban: iban)))
        func gilt(_ b: Regelbuchung, sicher: Bool = false) -> String? { gemerkt.gemerkt(Haendlerschluessel(b), sicher: sicher) }
        XCTAssertEqual(gilt(buchung(-700, "Fabelfunk"), sicher: true), "freizeit", "auch ohne IBAN, etwa mit Karte")
        XCTAssertNil(gilt(buchung(1990, "Fabelfunk", iban: iban)))
        // Dieselbe IBAN unter anderem Namen: Eine Vermutung, also nur, wo die Automatik nichts weiß.
        XCTAssertEqual(gilt(buchung(-1990, "Fabelfunk GmbH Kundendienst", iban: iban)), "freizeit")
        XCTAssertNil(gilt(buchung(-1990, "Fabelfunk GmbH Kundendienst", iban: iban), sicher: true))
    }

    /// Zwei Verträge unter einem Namen bleiben zwei.
    func test_genauererSchluesselGewinnt() {
        var gemerkt: [String: String] = [:]
        gemerkt.merke("versicherungen", Haendlerschluessel(buchung(-1990, "Musterhaus", iban: iban)))
        gemerkt.merke("wohnen", Haendlerschluessel(buchung(-9000, "Musterhaus", iban: "DE00100000000000000002")))
        XCTAssertEqual(gemerkt.gemerkt(Haendlerschluessel(buchung(-1990, "Musterhaus", iban: iban)), sicher: true), "versicherungen")
        XCTAssertEqual(gemerkt.gemerkt(Haendlerschluessel(buchung(-9000, "Musterhaus", iban: "DE00100000000000000002")), sicher: true), "wohnen")
    }

    func test_vergessenLaesstDieAnderenStehen() {
        let fabel = Haendlerschluessel(buchung(-1990, "Fabelfunk", iban: iban)), wolle = Haendlerschluessel(buchung(-1990, "Wollstube"))
        var gemerkt: [String: String] = [:]
        gemerkt.merke("freizeit", fabel)
        gemerkt.merke("shopping", wolle)
        var anhandDesNamens = gemerkt
        gemerkt.merke(nil, fabel)
        anhandDesNamens.vergiss("-fabelfunk")
        XCTAssertEqual(gemerkt, ["-wollstube": "shopping"])
        XCTAssertEqual(anhandDesNamens, gemerkt)
    }

    // MARK: - Fragen

    private func ausgabe(_ cent: Int, _ name: String, _ kategorie: String = "sonstiges", tag: Int = 1, code: String = "GVC:106", fraglich: Bool = true) -> Fragerunde.Ausgabe {
        .init(buchung: buchung(-cent, name, tag: tag, code: code), kategorie: kategorie, fraglich: fraglich)
    }

    /// Fünf Händler, je zweimal.
    private var fuenf: [Fragerunde.Ausgabe] { (1...5).flatMap { [ausgabe($0 * 100, "Laden \($0)"), ausgabe($0 * 100, "Laden \($0)", tag: 2)] } }

    func test_werAmHaeufigstenFehltZuerst() {
        let oft = [ausgabe(300, "Kiosk", tag: 5), ausgabe(300, "Kiosk", tag: 9), ausgabe(300, "Kiosk", tag: 7)]
        let fragen = Fragerunde.fragen(fuenf + oft + [ausgabe(90000, "Einmal")])
        // Bei gleicher Zahl zählt das Geld. Wer nur einmal vorkam, fehlt.
        XCTAssertEqual(fragen.map(\.haendler), ["-kiosk", "-laden 5", "-laden 4", "-laden 3", "-laden 2", "-laden 1"])
        XCTAssertEqual(fragen.first?.buchungen, [11, 12, 10], "die jüngste zuerst")
        XCTAssertEqual(Fragerunde.fragen((1...30).map { ausgabe(100, "Laden \($0 % 15)") }).count, 10)
    }

    func test_wannNichtGefragtWird() {
        XCTAssertEqual(Fragerunde.fragen(fuenf).count, 5)
        XCTAssertTrue(Fragerunde.fragen(fuenf, ohne: ["-laden 3"]).isEmpty, "unter fünf Händlern lohnt es nicht")
        XCTAssertTrue(Fragerunde.fragen(fuenf.map { .init(buchung: $0.buchung, kategorie: "freizeit", fraglich: false) }).isEmpty)
        XCTAssertTrue(Fragerunde.fragen(fuenf.map { .init(buchung: $0.buchung, kategorie: "umbuchung", fraglich: true) }).isEmpty)
        let eingaenge = (1...5).flatMap { i in [1, 2].map { Fragerunde.Ausgabe(buchung: buchung(100, "Laden \(i)", tag: $0), kategorie: "sonstiges", fraglich: true) } }
        XCTAssertTrue(Fragerunde.fragen(eingaenge).isEmpty)
    }

    /// Am ehesten das, was genauso bezahlt wird und ähnlich viel kostet.
    func test_vorschlaegeAusDenEigenenHaendlern() throws {
        XCTAssertEqual(Fragerunde.fragen(fuenf).first?.vorschlaege, ["essen_alltag", "gastronomie", "shopping"], "solange die App niemanden kennt")
        let bekannt = [ausgabe(520, "Freibad", "freizeit", fraglich: false), ausgabe(4000, "Tankstelle", "mobilitaet", fraglich: false),
                       ausgabe(500, "Fabelfunk", "abos_digital", code: "GVC:105", fraglich: false)]
        let fragen = Fragerunde.fragen(fuenf + bekannt)
        XCTAssertEqual(try XCTUnwrap(fragen.first).haendler, "-laden 5")
        XCTAssertEqual(fragen.first?.vorschlaege.first, "freizeit")
        XCTAssertEqual(fragen.map(\.vorschlaege.count), [3, 3, 3, 3, 3])
        XCTAssertFalse(fragen.contains { $0.vorschlaege.contains("sonstiges") })
    }

    /// Eigene und umbenannte Kategorien: Die Apps nennen sie anders als die Händlerliste.
    func test_vorschlaegeHeissenWieInDerApp() {
        let fragen = Fragerunde.fragen(fuenf + [ausgabe(500, "Tierarzt", "Hund", fraglich: false)], liste: { $0.uppercased() })
        XCTAssertEqual(fragen.first?.vorschlaege, ["Hund", "ESSEN_ALLTAG", "GASTRONOMIE"])
    }
}
