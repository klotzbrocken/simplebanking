import XCTest
@testable import simplebanking

/// „Reicht mein Geld?“ an ganzen Konten, mit erfundenen Daten. Dieselben Fälle prüft `ReichweiteTests` auf dem iPhone,
/// die Rechnung selbst `VorschauTests`.
final class ReichweiteTests: XCTestCase {
    private func tag(_ t: Int, _ m: Int, _ j: Int = 2026) -> Date { Calendar.current.date(from: DateComponents(year: j, month: m, day: t))! }
    private var heute: Date { tag(10, 11).addingTimeInterval(18.5 * 3600) }
    private let zuordnung = RecurringAssignments.decode("")

    private func buchung(_ name: String, _ betrag: Double, _ d: Date, vorgemerkt: Bool = false, zweck: String = "Danke", code: String? = nil) -> TransactionsResponse.Transaction {
        let seite = TransactionsResponse.Party(name: name, fullName: name, iban: nil, bic: nil), datum = AbosForecast.dayKey(d)
        return .init(bookingDate: datum, valueDate: datum, status: vorgemerkt ? "pending" : "booked", endToEndId: nil,
                     amount: .init(currency: "EUR", amount: String(format: "%.2f", betrag)), creditor: betrag < 0 ? seite : nil,
                     debtor: betrag < 0 ? nil : seite, remittanceInformation: [zweck], additionalInformation: nil, purposeCode: code)
    }

    /// Das Beispiel aus dem Lastenheft als Konto: täglich 12 €, samstags 48 € mehr, am 5. jedes Monats 150 € und einmal 800 €.
    /// Dazu Strom für 70 € am 13. und Gehalt am 24.
    private func historie(_ tage: Int = 180) -> [TransactionsResponse.Transaction] {
        let kalender = Calendar.current
        return (1...tage).flatMap { zurueck -> [TransactionsResponse.Transaction] in
            let d = kalender.date(byAdding: .day, value: -zurueck, to: kalender.startOfDay(for: heute))!, t = kalender.component(.day, from: d)
            var b = [buchung("Bäckerei Muster", -12, d)]
            if kalender.component(.weekday, from: d) == 7 { b.append(buchung("Supermarkt Muster", -48, d)) }
            if t == 5 { b.append(buchung("Laden \(["Nord", "Süd", "West", "Ost"][kalender.component(.month, from: d) % 4])", -150, d)) }
            if t == 13 { b.append(buchung("Stadtwerke Muster", -70, d, zweck: "Abschlag Strom")) }
            if t == 24 { b.append(buchung("Werkstatt Muster", 2100, d, zweck: "Lohn", code: "SALA")) }
            if d == tag(14, 9) { b.append(buchung("Reisebüro Muster", -800, d)) }
            return b
        }
    }

    private func konto(_ saldo: Double?, _ b: [TransactionsResponse.Transaction]? = nil, gehaltAm: Date? = nil, ohneGehalt: Bool = false,
                       heute: Date? = nil) -> Reichweite.Konto {
        let b = b ?? historie(), heute = heute ?? self.heute
        return .init(buchungen: b, gebucht: b.compactMap(Reichweite.Buchung.init),
                     liste: Verpflichtungen.liste(buchungen: b, dauerauftraege: [], zuordnung: zuordnung, jetzt: heute),
                     zuordnung: zuordnung, saldo: saldo, gehalt: ohneGehalt ? nil : (gehaltAm ?? tag(24, 11), 24), heute: heute)
    }

    func test_beispielAusDemLastenheft() throws {
        let v = try XCTUnwrap(Reichweite.vorschau(konto(520)))
        XCTAssertEqual([v.tage, v.rueckblick, v.verfuegbar], [14, 180, 52000])
        XCTAssertEqual([v.frei, v.alltag.von, v.alltag.bis, v.mittel, v.kommt], [45000, 26000, 42000, 32760, 0])
        XCTAssertEqual(v.grosse.map(\.cent), [80000])
        XCTAssertEqual([520, 480, 300].map { Reichweite.vorschau(konto($0))?.urteil }, [.reicht, .knapp, .reichtNicht])
    }

