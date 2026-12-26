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
                          eingaenge: [Vorschau.Posten] = [], unsicher: Bool = false) -> Vorschau? {
        let heute = tag(11, 10)
        return Vorschau(verfuegbar: verfuegbar, alltag: alltag(bis: heute, tage: historie), fest: fest, eingaenge: eingaenge, tage: tage,
                        beginn: kalender.date(byAdding: .day, value: -historie, to: heute)!, heute: heute, unsicher: unsicher, kalender)
    }

    func test_beispielAusDemLastenheft() throws {
        let v = try XCTUnwrap(vorschau(52000))
        XCTAssertEqual(v.bedarf.count, 167)
        XCTAssertEqual(v.spanne.von, 33400)
        XCTAssertEqual(v.spanne.bis, 48400)
        XCTAssertEqual(v.gerundet.von, 330)
        XCTAssertEqual(v.gerundet.bis, 490)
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
        XCTAssertEqual(vorschau(52000, tage: 30, eingaenge: [.init(tag: 10, cent: 500_000)])?.engster, 9)
        // Ein kleiner Eingang reicht nicht bis zum Ende.
        XCTAssertEqual(vorschau(52000, tage: 30, eingaenge: [.init(tag: 10, cent: 1000)])?.engster, 29)
    }

    /// 23 von 167 Zeiträumen dürfen teurer sein, der 24. kippt das „Reicht“.
    func test_grenzeZwischenReichtUndKnapp() throws {
        let v = try XCTUnwrap(vorschau(0)), genug = v.luecke
        XCTAssertEqual(v.bedarf.count { $0 > genug } <= 23, true)
        XCTAssertEqual(v.urteil(genug), .reicht)
        XCTAssertEqual(v.urteil(genug - 1), .knapp)
        XCTAssertGreaterThan(v.bedarf.count { $0 > genug - 1 }, 23)
        XCTAssertEqual(v.urteil, .reichtNicht)
        XCTAssertEqual(v.vonZehn, 0)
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
        let v = try XCTUnwrap(vorschau(0, tage: 30, historie: 120)), teuerster = try XCTUnwrap(v.bedarf.last)
        XCTAssertEqual(v.urteil(teuerster), .reicht)
        XCTAssertEqual(v.urteil(teuerster - 1), .knapp)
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
        XCTAssertEqual(v.gerundet.bis, 0)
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
