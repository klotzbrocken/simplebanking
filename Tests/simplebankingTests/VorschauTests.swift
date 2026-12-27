import XCTest
@testable import simplebanking

/// Die Rechnung und ihre Ränder, mit erfundenen Zahlen. Dieselben Tests stehen im iPhone-Repo.
final class VorschauTests: XCTestCase {
    private let kalender: Calendar = {
        var k = Calendar(identifier: .gregorian)
        k.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return k
    }()

    private func tag(_ monat: Int, _ tag: Int, _ jahr: Int = 2026) -> Date {
        kalender.date(from: DateComponents(year: jahr, month: monat, day: tag))!
    }

    private var heute: Date { tag(11, 10) }
    private func vor(_ tage: Int) -> Date { kalender.date(byAdding: .day, value: -tage, to: heute)! }
    private var reise: Vorschau.Zahlung { .init(datum: tag(9, 14), cent: 80000, wer: "Reisebüro Muster") }
    private let strom = Prognose.Ereignis(tag: 3, name: "Stadtwerke Muster", cent: -7000)

    /// Täglich 12 €, samstags 48 € mehr und am 5. jedes Monats 150 €: im mittleren Monat 702 €, also 23 € am Tag.
    private func alltag(_ dazu: [Vorschau.Zahlung] = [], tage: Int = 180) -> Vorschau.Alltag? {
        let taeglich = (1...tage).flatMap { zurueck -> [Vorschau.Zahlung] in
            let d = vor(zurueck)
            return ([1200] + (kalender.component(.weekday, from: d) == 7 ? [4800] : []) + (kalender.component(.day, from: d) == 5 ? [15000] : [])).map { .init(datum: d, cent: $0) }
        }
        return .init(taeglich + dazu, beginn: vor(tage), heute: heute, kalender)
    }

    private func vorschau(_ verfuegbar: Int, tage: Int = 14, historie: Int = 180, _ ereignisse: [Prognose.Ereignis]? = nil, unsicher: Bool = false) -> Vorschau? {
        Vorschau(verfuegbar: verfuegbar, alltag: alltag([reise], tage: historie), ereignisse: ereignisse ?? [strom], tage: tage, beginn: vor(historie), heute: heute,
                 unsicher: unsicher, kalender)
    }

    // MARK: - Alltag

    func test_einmaligesVeraendertDenAlltagNicht() throws {
        XCTAssertEqual(alltag(), .init(amTag: 2300))
        XCTAssertEqual(alltag([reise]), .init(amTag: 2300, einmalige: [reise]))
        let sofa = Vorschau.Zahlung(datum: tag(10, 20), cent: 120_000, wer: "Möbelhaus Muster")
        XCTAssertEqual(alltag([reise, sofa]), .init(amTag: 2300, einmalige: [sofa, reise]), "die neueste zuerst")
        // Eine Woche Alltag kostet 161 €. Erst was mehr kostet, ist einmalig.
        XCTAssertEqual(alltag([.init(datum: tag(10, 20), cent: 16100, wer: "Laden Muster")])?.einmalige, [])
        XCTAssertEqual(alltag([.init(datum: tag(10, 20), cent: 16101, wer: "Laden Muster")])?.einmalige.count, 1)
    }

    /// Wer mindestens jeden zweiten Monat ähnlich viel bekommt, gehört zum Alltag, etwa eine Kreditkartenabrechnung.
    func test_wiederkehrendesZaehltMit() throws {
        func karte(_ monate: [Int]) -> [Vorschau.Zahlung] { monate.map { .init(datum: tag($0, 28), cent: 90000, wer: "Kartenbank Muster") } }
        let monatlich = try XCTUnwrap(alltag(karte([5, 6, 7, 8, 9, 10]) + [reise]))
        XCTAssertEqual(monatlich, .init(amTag: 5300, einmalige: [reise]), "702 € und 900 €, durch 30")
        XCTAssertEqual(alltag(karte([6, 8, 10]))?.einmalige, [], "jeden zweiten Monat")
        XCTAssertEqual(alltag(karte([7, 10])), .init(amTag: 2300, einmalige: karte([10, 7])), "zweimal im halben Jahr ist zu selten")
        // Die Beträge dürfen schwanken. Erst mehr als das Doppelte des Üblichen ist auch dort einmalig.
        let baumarkt = [(6, 27, 21000), (8, 19, 26500), (10, 8, 18000)].map { Vorschau.Zahlung(datum: tag($0.0, $0.1), cent: $0.2, wer: "Baumarkt Muster") }
        let kueche = Vorschau.Zahlung(datum: tag(10, 9), cent: 90000, wer: "Baumarkt Muster")
        XCTAssertEqual(alltag(baumarkt)?.einmalige, [])
        XCTAssertEqual(alltag(baumarkt + [kueche])?.einmalige, [kueche])
    }