    func test_pufferUndVorgemerktesSindNichtFrei() throws {
        let tanken = buchung("Tankstelle Muster", -40, heute, vorgemerkt: true)
        var k = konto(600, historie() + [tanken])
        k.pufferCent = 5000
        XCTAssertEqual(try XCTUnwrap(Reichweite.vorschau(k)).verfuegbar, 51000)
        k.enthalten = true
        XCTAssertEqual(try XCTUnwrap(Reichweite.vorschau(k)).verfuegbar, 55000, "hat die Bank schon abgezogen")
        // Eine Terminüberweisung geht erst an ihrem Tag ab und steckt darum im Bedarf.
        var t = konto(600, historie() + [tanken, buchung("Handwerker Muster", -100, tag(20, 11), vorgemerkt: true)])
        t.pufferCent = 5000
        let v = try XCTUnwrap(Reichweite.vorschau(t))
        XCTAssertEqual([v.verfuegbar, v.spanne.bis], [51000, 58400])
    }

    func test_keinUrteilOhneGrundlage() {
        XCTAssertNil(Reichweite.vorschau(konto(520, historie(80))))
        XCTAssertEqual(Reichweite.fehlendeTage(konto(520, historie(80))), 10)
        XCTAssertEqual(Reichweite.fehlendeTage(konto(520)), 0)
        // Das Gehalt vom 24. fehlt noch: Bis wann das Geld reichen muss, weiß dann niemand.
        XCTAssertNil(Reichweite.vorschau(konto(520, heute: tag(26, 11))))
        XCTAssertNil(Reichweite.vorschau(konto(nil)))
        // Ohne zu wissen, was im Betrag steckt, gibt es kein „Reicht“.
        var unklar = konto(520)
        unklar.unsicher = true
        XCTAssertEqual(Reichweite.vorschau(unklar)?.urteil, .knapp)
    }

    /// Über das Gehalt hinaus zählt es erst, wenn es viermal kam, und einen Tag später.
    func test_derNaechsteMonat() throws {
        let v = try XCTUnwrap(Reichweite.vorschau(konto(520), monat: true))
        XCTAssertEqual(v.tage, 30)
        XCTAssertEqual(v.urteil, .knapp, "bis zum 25. fehlt ein Tag mehr als bis zum Gehalt")
        let neu = historie().filter { $0.parsedAmount < 0 || $0.bookingDate! >= "2026-08-01" }
        XCTAssertNil(Reichweite.vorschau(konto(520, neu), monat: true))
        // Ohne Gehalt gilt der Monat, und nichts füllt das Konto auf.
        let ohne = konto(520, historie().filter { $0.parsedAmount < 0 }, ohneGehalt: true)
        XCTAssertEqual(Reichweite.vorschau(ohne)?.tage, 30)
        XCTAssertEqual(Reichweite.vorschau(ohne)?.urteil, .reichtNicht)
    }

    /// „Knapp bis zum Gehalt“ und „Reicht für 30 Tage“ wären zwei Antworten auf dieselbe Frage.
    func test_dreissigTageSindNieBesserAlsBisZumGehalt() throws {
        let rang: [Vorschau.Urteil: Int] = [.reichtNicht: 0, .knapp: 1, .reicht: 2]
        for saldo in stride(from: 100.0, through: 1000, by: 45) {
            let v = try XCTUnwrap(Reichweite.vorschau(konto(saldo))), m = try XCTUnwrap(Reichweite.vorschau(konto(saldo), monat: true))
            XCTAssertLessThanOrEqual(try XCTUnwrap(rang[m.urteil]), try XCTUnwrap(rang[v.urteil]), "\(saldo)")
        }
        // Soll ein Gehalt kommen, das die Umsätze nicht zeigen, reicht das Urteil nur bis dahin.
        let unbekannt = konto(520, historie().filter { $0.parsedAmount < 0 })
        XCTAssertNotNil(Reichweite.vorschau(unbekannt))
        XCTAssertNil(Reichweite.vorschau(unbekannt, monat: true))
        // Kommt das Gehalt erst in 34 Tagen, ist „30 Tage“ dieselbe Frage und steht nicht noch einmal da.
        let spaet = Reichweite.lage(konto(1000, gehaltAm: tag(24, 12), heute: tag(20, 11)))
        XCTAssertEqual(spaet.vorschau?.tage, 34)
        XCTAssertNil(spaet.monat)
    }

