import XCTest
@testable import simplebanking

/// Der Finanzstatus, mit erfundenen Zahlen und Konten.
@MainActor
final class FinanzstatusTests: XCTestCase {
    private func tag(_ t: Int, _ m: Int, _ j: Int = 2026) -> Date { Calendar.current.date(from: DateComponents(year: j, month: m, day: t))! }
    private let zuordnung = RecurringAssignments.decode("")

    private func status(ein: Int = 300_000, aus: Int = 250_000, fix: Int = 100_000, tief: Int? = 300_000, minusTage: Int = 0, her: Int = 0,
                        heute: Bool = false, monate: Int = 12) -> Finanzstatus {
        .init(monate: monate, einnahmen: ein, ausgaben: aus, fixkosten: fix, tief: tief,
              minus: tief == nil ? nil : .init(tage: minusTage, von: 365, zuletzt: nil, her: her, heute: heute))
    }

    // MARK: Die Grenzen

    func test_grenzenDerVierPunkte() {
        XCTAssertEqual([270_000, 270_001, 300_000, 315_000, 315_001].map { status(aus: $0, tief: 0).uebrigNote }, [.gut, .mittel, .mittel, .mittel, .schlecht])
        XCTAssertEqual(status(ein: 100_000, aus: 200_000, tief: 1_200_000).uebrigNote, .mittel, "das Ersparte trägt es noch ein Jahr")
        XCTAssertEqual(status(ein: 100_000, aus: 200_000, tief: 1_199_999).uebrigNote, .schlecht)
        XCTAssertEqual(status(ein: 0, aus: 0).uebrigNote, .mittel)

        XCTAssertEqual([-1, 0, 249_999, 250_000].map { status(tief: $0).reserveNote }, [.schlecht, .mittel, .mittel, .gut])
        XCTAssertNil(status(tief: nil).reserveNote)

        XCTAssertEqual(status().minusNote, .gut)
        XCTAssertEqual(status(heute: true).minusNote, .mittel, "gerade jetzt zählt auch")
        XCTAssertEqual([36, 37].map { status(minusTage: $0, her: 90).minusNote }, [.mittel, .schlecht])
        XCTAssertEqual(status(minusTage: 200, her: 91).minusNote, .mittel, "das ist vorbei")

        XCTAssertEqual([150_000, 150_001, 900_000].map { status(fix: $0).fixNote }, [.gut, .mittel, .mittel])
        XCTAssertNil(status(fix: 0).fixNote)
        XCTAssertNil(status(ein: 0).fixNote)
    }

    func test_wortAusVierPunkten() {
        XCTAssertEqual(status().stufe, .solide)
        XCTAssertEqual(status(fix: 200_000).stufe, .solide, "einer darf gelb sein")
        XCTAssertEqual(status(aus: 290_000, fix: 200_000).stufe, .inOrdnung)
        XCTAssertEqual(status(aus: 290_000, fix: 200_000, tief: 1000).stufe, .inOrdnung)
        XCTAssertEqual(status(aus: 290_000, fix: 200_000, tief: 1000, minusTage: 3, her: 200).stufe, .angespannt, "alle vier gelb")
        XCTAssertEqual(status(tief: -1000).stufe, .angespannt, "rot ist nie in Ordnung")
        XCTAssertEqual(status(tief: -1000, minusTage: 60, her: 5).stufe, .angespannt)
        XCTAssertEqual(status(aus: 290_000, fix: 200_000, tief: -1000, minusTage: 60, her: 5).stufe, .kritisch)
        // Ohne Kontostand sind zwei Punkte offen. „Solide“ wäre dann geraten.
        XCTAssertEqual(status(tief: nil).stufe, .inOrdnung)
        XCTAssertTrue(status(tief: nil).vorlaeufig)
        XCTAssertTrue(status(monate: 2).vorlaeufig)
        XCTAssertFalse(status(monate: 3).vorlaeufig)
    }

    func test_satzNenntDenGrund() {
        func satz(_ s: Finanzstatus) -> String { s.satz(s.punkte(alleKonten: false, unklar: nil)) }
        XCTAssertEqual(satz(status()), L10n.t("Was die App prüfen kann, ist im grünen Bereich.", "Everything the app can check is in the green."))
        XCTAssertEqual(satz(status(fix: 200_000)), L10n.t("Fast alles ist im grünen Bereich, aber mehr als die Hälfte der Einnahmen ist fest verplant.",
                                                          "Almost everything is in the green, but more than half of your income is committed."))
        XCTAssertEqual(satz(status(aus: 400_000, tief: -1000, minusTage: 60, her: 5)),
                       L10n.t("Es geht mehr weg, als hereinkommt, und das Konto rutscht im Monat meist ins Minus.",
                              "More goes out than comes in, and the account usually dips below zero during the month."), "die Tage im Minus sagen dasselbe wie die Reserve")
    }

    // MARK: Aus Konten

    private func buchung(_ name: String, _ betrag: Double, _ d: Date, iban: String? = nil, zweck: String = "Danke", code: String? = nil) -> TransactionsResponse.Transaction {
        let seite = TransactionsResponse.Party(name: name, fullName: name, iban: iban, bic: nil), datum = AbosForecast.dayKey(d)
        return .init(bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
                     amount: .init(currency: "EUR", amount: String(format: "%.2f", betrag)), creditor: betrag < 0 ? seite : nil,
                     debtor: betrag < 0 ? nil : seite, remittanceInformation: [zweck], additionalInformation: nil, purposeCode: code)
    }