    /// Alle 15 Tage ein großer Einkauf ist Alltag: Höchstens einer je 30 Tage fällt heraus, der größte zuerst.
    func test_hoechstensEineEinmaligeJeDreissigTage() throws {
        let gross = (0..<12).map { Vorschau.Zahlung(datum: vor(10 + 15 * $0), cent: $0 % 2 == 0 ? 60000 : 50000, wer: "Laden \($0)") }
        let a = try XCTUnwrap(alltag(gross))
        XCTAssertEqual(a.einmalige.map(\.cent), [Int](repeating: 60000, count: 6))
        XCTAssertEqual(a.amTag, 4000, "702 € und 500 €, durch 30")
        XCTAssertEqual(alltag(gross, tage: 95)?.einmalige.count, 3)
        XCTAssertEqual([alltag(gross, tage: 95)?.tage, alltag(gross, tage: 200)?.tage], [95, 180], "so viele Tage nennt der Satz dazu")
    }

    func test_wenigUmsaetze() {
        func amTag(_ tage: Int) -> Int? {
            Vorschau.Alltag((1...tage).map { .init(datum: vor($0), cent: 1000) }, beginn: vor(tage), heute: heute, kalender)?.amTag
        }
        XCTAssertEqual([13, 14, 29, 30, 200].map(amTag), [nil, 1000, 1000, 1000, 1000], "unter 14 Tagen gibt es keinen")
        // Was älter ist als ein halbes Jahr, zählt nicht mehr. Heute ist noch nicht vorbei.
        XCTAssertEqual(alltag([.init(datum: vor(181), cent: 90000, wer: "Alt"), .init(datum: heute, cent: 90000, wer: "Neu")]), alltag())
    }

    // MARK: - Urteil

    func test_beispiel() throws {
        let v = try XCTUnwrap(vorschau(56000))
        XCTAssertEqual([v.fest, v.kommt, v.frei], [7000, 0, 49000])
        XCTAssertEqual([v.bedarfFest, v.bedarf, v.tief(puffer: 0)], [7000, 7000 + 14 * 2300, 16800])
        XCTAssertEqual(v.engster, 13, "ohne Eingang ist es der letzte Tag")
        XCTAssertEqual([v.urteil, v.urteil(52000), v.urteil(23000)], [.reicht, .knapp, .reichtNicht])
        XCTAssertEqual([v.luecke, vorschau(52000)?.luecke], [0, 4000], "33 € fehlen, auf 10 € aufgerundet")
    }

    /// „Reicht“ mit einer Woche Alltag Reserve, „Reicht nicht“, wenn mehr als eine Woche fehlt oder schon das Feste nicht passt.
    func test_genauAnDenGrenzen() throws {
        let v = try XCTUnwrap(vorschau(0))
        XCTAssertEqual([v.grenze, v.genug], [39200 - 16100, 39200 + 16100])
        XCTAssertEqual([v.urteil(v.grenze - 1), v.urteil(v.grenze), v.urteil(v.genug - 1), v.urteil(v.genug)], [.reichtNicht, .knapp, .knapp, .reicht])
        // Drei Tage vor dem Gehalt fehlt nie eine ganze Woche. Die Miete muss trotzdem drin sein.
        let kurz = try XCTUnwrap(vorschau(0, tage: 3, [.init(tag: 1, name: "Miete", cent: -60000)]))
        XCTAssertEqual([kurz.grenze, kurz.genug], [60000, 60000 + 3 * 2300 + 16100])
    }

    /// Was daneben steht, begründet das Urteil auf jeden Cent, und es ist der Tiefpunkt der Kurve.
    func test_urteilFolgtAusDenGezeigtenZahlen() throws {
        let mitEingang = [strom, .init(tag: 14, name: "Kindergeld", cent: 25900), .init(tag: 20, name: "Miete", cent: -40000)], a = try XCTUnwrap(alltag([reise]))
        for (tage, ereignisse) in [(14, [strom]), (30, mitEingang)] {
            for geld in stride(from: -20000, through: 160_000, by: 777) {
                let v = try XCTUnwrap(vorschau(geld, tage: tage, ereignisse)), rest = v.tief(puffer: 0)
                func kurve(_ amTag: Int) -> Prognose.Tag { Prognose.verlauf(tage, start: geld, amTag: amTag, ereignisse: ereignisse, heute: heute, kalender: kalender).tief }
                XCTAssertEqual([kurve(a.amTag).stand, kurve(a.amTag).tag], [rest, v.engster])
                XCTAssertEqual(v.urteil, rest >= 7 * a.amTag ? .reicht : rest < -7 * a.amTag || kurve(0).stand < 0 ? .reichtNicht : .knapp)
                XCTAssertEqual(v.frei + v.kommt - tage * a.amTag, Prognose.verlauf(tage, start: geld, amTag: a.amTag, ereignisse: ereignisse, heute: heute, kalender: kalender).last?.stand)
                XCTAssertEqual(v.tief(puffer: 20500), rest + 20500)
                XCTAssertEqual(v.urteil(geld + v.luecke), .reicht)
            }
        }
    }