    /// Der Untermieter zahlt am 20., zwei Flohmärkte abwechselnd alle zehn Tage. Eingeplant wird beides, ein „Reicht“ baut nicht darauf.
    func test_wasVorDemGehaltNochHereinkommt() throws {
        let kalender = Calendar.current, h = kalender.startOfDay(for: heute)
        let miete = (7...10).map { buchung("Untermieter Muster", 100, tag(20, $0)) }
        let markt = stride(from: 5, to: 180, by: 10).map { buchung($0 % 20 == 5 ? "Flohmarkt Nord" : "Flohmarkt Süd", 20, kalender.date(byAdding: .day, value: -$0, to: h)!) }
        let ohne = try XCTUnwrap(Reichweite.vorschau(konto(520))), v = try XCTUnwrap(Reichweite.vorschau(konto(520, historie() + miete + markt)))
        XCTAssertEqual([v.kommt, v.frei, v.genug], [10000 + 2800, ohne.frei, ohne.genug])
        XCTAssertEqual([v.engster, v.grenze], [9, 7000 + 23400 - 2000], "am 19. ist die Miete noch nicht da")
    }

    /// Kurve und Urteil sind eine Rechnung: derselbe Tiefpunkt, am selben Tag.
    func test_kurveUndUrteilNennenDenselbenTiefpunkt() throws {
        for (saldo, ohneGehalt) in [(520.0, false), (300, false), (900, true)] {
            var k = konto(saldo, ohneGehalt: ohneGehalt)
            k.pufferCent = 5000
            let l = Reichweite.lage(k), v = try XCTUnwrap(l.monat ?? l.vorschau), e = try XCTUnwrap(l.prognose)
            XCTAssertEqual([e.tage.count, e.tief.stand, e.tief.tag], [30, v.tief(puffer: 5000).stand, v.engster], "\(saldo)")
            XCTAssertEqual(e.start, Int(saldo * 100))
        }
        // Ohne Urteil, weil Umsätze fehlen, gibt es die Kurve trotzdem.
        let jung = Reichweite.lage(konto(520, historie(40)))
        XCTAssertNil(jung.vorschau)
        XCTAssertNotNil(jung.prognose)
    }

    func test_beendeterVertragZaehltImAlltag() throws {
        let b = historie().filter { $0.creditor?.name != "Stadtwerke Muster" || $0.bookingDate! < "2026-09-01" }
        let v = try XCTUnwrap(Reichweite.vorschau(konto(520, b)))
        XCTAssertEqual(v.spanne.von, 26400)
        XCTAssertGreaterThan(v.bedarf.max()!, 41400)
    }

    func test_trefferquote() {
        XCTAssertNil(Reichweite.trefferquote(konto(520)), "aus 180 Tagen lässt sich nur einmal prüfen")
        XCTAssertEqual(Reichweite.trefferquote(konto(520, historie(330))), .init(richtig: 4, von: 5), "nur im September kamen 800 € dazu")
        XCTAssertEqual(Reichweite.trefferquote(konto(520, historie(330) + [buchung("Unfallhilfe Muster", -900, tag(5, 10))]))?.richtig, 3)
    }