    /// Ein Jahr und zwei Monate: Gehalt am 24., Strom am 13., jeden Tag 30 €.
    private func umsaetze(bis heute: Date) -> [TransactionsResponse.Transaction] {
        let k = Calendar.current
        return (0...420).flatMap { n -> [TransactionsResponse.Transaction] in
            let d = k.date(byAdding: .day, value: n, to: tag(1, 10, 2025))!, t = k.component(.day, from: d)
            guard d <= heute else { return [] }
            var b = [buchung("Bäckerei Muster", -30, d)]
            if t == 13 { b.append(buchung("Stadtwerke Muster", -200, d, zweck: "Abschlag Strom")) }
            if t == 24 { b.append(buchung("Werkstatt Muster", 1300, d, zweck: "Lohn", code: "SALA")) }
            return b
        }
    }

    /// `start`: der Kontostand vor der ersten Buchung.
    private func lage(_ b: [TransactionsResponse.Transaction], start: Double, heute: Date) -> Reichweite.Lage {
        Reichweite.lage(.init(buchungen: b, gebucht: b.compactMap(Reichweite.Buchung.init),
                              liste: Verpflichtungen.liste(buchungen: b, dauerauftraege: [], zuordnung: zuordnung, jetzt: heute),
                              zuordnung: zuordnung, saldo: b.reduce(start) { $0 + $1.parsedAmount }, gehalt: nil, heute: heute))
    }

    func test_ausEinemKonto() throws {
        let heute = tag(10, 11), s = try XCTUnwrap(Finanzstatus([lage(umsaetze(bis: heute), start: 1500, heute: heute)]))
        XCTAssertEqual(s.monate, 12, "höchstens zwölf, auch wenn mehr da sind")
        XCTAssertEqual([s.einnahmen, s.fixkosten], [130_000, 20_000])
        XCTAssertEqual(s.ausgaben, (365 * 3000 + 12 * 20_000) / 12, "nur volle Monate, der November zählt nicht")
        XCTAssertEqual(s.minus?.von, 365)
    }

    /// Der Anlass für die neue Rechnung: Die alte Note stieg mit jedem Gehalt und fiel bis zum nächsten.
    func test_gleicherMonatGleichesWort() {
        let status = [2, 15, 23, 25, 29].map { t -> Finanzstatus? in
            let heute = tag(t, 11)
            return Finanzstatus([lage(umsaetze(bis: heute), start: 1500, heute: heute)])
        }
        XCTAssertEqual(Set(status.map { $0?.stufe }).count, 1)
        XCTAssertEqual(Set(status.map { $0?.uebrig }).count, 1)
        XCTAssertEqual(Set(status.map { $0?.tief }).count, 1)
    }

    func test_alleKonten() throws {
        let heute = tag(10, 11), eigene = "DE73460500010001234567", zweite = "DE65500240242345678912"
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: eigene, inhaber: "Karl Mustermann"), (slotId: "b", iban: zweite, inhaber: "Karl Mustermann")])
        defer { OwnPartyRegistry.leeren() }
        // Vom Girokonto gehen im Monat 100 € aufs Haushaltskonto, dort wird davon eingekauft. Es gibt es erst seit Juli.
        let monate = (7...11).map { tag(1, $0) }
        let giro = umsaetze(bis: heute) + monate.map { buchung("Karl Mustermann", -100, $0, iban: zweite) }
        let haushalt = monate.flatMap { d in [buchung("Karl Mustermann", 100, d, iban: eigene), buchung("Drogerie Muster", -90, Calendar.current.date(byAdding: .day, value: 4, to: d)!)] }
        let a = lage(giro, start: 5000, heute: heute), b = lage(haushalt, start: -20, heute: heute)

        let s = try XCTUnwrap(Finanzstatus([a, b], alleKonten: true))
        XCTAssertEqual(s.monate, 4, "so weit reichen beide Konten")
        XCTAssertEqual([s.einnahmen, s.ausgaben], [130_000, (123 * 3000 + 4 * 29_000) / 4], "ohne den Übertrag, in beide Richtungen")
        XCTAssertGreaterThan(try XCTUnwrap(s.minus).tage, 0, "das Haushaltskonto war im Minus, auch wenn auf dem Girokonto genug lag")
        // Für sich allein lebt es von genau diesem Übertrag.
        XCTAssertEqual(try XCTUnwrap(Finanzstatus([b])).einnahmen, 10_000)
    }

    func test_ohneVollenMonatKeinStatus() {
        let heute = tag(28, 10), b = umsaetze(bis: heute).filter { $0.bookingDate! >= "2026-10-02" }
        XCTAssertNil(Finanzstatus([lage(b, start: 500, heute: heute)]))
        XCTAssertNil(Finanzstatus([]))
    }

    /// „Als Sparrate markieren“ stand an jeder Buchung, zählte aber nirgends.
    func test_markierteSparrateIstKeineAusgabe() {
        var tx = buchung("Musterversicherung", -80, tag(3, 10))
        tx.dbTxId = "sparmarke-test"
        SavingsBookmarks.toggle(tx)
        defer { SavingsBookmarks.toggle(tx) }
        let m = EinAusDaten.monate(buchungen: [tx], sparKennungen: EinAusDaten.sparKennungen(liste: [], zuordnung: zuordnung), ohneUmbuchungen: false, anzahl: 1, jetzt: tag(20, 10))
        XCTAssertEqual(m.first?.ausgaben, 0)
    }
}
