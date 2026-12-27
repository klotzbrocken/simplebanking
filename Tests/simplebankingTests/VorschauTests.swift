import XCTest
@testable import simplebanking

/// Das Beispiel aus dem Lastenheft und die Ränder der Rechnung. Dieselben Tests stehen im iPhone-Repo.
final class VorschauTests: XCTestCase {
    private let kalender: Calendar = {
        var k = Calendar(identifier: .gregorian)
        k.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return k
    }()

    private func tag(_ monat: Int, _ tag: Int, _ jahr: Int = 2026) -> Date {
        kalender.date(from: DateComponents(year: jahr, month: monat, day: tag))!
    }

    /// Täglich 12 €, samstags 48 € mehr, am 5. jedes Monats 150 € und einmal 800 €.
    private func alltag(bis heute: Date, tage: Int = 180) -> [Vorschau.Zahlung] {
        (1...tage).flatMap { zurueck -> [Vorschau.Zahlung] in
            let d = kalender.date(byAdding: .day, value: -zurueck, to: heute)!
            var cent = [1200]
            if kalender.component(.weekday, from: d) == 7 { cent.append(4800) }
            if kalender.component(.day, from: d) == 5 { cent.append(15000) }
            if d == tag(9, 14) { cent.append(80000) }
            return cent.map { .init(datum: d, cent: $0) }
        }
    }

    private func vorschau(_ verfuegbar: Int, tage: Int = 14, historie: Int = 180, fest: [Vorschau.Posten] = [.init(tag: 3, cent: 7000)],
                          eingaenge: [Vorschau.Posten] = [], erwartet: [Vorschau.Posten] = [], sonstige: [Vorschau.Zahlung] = [], davor: Int = 0,
                          dazu: [Vorschau.Zahlung] = [], unsicher: Bool = false) -> Vorschau? {
        let heute = tag(11, 10)
        return Vorschau(verfuegbar: verfuegbar, alltag: alltag(bis: heute, tage: historie) + dazu, fest: fest, eingaenge: eingaenge, erwartet: erwartet,
                        sonstige: sonstige, davor: davor, tage: tage,
                        beginn: kalender.date(byAdding: .day, value: -historie, to: heute)!, heute: heute, unsicher: unsicher, kalender)
    }

    func test_beispielAusDemLastenheft() throws {
        let v = try XCTUnwrap(vorschau(52000))
        XCTAssertEqual(v.bedarf.count, 167)
        XCTAssertEqual(v.spanne.von, 33400)
        XCTAssertEqual(v.spanne.bis, 48400)
        // Ohne die 70 € Strom: Das ist, was im Alltag weggeht. Daneben steht, was frei ist.
        XCTAssertEqual([v.alltag.von, v.alltag.bis, v.mittel, v.frei], [26000, 42000, 32760, 45000])
        XCTAssertEqual(v.grosse, [.init(datum: tag(9, 14), cent: 80000)])
        XCTAssertEqual(v.urteil, .reicht)
        XCTAssertEqual(v.urteil(48000), .knapp)
        XCTAssertEqual(v.urteil(30000), .reichtNicht)
        XCTAssertEqual(v.vonZehn, 10)
        XCTAssertEqual(v.luecke, 0)
    }

    func test_engsterTag() throws {
        let bisGehalt = try XCTUnwrap(vorschau(52000))
        XCTAssertEqual(bisGehalt.monat, 70200)
        XCTAssertEqual(bisGehalt.engster, 13, "ohne Eingang ist es der letzte")
        // Kommt am 10. Tag genug Geld, war es am Tag davor am engsten.
        XCTAssertEqual(vorschau(52000, tage: 30, erwartet: [.init(tag: 10, cent: 500_000)])?.engster, 9)
        // Ein kleiner Eingang reicht nicht bis zum Ende.
        XCTAssertEqual(vorschau(52000, tage: 30, erwartet: [.init(tag: 10, cent: 1000)])?.engster, 29)
    }