    func test_wasImJahrKommt() {
        let steuer = [(16, 1), (16, 4), (16, 7), (16, 10)].map { buchung("Stadtkasse Muster", -60, tag($0.0, $0.1), zweck: "Grundsteuer") }
        let jahr = Reichweite.imJahr(konto(520, steuer + historie()))
        XCTAssertEqual(jahr.map(\.termin), [tag(16, 1, 2027), tag(16, 4, 2027), tag(16, 7, 2027), tag(16, 10, 2027)])
        XCTAssertEqual(jahr.map(\.cent), [6000, 6000, 6000, 6000])
    }

    func test_tiefststand() throws {
        // Am Abend vor dem Gehalt steht das Konto am tiefsten. Von fünf vollen Monaten ist der August der mittlere.
        let danach = historie().filter { $0.bookingDate! > "2026-08-23" }.reduce(0) { $0 + $1.parsedAmount }
        XCTAssertEqual(Reichweite.lage(konto(520)).tief, Int((520 - danach) * 100))
    }

    /// Zwei Zahler: Es gilt der Hauptjob, und der Tag kommt aus den Eingängen.
    func test_gehaltstagLerntAusDenEingaengen() {
        let neben = [8, 9, 10].map { buchung("Kino Muster", 300, tag(2, $0), zweck: "Lohn Aushilfe", code: "SALA") }
        let tage = Reichweite.gehaelter(historie() + neben, heute: heute)
        XCTAssertEqual(tage.last, tag(24, 10))
        XCTAssertEqual(Reichweite.erkannterTag(tage, heute: heute), 24)
        XCTAssertNil(Reichweite.erkannterTag(tage, heute: tag(30, 12)), "seit über zwei Monaten kam nichts")
        XCTAssertNil(Reichweite.erkannterTag([], heute: heute))
    }

    /// Nach einer Pause, die länger war als der Abruf zurückreicht, fehlen Umsätze. Dann gibt es erst wieder ein Urteil, wenn genug da sind.
    func test_lueckeNachLangerPause() {
        let slot = "test-luecke-pause", d = UserDefaults.standard
        defer { [Reichweite.umsaetzeBis(slot), Reichweite.lueckenlosAb(slot)].forEach(d.removeObject) }
        func ab() -> String? { d.string(forKey: Reichweite.lueckenlosAb(slot)) }
        Reichweite.abgerufen(slotId: slot, ab: "2026-05-01", heute: "2026-08-01")
        XCTAssertNil(ab())
        Reichweite.abgerufen(slotId: slot, ab: "2026-07-25", heute: "2026-08-20")
        XCTAssertNil(ab(), "der letzte Abruf reicht bis in dieses Fenster")
        Reichweite.abgerufen(slotId: slot, ab: "2026-09-11", heute: "2026-11-10")
        XCTAssertEqual(ab(), "2026-09-11")
        Reichweite.abgerufen(slotId: slot, ab: "2026-11-03", heute: "2026-11-10")
        XCTAssertEqual(ab(), "2026-09-11", "ein kurzer Abruf danach ändert nichts")
        Reichweite.abgerufen(slotId: slot, ab: "2026-08-01", heute: "2026-11-10")
        XCTAssertEqual(ab(), "2026-08-01", "ein tieferer schließt sie")

        var k = konto(520)
        k.lueckenlosAb = tag(20, 8)
        XCTAssertNil(Reichweite.vorschau(k))
        XCTAssertEqual(Reichweite.fehlendeTage(k), 8)
        XCTAssertNil(Reichweite.lage(k).tief, "seit dem 20.8. sind nur zwei volle Monate da")
    }

    // MARK: - Was die App dazu sagt

    func test_lageNenntDenGrund() {
        let l = Reichweite.lage(konto(520))
        XCTAssertEqual(l.vorschau?.urteil, .reicht)
        XCTAssertNil(l.grund)
        XCTAssertNil(l.konto, "alle Buchungen nur für das gezeigte Konto")
        XCTAssertEqual(Reichweite.lage(konto(520, historie(80))).grund, .umsaetze(tage: 10))
        XCTAssertEqual(Reichweite.lage(konto(520, heute: tag(26, 11))).grund, .gehaltFehlt)
        XCTAssertNil(Reichweite.lage(konto(nil)).grund, "ohne Kontostand gibt es nichts zu erklären")
        var dispo = konto(nil)
        dispo.dispoOffen = true
        XCTAssertEqual(Reichweite.lage(dispo).grund, .dispo)
    }

