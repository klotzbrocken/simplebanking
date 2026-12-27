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

    /// Nach dem Strom bleiben 490 €. Ein normaler Tag kostet 23 €, die Reise für 800 € war einmalig.
    func test_beispiel() throws {
        let v = try XCTUnwrap(Reichweite.vorschau(konto(560)))
        XCTAssertEqual([v.tage, v.verfuegbar, v.fest, v.frei, v.kommt], [14, 56000, 7000, 49000, 0])
        XCTAssertEqual([v.alltag.amTag, v.bedarf], [2300, 7000 + 14 * 2300])
        XCTAssertEqual(v.alltag.einmalige.map(\.cent), [80000])
        XCTAssertEqual([560, 520, 230].map { Reichweite.vorschau(konto($0))?.urteil }, [.reicht, .knapp, .reichtNicht])
    }

    func test_pufferUndVorgemerktesSindNichtFrei() throws {
        let tanken = buchung("Tankstelle Muster", -40, heute, vorgemerkt: true)
        var k = konto(600, historie() + [tanken])
        k.pufferCent = 5000
        XCTAssertEqual(try XCTUnwrap(Reichweite.vorschau(k)).frei, 60000 - 5000 - 4000 - 7000)
        k.enthalten = true
        XCTAssertEqual(try XCTUnwrap(Reichweite.vorschau(k)).frei, 60000 - 5000 - 7000, "hat die Bank schon abgezogen")
        // Eine Terminüberweisung geht erst an ihrem Tag ab.
        var t = konto(600, historie() + [tanken, buchung("Handwerker Muster", -100, tag(20, 11), vorgemerkt: true)])
        t.pufferCent = 5000
        XCTAssertEqual(try XCTUnwrap(Reichweite.vorschau(t)).frei, 60000 - 5000 - 4000 - 7000 - 10000)
    }

    func test_keinUrteilOhneGrundlage() {
        XCTAssertNil(Reichweite.vorschau(konto(520, historie(80))))
        XCTAssertEqual(Reichweite.fehlendeTage(konto(520, historie(80))), 10)
        XCTAssertEqual(Reichweite.fehlendeTage(konto(520)), 0)
        // Das Gehalt vom 24. fehlt noch: Bis wann das Geld reichen muss, weiß dann niemand.
        XCTAssertNil(Reichweite.vorschau(konto(520, heute: tag(26, 11))))
        XCTAssertNil(Reichweite.vorschau(konto(nil)))
        // Ohne zu wissen, was im Betrag steckt, gibt es kein „Reicht“.
        var unklar = konto(560)
        unklar.unsicher = true
        XCTAssertEqual(Reichweite.vorschau(unklar)?.urteil, .knapp)
    }

    /// Kommt kein Gehalt, zählen die nächsten 30 Tage. Kommt es später, reicht das Urteil bis dahin.
    func test_wieWeitDasUrteilReicht() throws {
        let ohne = try XCTUnwrap(Reichweite.vorschau(konto(700, historie().filter { $0.parsedAmount < 0 }, ohneGehalt: true)))
        XCTAssertEqual([ohne.tage, ohne.bedarf], [30, 7000 + 30 * 2300])
        XCTAssertEqual(Reichweite.vorschau(konto(1000, gehaltAm: tag(24, 12), heute: tag(20, 11)))?.tage, 34)
    }

    /// Der Untermieter zahlt am 20., vom eigenen Konto kommt am 15. etwas herüber: Darauf ist Verlass. Zwei Flohmärkte alle zehn Tage und
    /// eine Tante zählen erst, wenn das Geld da ist.
    func test_nurFesteEinnahmenZaehlen() throws {
        OwnPartyRegistry.registrieren(slotId: "test-eigen", iban: nil, inhaber: "Erika Musterfrau")
        defer { OwnPartyRegistry.leeren() }
        let kalender = Calendar.current, h = kalender.startOfDay(for: heute)
        let miete = (7...10).map { buchung("Untermieter Muster", 100, tag(20, $0)) }, eigen = (8...10).map { buchung("Erika Musterfrau", 50, tag(15, $0), zweck: "Übertrag") }
        XCTAssertTrue(eigen.compactMap(Reichweite.Buchung.init).allSatisfy(\.eigen))
        let markt = stride(from: 5, to: 180, by: 10).map { buchung($0 % 20 == 5 ? "Flohmarkt Nord" : "Flohmarkt Süd", 20, kalender.date(byAdding: .day, value: -$0, to: h)!) }
        let ohne = try XCTUnwrap(Reichweite.vorschau(konto(520)))
        XCTAssertEqual(Reichweite.vorschau(konto(520, historie() + markt + [buchung("Tante Muster", 300, tag(2, 11))])), ohne)
        let v = try XCTUnwrap(Reichweite.vorschau(konto(520, historie() + miete + markt + eigen)))
        XCTAssertEqual([v.kommt, v.frei, v.alltag.amTag], [15000, ohne.frei, ohne.alltag.amTag])
        XCTAssertEqual([v.engster, v.bedarf], [9, 7000 + 10 * 2300 - 5000], "am 19. ist die Miete noch nicht da")
        XCTAssertEqual(Reichweite.lage(konto(520, historie() + miete + eigen)).prognose?.tage.filter { $0.ereignisse.contains { $0.cent > 0 } }.map(\.tag), [6, 10, 14], "der 15. ist ein Sonntag")
    }

    /// Kurve und Urteil sind eine Rechnung: derselbe Tiefpunkt, am selben Tag. Und die Zeilen darunter ergeben zusammen die Endzahl.
    func test_kurveUndUrteilSindEineRechnung() throws {
        for (saldo, ohneGehalt) in [(520.0, false), (300, false), (900, true)] {
            var k = konto(saldo, ohneGehalt: ohneGehalt)
            k.pufferCent = 5000
            let l = Reichweite.lage(k), v = try XCTUnwrap(l.vorschau), e = try XCTUnwrap(l.prognose), bis = try XCTUnwrap(e.abschnitte.first)
            XCTAssertEqual([e.tage.count, bis.tage.count, bis.tief.stand, bis.tief.tag], [30, v.tage, v.tief(puffer: 5000), v.engster], "\(saldo)")
            XCTAssertEqual([e.start, bis.frei], [Int(saldo * 100), v.frei + 5000])
            for a in e.abschnitte {
                XCTAssertEqual(a.start - a.fixkosten - a.sparraten - a.vorgemerkt, a.frei)
                XCTAssertEqual(a.frei + a.einnahmen + a.regelmaessig - a.tage.count * 2300, a.ende.stand)
            }
        }
        // Ohne Urteil, weil Umsätze fehlen, gibt es die Kurve trotzdem.
        let jung = Reichweite.lage(konto(520, historie(40)))
        XCTAssertNil(jung.vorschau)
        XCTAssertNotNil(jung.prognose)
    }

    func test_beendeterVertragZaehltImAlltag() throws {
        // Miete bis August, seither nicht mehr: kein fester Posten, aber dreimal im halben Jahr bezahlt.
        let miete = [6, 7, 8].map { buchung("Vermieter Muster", -900, tag(3, $0), zweck: "Miete") }
        let v = try XCTUnwrap(Reichweite.vorschau(konto(520, historie() + miete)))
        XCTAssertEqual([v.fest, v.alltag.einmalige.count], [7000, 1])
        XCTAssertGreaterThan(v.alltag.amTag, 2300)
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
        // Der 25. war ein Sonntag, darum kam es am 23. Gegen einen selbst gewählten Tag zählt so ein einzelner Eingang nicht.
        let einer = [tag(23, 10)], drei = [tag(25, 8), tag(25, 9), tag(23, 10)]
        XCTAssertEqual([einer, drei].map { Reichweite.erkannterTag($0, heute: heute) }, [23, 25])
        XCTAssertEqual([einer, drei].map { Reichweite.erkannterTag($0, gewaehlt: true, heute: heute) }, [nil, 25])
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
        let l = Reichweite.lage(konto(560))
        XCTAssertEqual(l.vorschau?.urteil, .reicht)
        XCTAssertNil(l.grund)
        XCTAssertEqual(Reichweite.lage(konto(520, historie(80))).grund, .umsaetze(tage: 10))
        XCTAssertEqual(Reichweite.lage(konto(520, heute: tag(26, 11))).grund, .gehaltFehlt)
        XCTAssertNil(Reichweite.lage(konto(nil)).grund, "ohne Kontostand gibt es nichts zu erklären")
        var dispo = konto(nil)
        dispo.dispoOffen = true
        XCTAssertEqual(Reichweite.lage(dispo).grund, .dispo)
    }

    @MainActor func test_worte() throws {
        func klar(_ s: String?) -> String? { s?.replacingOccurrences(of: "\u{A0}", with: " ") }
        let l = Reichweite.lage(konto(560)), v = try XCTUnwrap(l.vorschau), am = BalanceSubMetricsLabel.kurzdatum(tag(24, 11)), davor = BalanceSubMetricsLabel.kurzdatum(tag(23, 11))
        func satz(_ saldo: Double, puffer: Int = 0, dazu: [TransactionsResponse.Transaction] = [], ohneGehalt: Bool = false, unsicher: Bool = false) throws -> String {
            var k = konto(saldo, historie() + dazu, ohneGehalt: ohneGehalt)
            (k.pufferCent, k.unsicher) = (puffer, unsicher)
            let s = try XCTUnwrap(Reichweite.vorschau(k)).satz(bis: ohneGehalt ? nil : l.termin, pufferCent: puffer, heute: l.heute)
            XCTAssertFalse(s.contains(".."), s)
            return try XCTUnwrap(klar(s))
        }
        XCTAssertEqual(v.titel(bis: l.termin), L10n.t("Reicht bis \(am)", "Enough until \(am)"))
        XCTAssertEqual(l.kurz?.text, v.titel(bis: l.termin))
        XCTAssertEqual(l.kurz?.bis, tag(24, 11))
        XCTAssertEqual(try satz(560), L10n.t("Nach allen festen Posten sind 490 € frei. Dein Alltag kostet sonst 23 € am Tag, in 14 Tagen also 322 €.",
                                             "After all fixed costs, 490 € is free. Your everyday spending is usually 23 € a day, so 322 € over 14 days."))
        XCTAssertEqual(try satz(520), L10n.t("Nach allen festen Posten sind 450 € frei. Dein Alltag kostet sonst 23 € am Tag, in 14 Tagen also 322 €. Damit bliebe weniger als eine Woche Alltag übrig.",
                                             "After all fixed costs, 450 € is free. Your everyday spending is usually 23 € a day, so 322 € over 14 days. That would leave less than a week of everyday spending."))
        XCTAssertEqual(try satz(230), L10n.t("Nach allen festen Posten sind 160 € frei. Dein Alltag kostet sonst 23 € am Tag, das reicht für 6 von 14 Tagen.",
                                             "After all fixed costs, 160 € is free. Your everyday spending is usually 23 € a day, so that lasts for 6 of 14 days."))
        // Reicht es nicht einmal für das Feste, steht da, was fehlt. Liegt nur der Puffer darunter, fehlt nichts.
        XCTAssertEqual(try satz(-20), L10n.t("Schon für die festen Posten fehlen 90 €. Dein Alltag kostet sonst 23 € am Tag.",
                                             "You're 90 € short for the fixed costs alone. Your everyday spending is usually 23 € a day."))
        XCTAssertTrue(try satz(100, puffer: 5000).hasPrefix(L10n.t("Frei ist bis dahin nichts. ", "Nothing is free until then. ")))
        // Kommt vorher festes Geld, das nicht bis zum Ende reicht, bleibt der letzte Tag der engste. Reicht es, zählt der Tag davor.
        let miete = (7...10).map { buchung("Untermieter Muster", 400, tag(20, $0)) }
        XCTAssertEqual(try satz(520, dazu: miete), L10n.t("Nach allen festen Posten sind 450 € frei. Dazu kommen feste Einnahmen von 400 €. Dein Alltag kostet sonst 23 € am Tag, in 14 Tagen also 322 €. Am tiefsten steht das Konto voraussichtlich am \(BalanceSubMetricsLabel.kurzdatum(tag(19, 11))) mit 220 €.",
                                                          "After all fixed costs, 450 € is free. Fixed income adds 400 €. Your everyday spending is usually 23 € a day, so 322 € over 14 days. The balance is probably lowest on \(BalanceSubMetricsLabel.kurzdatum(tag(19, 11))), at 220 €."))
        // Ohne Gehalt zählt der tiefste Stand.
        XCTAssertEqual(try satz(900, puffer: 5000, ohneGehalt: true), L10n.t("Am tiefsten steht das Konto voraussichtlich am \(BalanceSubMetricsLabel.kurzdatum(tag(9, 12))) mit 140 €. Dein Puffer von 50 € soll dabei liegen bleiben. Damit bliebe weniger als eine Woche Alltag übrig.",
                                                                             "The balance is probably lowest on \(BalanceSubMetricsLabel.kurzdatum(tag(9, 12))), at 140 €. Your buffer of 50 € should stay untouched. That would leave less than a week of everyday spending."))
        // Sagt die Bank nicht, was im Stand steckt, steht das dabei: Sonst sähe es nach „Reicht“ aus.
        XCTAssertEqual(try satz(560, unsicher: true), try satz(560) + L10n.t(" Was genau im Kontostand steckt, ist unsicher. Darum nur knapp.", " It's unclear what exactly the balance includes, so this is only tight."))
        XCTAssertEqual(v.ausgelassen.compactMap(klar), [L10n.t("Nicht im Alltag: 1 einmalige Ausgabe im letzten halben Jahr, 800 €.", "Not in everyday spending: 1 one-off expense in the last six months, 800 €."),
                                                        L10n.t("Geld ohne festen Termin zählt erst, wenn es da ist.", "Money without a fixed date only counts once it's in.")])
        // Der Hinweis nennt denselben Tag und denselben Stand.
        let arm = Reichweite.lage(konto(230)), karte = try XCTUnwrap(AttentionInboxDetector.geldKnapp(arm, slot: "s1", konto: nil, seit: nil))
        XCTAssertTrue(karte.body.contains(davor), karte.body)
        XCTAssertTrue(klar(karte.detail)?.contains("-162 €") == true, karte.detail)
        XCTAssertNil(AttentionInboxDetector.geldKnapp(l, slot: "s1", konto: nil, seit: nil))
        XCTAssertEqual(Reichweite.lage(konto(520, ohneGehalt: true)).kurz?.text, L10n.t("30 Tage: Reicht wohl nicht", "30 days: Probably not enough"))
    }

    @MainActor func test_nachEinerUeberweisung() {
        let l = Reichweite.lage(konto(565)), am = BalanceSubMetricsLabel.kurzdatum(tag(24, 11))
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
        // Kam zwei Monate lang keins, gilt wieder die Vorgabe. Liegt ein selbst gewählter Tag weit daneben, geht er vor.
        XCTAssertEqual(Reichweite.gehaltLernen([], slotId: slot, &neu).0.effectiveSalaryDay, 1)
        var eigen = cfg
        eigen.salaryDay = 28
        XCTAssertEqual(eigen.effectiveSalaryDay, 28)
    }

    /// Bis zu fünf Tage neben dem gewählten Tag meint dasselbe Gehalt, dann gilt der erkannte. Sonst rechnete die App um diese Tage zu weit.
    func test_gewaehlterGehaltstagWeichtDemErkannten() {
        func tag(_ wahl: Int, eigener: Int = 1, _ erkannt: Int?) -> Int {
            var s = BankSlotSettings(salaryDay: eigener, salaryDayPreset: wahl)
            s.erkannterGehaltstag = erkannt
            return s.effectiveSalaryDay
        }
        XCTAssertEqual([10, 15, 20, 9, 21, nil].map { tag(1, $0) }, [10, 15, 20, 15, 15, 15])
        XCTAssertEqual([27, 31, 1, 6, 26, 7, nil].map { tag(0, $0) }, [27, 31, 1, 6, 1, 1, 1])
        XCTAssertEqual([tag(2, 23), tag(2, eigener: 28, 27), tag(2, eigener: 28, 22), tag(2, nil)], [23, 27, 28, 1], "auf der Vorgabe 1 gilt der erkannte immer")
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
        let k = try geschrieben(konto(560)), bis = try XCTUnwrap(k["forecast_until_salary"] as? [String: Any])
        XCTAssertNil(k["forecast_30_days"], "eine Frage, eine Antwort")
        XCTAssertEqual([bis["verdict"], bis["until"], bis["lowest_on"]].map { $0 as? String }, ["enough", "2026-11-24", "2026-11-23"])
        let zahlen = ["days": 14.0, "buffer_eur": 0, "free_eur": 490, "fixed_income_eur": 0, "everyday_per_day_eur": 23, "lowest_balance_eur": 168, "one_off_expenses": 1, "one_off_expenses_eur": 800]
        for (feld, soll) in zahlen { XCTAssertEqual((bis[feld] as? NSNumber)?.doubleValue, soll, feld) }
        let monat = try XCTUnwrap(try geschrieben(konto(520, ohneGehalt: true))["forecast_30_days"] as? [String: Any])
        XCTAssertEqual([monat["verdict"], monat["until"]].map { $0 as? String }, ["not_enough", "2026-12-10"])
        let ohne = try geschrieben(konto(520, historie(80)))
        XCTAssertTrue(ohne["forecast_until_salary"] == nil && ohne["forecast_30_days"] == nil, "ohne Urteil kein Eintrag")

        let cli = try Quelltext.quelle("Sources/simplebanking-cli/Auswertung.swift"), mcp = try Quelltext.quelle("Sources/simplebanking-mcp/BankingTools.swift")
        for feld in ["forecast_until_salary", "forecast_30_days"] { XCTAssertTrue(cli.contains("\"\(feld)\"") && mcp.contains("\"\(feld)\""), feld) }
        for feld in ["verdict", "until", "free_eur", "everyday_per_day_eur", "lowest_balance_eur"] { XCTAssertTrue(bis[feld] != nil && cli.contains("\"\(feld)\""), feld) }
        for feld in ["free_eur", "fixed_income_eur", "days", "everyday_per_day_eur", "lowest_balance_eur"] { XCTAssertTrue(bis[feld] != nil && mcp.contains("`\(feld)`"), feld) }
        for wort in ["enough", "tight"] { XCTAssertTrue(cli.contains("\"\(wort)\""), wort) }
    }
}