    /// Unter dem erwarteten Verlauf reicht es nicht, ab dem oberen Ende der Spanne reicht es, dazwischen ist es knapp.
    func test_dieDreiUrteile() throws {
        let v = try XCTUnwrap(vorschau(0))
        XCTAssertEqual([v.grenze, v.genug], [7000 + 32760, 7000 + 42000])
        XCTAssertEqual([v.urteil(v.grenze - 1), v.urteil(v.grenze), v.urteil(v.genug - 1), v.urteil(v.genug)], [.reichtNicht, .knapp, .knapp, .reicht])
        XCTAssertEqual(v.luecke, v.genug)
        XCTAssertEqual(v.vonZehn, 0)
    }

    /// Was daneben steht, begründet das Urteil: auf jeden Cent, mit und ohne Puffer.
    func test_urteilFolgtAusDenGezeigtenZahlen() throws {
        for geld in stride(from: -20000, through: 160_000, by: 777) {
            let v = try XCTUnwrap(vorschau(geld)), m = try XCTUnwrap(vorschau(geld, tage: 30, eingaenge: [.init(tag: 15, cent: 90000)], erwartet: [.init(tag: 14, cent: 95000)]))
            XCTAssertEqual(v.urteil, v.frei >= v.alltag.bis ? .reicht : v.frei >= v.mittel ? .knapp : .reichtNicht)
            XCTAssertTrue((v.alltag.von...v.alltag.bis).contains(v.mittel))
            for puffer in [0, 20500] {
                let t = m.tief(puffer: puffer)
                XCTAssertEqual(m.urteil, t.von >= puffer ? .reicht : t.stand >= puffer ? .knapp : .reichtNicht)
                XCTAssertTrue((t.von...t.bis).contains(t.stand))
            }
            XCTAssertEqual(m.urteil(geld + m.luecke), .reicht)
        }
    }

    /// Geld ohne Termin senkt nur, was im erwarteten Verlauf nötig ist. Ein „Reicht“ baut nie darauf.
    func test_unsicheresGeldMachtKeinReicht() throws {
        let sonstige = (1...180).map { Vorschau.Zahlung(datum: kalender.date(byAdding: .day, value: -$0, to: tag(11, 10))!, cent: 500) }
        let ohne = try XCTUnwrap(vorschau(0)), mit = try XCTUnwrap(vorschau(0, sonstige: sonstige))
        XCTAssertEqual([mit.kommt, ohne.kommt], [7000, 0])
        XCTAssertEqual([mit.grenze, mit.genug, mit.spanne.von], [ohne.grenze - 7000, ohne.genug, ohne.spanne.von])
        XCTAssertEqual([mit.urteil(35000), ohne.urteil(35000)], [.knapp, .reichtNicht])
    }

    /// Was bis zum Gehalt knapp ist, reicht nicht für 30 Tage.
    func test_dreissigTageNieBesserAlsBisZumGehalt() throws {
        let gehalt = [Vorschau.Posten(tag: 0, cent: 500_000)]
        XCTAssertEqual(try XCTUnwrap(vorschau(20000, tage: 30, eingaenge: gehalt, erwartet: gehalt)).urteil, .reicht)
        XCTAssertEqual(try XCTUnwrap(vorschau(20000, tage: 30, eingaenge: gehalt, erwartet: gehalt, davor: 49000)).urteil, .knapp)
    }

    /// Eine Abrechnung, die jeden Monat an denselben geht, ist groß, aber nicht selten. Sie gehört zum üblichen Monat.
    func test_monatlicheAbrechnungIstNichtSelten() throws {
        let karte = (5...10).map { Vorschau.Zahlung(datum: tag($0, 28), cent: 90000, wer: "Kartenbank Muster") }
        let v = try XCTUnwrap(vorschau(0, dazu: karte + [.init(datum: tag(8, 14), cent: 120_000, wer: "Autohaus Muster")]))
        XCTAssertEqual(v.grosse.map(\.wer), ["Autohaus Muster"])
        XCTAssertGreaterThan(v.monat, 150_000)
        // In zehn Tagen fällt sie meistens nicht an. Hätte es darum oft gereicht und jetzt trotzdem voraussichtlich nicht, bleibt der Blick zurück weg.
        let grenze = try XCTUnwrap(vorschau(0, tage: 10, dazu: karte)).grenze, kurz = try XCTUnwrap(vorschau(grenze - 1000, tage: 10, dazu: karte))
        XCTAssertGreaterThan(2 * kurz.bedarf.count { $0 <= kurz.verfuegbar }, kurz.bedarf.count)
        XCTAssertEqual(kurz.urteil, .reichtNicht)
        XCTAssertNil(kurz.vonZehn)
    }