    @MainActor func test_worte() throws {
        func klar(_ s: String?) -> String? { s?.replacingOccurrences(of: "\u{A0}", with: " ") }
        let l = Reichweite.lage(konto(520)), v = try XCTUnwrap(l.vorschau), am = BalanceSubMetricsLabel.kurzdatum(tag(24, 11))
        XCTAssertEqual(v.titel(bis: l.termin), L10n.t("Reicht bis \(am)", "Enough until \(am)"))
        XCTAssertEqual(l.kurz?.text, v.titel(bis: l.termin))
        XCTAssertEqual(l.kurz?.bis, tag(24, 11))
        XCTAssertEqual(klar(v.satz(bis: l.termin, pufferCent: 0, heute: l.heute)),
                       L10n.t("Frei sind 450 €, wenn nur noch Festes abgeht. Der Alltag, also alles andere, kostete zuletzt in gleich langer Zeit im Mittel 328 €, mal 260 €, mal 420 €.",
                              "450 € is free if only fixed costs go out. Everyday spending, meaning everything else, has lately come to about 328 € over the same number of days, sometimes 260 €, sometimes 420 €."))
        // Reicht es nicht einmal für das Feste, steht da, was fehlt. Liegt nur der Puffer darunter, fehlt nichts.
        for (saldo, puffer, anfang) in [(-20.0, 0, L10n.t("Schon für die festen Posten fehlen 90 €. ", "You're 90 € short for the fixed costs alone. ")),
                                        (100, 5000, L10n.t("Frei ist bis dahin nichts. ", "Nothing is free until then. "))] {
            var k = konto(saldo)
            k.pufferCent = puffer
            let satz = try XCTUnwrap(Reichweite.vorschau(k)).satz(bis: l.termin, pufferCent: puffer, heute: l.heute)
            XCTAssertTrue(klar(satz)?.hasPrefix(anfang) == true, satz)
        }
        XCTAssertEqual(v.frueher, L10n.t("In 10 von 10 vergleichbaren Zeiträumen hätte es gereicht.", "It would have been enough in 10 out of 10 comparable periods."))
        // Mit dem Gehalt dazwischen zählt der tiefste Stand, und der liegt am Tag davor. Sein Datum bringt den Punkt schon mit.
        let m = try XCTUnwrap(l.monat).satz(bis: nil, pufferCent: 5000, heute: l.heute), davor = BalanceSubMetricsLabel.kurzdatum(tag(23, 11))
        XCTAssertFalse(m.contains(".."), m)
        XCTAssertTrue(klar(m)?.hasPrefix(L10n.t("Am tiefsten steht das Konto voraussichtlich am \(davor) mit 172 €. ", "The balance is probably lowest on \(davor), at 172 €. ")) == true, m)
        // Sagt die Bank nicht, was im Stand steckt, steht das dabei: Sonst sähe es nach „Reicht“ aus.
        var unklar = konto(520)
        unklar.unsicher = true
        let u = try XCTUnwrap(Reichweite.vorschau(unklar))
        XCTAssertNotEqual(u.satz(bis: l.termin, pufferCent: 0, heute: l.heute), v.satz(bis: l.termin, pufferCent: 0, heute: l.heute))
        // Der Hinweis nennt denselben Tag und denselben Stand.
        let arm = Reichweite.lage(konto(300)), karte = try XCTUnwrap(AttentionInboxDetector.geldKnapp(arm, slot: "s1", konto: nil, seit: nil))
        XCTAssertTrue(karte.body.contains(davor), karte.body)
        XCTAssertTrue(klar(karte.detail)?.contains(L10n.t("-98 €", "-98 €")) == true, karte.detail ?? "")
        XCTAssertNil(AttentionInboxDetector.geldKnapp(l, slot: "s1", konto: nil, seit: nil))
        XCTAssertEqual(Reichweite.lage(konto(520, ohneGehalt: true)).kurz?.text, L10n.t("30 Tage: Reicht wohl nicht", "30 days: Probably not enough"))
    }