    /// Kommt zwischendurch Geld, zählt der tiefste Punkt davor.
    func test_eingangHilftErstAbSeinemTag() throws {
        func mit(_ tag: Int, _ cent: Int) throws -> Vorschau { try XCTUnwrap(vorschau(0, tage: 30, [.init(tag: tag, name: "Kindergeld", cent: cent)])) }
        XCTAssertEqual([try mit(10, 500_000).engster, try mit(10, 500_000).bedarf], [9, 10 * 2300])
        XCTAssertEqual([try mit(10, 1000).engster, try mit(10, 1000).bedarf], [29, 30 * 2300 - 1000], "der reicht nicht bis zum Ende")
        XCTAssertEqual([try mit(0, 25900).kommt, try mit(30, 25900).kommt], [25900, 0], "nach dem letzten Tag kommt es zu spät")
        // Was erst am Gehaltstag abgeht, bezahlt das neue Gehalt.
        XCTAssertEqual(vorschau(0, [strom, .init(tag: 14, name: "Miete", cent: -90000)]), vorschau(0))
    }

    func test_ohneGenugUmsaetzeKeinUrteil() {
        XCTAssertNil(vorschau(52000, historie: 89))
        XCTAssertNotNil(vorschau(52000, historie: 90))
        XCTAssertNil(vorschau(52000, tage: 0))
        XCTAssertEqual([tag(8, 24), tag(1, 1)].map { Vorschau.fehlen(beginn: $0, heute: heute, kalender) }, [12, 0])
    }

    func test_ohneKlarenKontostandKeineZusage() throws {
        let v = try XCTUnwrap(vorschau(56000, unsicher: true))
        XCTAssertEqual([v.urteil, v.urteil(23000)], [.knapp, .reichtNicht])
    }

    func test_ohneAusgaben() throws {
        let v = try XCTUnwrap(Vorschau(verfuegbar: 0, alltag: .init([], beginn: tag(1, 1), heute: heute, kalender), ereignisse: [], tage: 14, beginn: tag(1, 1), heute: heute, kalender))
        XCTAssertEqual([v.urteil, v.urteil(-1)], [.reicht, .reichtNicht])
        XCTAssertEqual(v.alltag, .init(amTag: 0))
    }

    // MARK: - Früher

    func test_tagesstaende() {
        let heute = tag(11, 10)
        let b: [Vorschau.Zahlung] = [.init(datum: heute, cent: -500), .init(datum: tag(11, 9), cent: -1000), .init(datum: tag(11, 7), cent: 3000),
                                     .init(datum: tag(10, 1), cent: 99999)]
        XCTAssertEqual(Vorschau.tagesstaende(jetzt: 10000, b, tage: 5, heute: heute, kalender), [8500, 8500, 11500, 11500, 10500])
        XCTAssertEqual(Vorschau.tagesstaende(jetzt: 10000, b, tage: 0, heute: heute, kalender), [])
    }

    func test_ueblicherTiefststand() {
        // Am 1. kommen 1.000 €, am 28. ist alles weg bis auf 100, 200, 300, … €. Der laufende und der angebrochene Monat zählen nicht.
        let heute = tag(11, 10)
        var b: [Vorschau.Zahlung] = [], stand = 0
        for (i, monat) in (6...10).enumerated() {
            b.append(.init(datum: tag(monat, 1), cent: 100_000))
            let rest = (i + 1) * 10000, weg = stand + 100_000 - rest
            b.append(.init(datum: tag(monat, 28), cent: -weg))
            stand = rest
        }
        let tage = kalender.tage(von: tag(6, 1), bis: heute)
        let staende = Vorschau.tagesstaende(jetzt: stand, b, tage: tage, heute: heute, kalender)
        XCTAssertEqual(Vorschau.tiefststand(staende, heute: heute, kalender), 30000)
        XCTAssertNil(Vorschau.tiefststand(Array(staende.suffix(80)), heute: heute, kalender))
    }
}