    func test_einUeblicherMonat() {
        let heute = tag(11, 10)
        func monat(_ tage: Int) -> Int? {
            Vorschau.mittlererMonat((1...tage).map { .init(datum: kalender.date(byAdding: .day, value: -$0, to: heute)!, cent: 1000) },
                                    beginn: kalender.date(byAdding: .day, value: -tage, to: heute)!, heute: heute, kalender)
        }
        XCTAssertEqual([13, 14, 29, 30, 200].map(monat), [nil, 30000, 30000, 30000, 30000], "unter 14 Tagen gibt es keinen")
        XCTAssertEqual((0..<30).reduce(0) { $0 + Vorschau.anteil(70199, $1) }, 70199, "kein Cent geht verloren")
        XCTAssertEqual((0..<14).reduce(0) { $0 + Vorschau.anteil(70200, $1) }, 32760)
    }

    func test_ohneGenugUmsaetzeKeinUrteil() {
        XCTAssertNil(vorschau(52000, historie: 89))
        XCTAssertNotNil(vorschau(52000, historie: 90))
        // Bis zum Gehalt sind es 30 Tage: Dafür braucht es vier Monate.
        XCTAssertNil(vorschau(52000, tage: 30, historie: 119))
        XCTAssertNotNil(vorschau(52000, tage: 30, historie: 120))
        XCTAssertNil(vorschau(52000, tage: 0))
        XCTAssertEqual(Vorschau.fehlen(tage: 14, beginn: tag(8, 24), heute: tag(11, 10), kalender), 12)
        XCTAssertEqual(Vorschau.fehlen(tage: 14, beginn: tag(1, 1), heute: tag(11, 10), kalender), 0)
    }

    /// Bei genau dem Vierfachen darf kein einziger Zeitraum danebenliegen.
    func test_kurzerRueckblickIstStrenger() throws {
        let v = try XCTUnwrap(vorschau(0, tage: 30, historie: 120))
        XCTAssertEqual(v.spanne.bis, v.bedarf.last)
    }

    func test_ohneKlarenKontostandKeineZusage() throws {
        let v = try XCTUnwrap(vorschau(52000, unsicher: true))
        XCTAssertEqual(v.urteil, .knapp)
        XCTAssertEqual(v.urteil(30000), .reichtNicht)
    }

    /// Kommt zwischendurch Geld, zählt der tiefste Punkt davor.
    func test_eingangSenktNurWasDanachKommt() throws {
        let ohne = try XCTUnwrap(vorschau(0)), sofort = try XCTUnwrap(vorschau(0, eingaenge: [.init(tag: 0, cent: 500_00)]))
        let spaet = try XCTUnwrap(vorschau(0, eingaenge: [.init(tag: 13, cent: 500_00)]))
        XCTAssertLessThan(try XCTUnwrap(sofort.bedarf.last), try XCTUnwrap(ohne.bedarf.first))
        XCTAssertGreaterThan(spaet.spanne.bis, sofort.spanne.bis)
        XCTAssertLessThan(spaet.spanne.bis, ohne.spanne.bis)
        // Was erst am Gehaltstag abgeht, bezahlt das neue Gehalt.
        XCTAssertEqual(vorschau(0, fest: [.init(tag: 3, cent: 7000), .init(tag: 14, cent: 90000)]), ohne)
        // Überfälliges geht heute ab.
        XCTAssertEqual(vorschau(0, fest: [.init(tag: -2, cent: 7000)])?.bedarf, ohne.bedarf)
    }

    func test_ohneAusgaben() throws {
        let heute = tag(11, 10)
        let v = try XCTUnwrap(Vorschau(verfuegbar: 0, alltag: [], fest: [], tage: 14, beginn: tag(1, 1), heute: heute, kalender))
        XCTAssertEqual(v.urteil, .reicht)
        XCTAssertEqual(v.urteil(-1), .reichtNicht)
        XCTAssertEqual([v.alltag.von, v.alltag.bis, v.mittel], [0, 0, 0])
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