    @MainActor func test_nachEinerUeberweisung() {
        let l = Reichweite.lage(konto(520)), am = BalanceSubMetricsLabel.kurzdatum(tag(24, 11))
        XCTAssertNil(l.danach(1000), "es reicht weiter")
        XCTAssertEqual(l.danach(4000), L10n.t("Danach: Knapp bis \(am)", "Afterwards: Tight until \(am)") + (am.hasSuffix(".") ? "" : "."))
        XCTAssertNotNil(l.danach(40000, am: tag(23, 11)))
        XCTAssertNil(l.danach(40000, am: tag(24, 11)), "dann ist das Gehalt da")
        XCTAssertNil(Reichweite.lage(konto(nil)).danach(4000))
    }

    /// Ausgeholfen wird nur, wo danach noch genug liegt.
    @MainActor func test_anderesKontoHilft() {
        let stand = ReichweiteStand(), konten = ["knapp", "arm", "reich"].map { BankSlot(id: $0, iban: "", displayName: $0, logoId: nil) }
        stand.lagen = ["knapp": Reichweite.lage(konto(300)), "arm": Reichweite.lage(konto(600)), "reich": Reichweite.lage(konto(900))]
        XCTAssertEqual(stand.hilft(20000, slotId: "knapp", konten: konten)?.id, "reich")
        XCTAssertNil(stand.hilft(80000, slotId: "knapp", konten: konten))
        XCTAssertNil(stand.hilft(20000, slotId: "reich", konten: konten), "sich selbst hilft ein Konto nicht")
    }

    func test_gehaltstagWirdGemerkt() throws {
        let slot = "test-gehaltstag", k = Calendar.current
        defer { UserDefaults.standard.removeObject(forKey: "simplebanking.slotSettings.\(slot)") }
        let monat = try XCTUnwrap(k.dateInterval(of: .month, for: Date())?.start)
        let b = (1...3).map { buchung("Werkstatt Muster", 2100, k.date(byAdding: DateComponents(month: -$0, day: 14), to: monat)!, zweck: "Lohn", code: "SALA") }
        var neu: [String: Int?] = [:]
        let (cfg, letztes) = Reichweite.gehaltLernen(b, slotId: slot, &neu)
        XCTAssertEqual([neu[slot] ?? nil, cfg.erkannterGehaltstag, cfg.effectiveSalaryDay], [15, 15, 15])
        XCTAssertEqual(letztes, k.date(byAdding: DateComponents(month: -1, day: 14), to: monat))
        BankSlotSettingsStore.save(cfg, slotId: slot)
        neu = [:]
        XCTAssertEqual(Reichweite.gehaltLernen(b, slotId: slot, &neu).0.effectiveSalaryDay, 15)
        XCTAssertTrue(neu.isEmpty, "nichts Neues, also auch nichts zu speichern")
        // Kam zwei Monate lang keins, gilt wieder die Vorgabe. Ein selbst gewählter Tag geht immer vor.
        XCTAssertEqual(Reichweite.gehaltLernen([], slotId: slot, &neu).0.effectiveSalaryDay, 1)
        var eigen = cfg
        eigen.salaryDay = 28
        XCTAssertEqual(eigen.effectiveSalaryDay, 28)
    }

    /// „Anfang“ und „Mitte“ heißen „um den 1.“ und „um den 15. herum“. Kommt das Gehalt um den 10., rechnete die App sonst fünf Tage zu weit.
    func test_ungefaehrerGehaltstagNimmtDenErkannten() {
        func tag(_ wahl: Int, eigener: Int = 1, _ erkannt: Int?) -> Int {
            var s = BankSlotSettings(salaryDay: eigener, salaryDayPreset: wahl)
            s.erkannterGehaltstag = erkannt
            return s.effectiveSalaryDay
        }
        XCTAssertEqual([10, 15, 20, 9, 21, nil].map { tag(1, $0) }, [10, 15, 20, 15, 15, 15])
        XCTAssertEqual([27, 31, 1, 6, 26, 7, nil].map { tag(0, $0) }, [27, 31, 1, 6, 1, 1, 1])
        XCTAssertEqual([tag(2, 23), tag(2, eigener: 28, 27), tag(2, nil)], [23, 28, 1], "ein genauer Tag gilt genau")
    }

    /// CLI und MCP-Server lassen sich von hier nicht importieren, darum am Quelltext: Sie lesen, was die App schreibt.
    func test_schnappschussTraegtDasUrteil() throws {
        let gesichert = try? Data(contentsOf: MCPSchnappschuss.dateiURL)
        defer {
            if let gesichert { try? gesichert.write(to: MCPSchnappschuss.dateiURL, options: .atomic) } else { try? FileManager.default.removeItem(at: MCPSchnappschuss.dateiURL) }
        }
        func geschrieben(_ k: Reichweite.Konto) throws -> [String: Any] {
            try? FileManager.default.removeItem(at: MCPSchnappschuss.dateiURL)
            MCPSchnappschuss.schreibe(slotId: "s1", bankName: "Testbank", gehaltstag: 24, zyklusStart: tag(24, 10), zyklusEnde: tag(24, 11), liste: [],
                                      offen: LeftToPayCalculator.Offen(), zuordnung: zuordnung, lage: Reichweite.lage(k))
            let wurzel = try JSONSerialization.jsonObject(with: Data(contentsOf: MCPSchnappschuss.dateiURL)) as? [String: Any]
            return try XCTUnwrap((wurzel?["slots"] as? [String: Any])?["s1"] as? [String: Any])
        }
        let k = try geschrieben(konto(520)), bis = try XCTUnwrap(k["forecast_until_salary"] as? [String: Any])
        XCTAssertEqual([bis["verdict"], bis["until"]].map { $0 as? String }, ["enough", "2026-11-24"])
        XCTAssertEqual(["days", "free_eur", "low_spending_eur", "expected_spending_eur", "high_spending_eur"].map { (bis[$0] as? NSNumber)?.doubleValue.rounded() }, [14, 450, 260, 328, 420])
        let monat = try XCTUnwrap(k["forecast_30_days"] as? [String: Any])
        XCTAssertEqual([monat["until"], monat["lowest_on"]].map { $0 as? String }, ["2026-12-10", "2026-11-23"])
        XCTAssertEqual((monat["lowest_balance_eur"] as? NSNumber)?.doubleValue, 122.4)
        let ohne = try geschrieben(konto(520, historie(80)))
        XCTAssertTrue(ohne["forecast_until_salary"] == nil && ohne["forecast_30_days"] == nil, "ohne Urteil kein Eintrag")

        let cli = try Quelltext.quelle("Sources/simplebanking-cli/Auswertung.swift"), mcp = try Quelltext.quelle("Sources/simplebanking-mcp/BankingTools.swift")
        for feld in ["forecast_until_salary", "forecast_30_days"] { XCTAssertTrue(cli.contains("\"\(feld)\"") && mcp.contains("\"\(feld)\""), feld) }
        for feld in ["verdict", "until", "free_eur", "low_spending_eur", "expected_spending_eur", "high_spending_eur"] { XCTAssertTrue(bis[feld] != nil && cli.contains("\"\(feld)\""), feld) }
        for feld in ["lowest_balance_eur", "lowest_balance_from_eur", "lowest_balance_to_eur"] { XCTAssertTrue(monat[feld] != nil && cli.contains("\"\(feld)\""), feld) }
        for wort in ["enough", "tight"] { XCTAssertTrue(cli.contains("\"\(wort)\""), wort) }
    }
}
