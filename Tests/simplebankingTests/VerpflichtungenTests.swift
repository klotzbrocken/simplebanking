import XCTest
@testable import simplebanking

// MARK: - Eine Liste für alle Fixkosten-Zahlen
//
// Bis 2.3.1 rechneten „Abos & Verträge" und „Fixkosten offen" mit zwei Erkennern. Die
// Fälle hier stammen aus der Messung an echten Daten vom 20.11.2026 und aus dem Audit
// `docs/bewertung-auswertungen.md`.

final class VerpflichtungenTests: XCTestCase {

    private func buchung(_ datum: String, _ betrag: Double, an name: String = "Klarna Bank",
                         zweck: String = "Purchase", iban: String? = nil, status: String = "booked") -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: status, endToEndId: nil,
            amount: TransactionsResponse.Amount(
                currency: "EUR", amount: String(format: "%.2f", -betrag).replacingOccurrences(of: ".", with: ",")),
            creditor: TransactionsResponse.Party(name: name, fullName: name, iban: iban, bic: nil),
            debtor: nil, remittanceInformation: [zweck], additionalInformation: nil, purposeCode: nil)
    }

    private func posten(_ id: String, betrag: Double, takt: PaymentFrequency,
                        konfidenz: Int = 12) -> SubscriptionCandidate {
        SubscriptionCandidate(id: id, displayName: id, averageAmount: betrag, lastAmount: betrag,
                              lastDate: Date(), cadence: takt, occurrences: 6, confidence: konfidenz,
                              hasCancellationLink: false, cancellationEntry: nil, category: .other,
                              matchedTransactions: [])
    }

    // MARK: Monatsbetrag

    /// Audit: Der Rundfunkbeitrag, 55,08 je Quartal, ist eine Monatsrücklage von 18,36.
    func test_monatsbetragJeTakt() {
        XCTAssertEqual(Verpflichtungen.monatsbetrag(posten("a", betrag: 55.08, takt: .quarterly)), 18.36, accuracy: 0.001)
        XCTAssertEqual(Verpflichtungen.monatsbetrag(posten("b", betrag: 120, takt: .yearly)), 10, accuracy: 0.001)
        XCTAssertEqual(Verpflichtungen.monatsbetrag(posten("c", betrag: 9.99, takt: .monthly)), 9.99, accuracy: 0.001)
        XCTAssertEqual(Verpflichtungen.monatsbetrag(posten("d", betrag: 40, takt: .irregular)), 0)
    }

    func test_sparenIstKeinFixkostenReiter() {
        XCTAssertFalse(Verpflichtungen.fixkostenReiter.contains(.sparen))
        XCTAssertEqual(Verpflichtungen.fixkostenReiter, [.abos, .vertraege, .verbindlichkeiten])
    }

    // MARK: Takt

    func test_quartalsbeitragWirdVierteljaehrlich() throws {
        let rundfunk = ["2025-11-15", "2026-02-15", "2026-05-15", "2026-08-15", "2026-11-15"]
            .map { buchung($0, 55.08, an: "Rundfunk ARD ZDF", zweck: "Rundfunkbeitrag", iban: "DE02120300000000202051") }
        let k = try XCTUnwrap(SubscriptionDetector.detect(in: rundfunk, jetzt: stichtag("2026-11-20")).first)
        XCTAssertEqual(k.cadence, .quarterly)
        XCTAssertEqual(Verpflichtungen.monatsbetrag(k), 18.36, accuracy: 0.001)
    }

    /// Ein ausgefallener Monat darf ein Abo nicht unregelmäßig machen (Samsung), unregelmäßige
    /// Käufe zum selben Preis dürfen keins werden (Porto bei der Deutschen Post).
    func test_monatstakt() {
        XCTAssertTrue(SubscriptionDetector.imMonatstakt([29, 30, 32, 30, 63, 28, 92, 33, 59]))
        XCTAssertFalse(SubscriptionDetector.imMonatstakt([32, 20, 36, 57, 21, 8, 159]))
        XCTAssertFalse(SubscriptionDetector.imMonatstakt([92, 89, 92, 92]), "ein Quartal ist kein Monat mit Luecken")
    }

    // MARK: Sammelposten

    /// Zwei Verträge zum selben Preis, am selben Tag eingezogen, sind zwei Serien.
    func test_gleichtaegigeVertraegeSindZweiSerien() {
        let tage = ["2026-08-16", "2026-09-16", "2026-10-14", "2026-11-16"]
        let txs = tage.flatMap { [buchung($0, 6.99), buchung($0, 6.99)] } + [buchung("2026-09-14", 40.98)]
        let serien = SubscriptionDetector.serienAusSammelposten(txs)
        XCTAssertEqual(serien.filter { $0.kennung.hasPrefix("699") }.count, 2)
        XCTAssertTrue(serien.filter { $0.kennung.hasPrefix("699") }.allSatisfy { $0.buchungen.count == 4 })
    }

    /// Ein Einzelkauf im Fenster nach dem letzten Termin ist keine Preisänderung. Erst wenn
    /// der neue Preis wiederkommt, gehört er dazu (Gamma 10,00 → 7,00).
    func test_neuerPreisNurMitWiederholung() {
        let abo = ["2026-06-03", "2026-07-03", "2026-08-04", "2026-09-03"].map { buchung($0, 9.99) }
        // Wie bei Apple: Neben dem Abo wird beim selben Anbieter auch eingekauft.
        let einzeln = SubscriptionDetector.serienAusSammelposten(abo + [buchung("2026-09-12", 4.49), buchung("2026-10-02", 11.01)])
        XCTAssertEqual(einzeln.first?.buchungen.count, 4, "der Einzelkauf haengt nicht dran")

        let wiederholt = SubscriptionDetector.serienAusSammelposten(
            abo + [buchung("2026-10-03", 7.00), buchung("2026-11-03", 7.00)])
        XCTAssertEqual(wiederholt.first?.buchungen.count, 6, "der wiederkehrende neue Preis gehoert dazu")
    }

    /// Ohne Einkäufe daneben zählt der neue Preis ab der ersten Abbuchung, sonst steht die alte Rate
    /// weiter als offen da und zählt mit der nächsten zusammen doppelt.
    func test_neuerPreisUeberPayPalOhneEinkaeufe() throws {
        let alt = ["2026-08-14", "2026-09-14", "2026-10-14", "2026-11-11"].map { buchung($0, 40.98, an: "PayPal Europe", zweck: "Ihr Einkauf bei Netzmuster") }
        let k = try XCTUnwrap(SubscriptionDetector.detect(in: alt + [buchung("2026-12-14", 27.90, an: "PayPal Europe", zweck: "Ihr Einkauf bei Netzmuster")],
                                                          jetzt: stichtag("2026-12-19")).first)
        XCTAssertEqual(k.lastAmount, 27.90)
        XCTAssertEqual(k.offeneTermine(vor: stichtag("2027-01-20"), heute: stichtag("2026-12-19")).count, 1)
    }

    func test_vorgemerktesZaehltEinmal() {
        func vorgemerkt(_ betrag: Double) -> TransactionsResponse.Transaction {
            buchung("2026-12-18", betrag, an: "Laden Muster", status: "pending")
        }
        let rate = vorgemerkt(30), einkauf = vorgemerkt(12.5)
        var offen = LeftToPayCalculator.Offen()
        XCTAssertEqual(LeftToPayCalculator.vorgemerkt([rate, einkauf, buchung("2026-12-17", 99)], ohne: offen), 42.5, accuracy: 0.001)
        offen.posten = [SubscriptionCandidate(id: "r", displayName: "r", averageAmount: 30, lastAmount: 30, lastDate: Date(), cadence: .monthly,
                                              occurrences: 6, confidence: 12, hasCancellationLink: false, cancellationEntry: nil,
                                              category: .other, matchedTransactions: [rate])]
        XCTAssertEqual(LeftToPayCalculator.vorgemerkt([rate, einkauf], ohne: offen), 12.5, accuracy: 0.001)
    }

    /// Fremde Beträge in der Nähe dürfen den Rhythmus einer Serie nicht zerstören (Ionos).
    func test_hoechstensEineBuchungJeFenster() {
        let vertrag = ["2026-03-31", "2026-04-29", "2026-06-30", "2026-07-29", "2026-09-23"].map { buchung($0, 22.62) }
        let fremd = [buchung("2026-03-11", 21.60), buchung("2026-06-11", 18.60)]
        let serie = SubscriptionDetector.serienAusSammelposten(vertrag + fremd)
        XCTAssertEqual(serie.first?.buchungen.count, 5)
    }

    // MARK: Kundennummer

    /// Vodafone schreibt „Kd.Nr." mit Punkt in der Mitte. Zwei Verträge, zwei Posten, und
    /// ausblenden trifft nur einen.
    func test_kundennummerMitPunktTrenntVertraege() {
        let a = ["2026-09-16", "2026-10-14", "2026-11-16"].map {
            buchung($0, 6.99, an: "Vodafone GmbH", zweck: "Rg.Nr. R669711416, Kd.Nr. 1534026619", iban: "DE11500105170000000999") }
        let b = ["2026-09-16", "2026-10-14", "2026-11-16"].map {
            buchung($0, 6.99, an: "Vodafone GmbH", zweck: "Rg.Nr. R669554187, Kd.Nr. 1533806725", iban: "DE11500105170000000999") }
        let posten = SubscriptionDetector.detect(in: a + b, jetzt: stichtag("2026-11-20"))
        XCTAssertEqual(posten.count, 2)
        XCTAssertEqual(Set(posten.map { RecurringAssignments.canonicalKey($0.id) }).count, 2)
    }

    // MARK: Zuordnungen

    /// Eine Serie ohne eigene Zuordnung erbt die ihres Anbieters; eine eigene gewinnt.
    func test_serieErbtZuordnungDesAnbieters() {
        var z = RecurringAssignments.decode("")
        z = z.setting("Provinzial") { $0.tab = SubscriptionTab.sparen.rawValue; $0.state = .confirmed }
        XCTAssertEqual(z.assignment(for: "Provinzial#L111505184").tab, SubscriptionTab.sparen.rawValue)

        z = z.setting("Provinzial#L111505184") { $0.tab = SubscriptionTab.vertraege.rawValue }
        XCTAssertEqual(z.assignment(for: "Provinzial#L111505184").tab, SubscriptionTab.vertraege.rawValue)
        XCTAssertEqual(z.assignment(for: "Provinzial#L111505192").tab, SubscriptionTab.sparen.rawValue)
    }

    // MARK: Daueraufträge

    private func auftrag(ende: Date? = nil) -> Dauerauftrag {
        Dauerauftrag(id: "x", empfaenger: "Carola Klotz-Verhulst", empfaengerIban: "DE86460500010048629794",
                     betrag: 970, waehrung: "EUR", takt: .monthly,
                     naechsteFaelligkeit: stichtag("2026-12-01"), start: stichtag("2025-01-01"),
                     ende: ende, zweck: "Miete")
    }

    /// Bis 2.3.1 ersetzte der Bankeintrag den erkannten Zwilling samt Historie (bunq „1×").
    func test_dauerauftragBehaeltDieHistorie() {
        let zwilling = SubscriptionCandidate(
            id: "Carola Klotz-Verhulst|48629794", displayName: "Carola Klotz-Verhulst",
            averageAmount: 907, lastAmount: 970, lastDate: stichtag("2026-11-01"), cadence: .monthly,
            occurrences: 14, confidence: 12, hasCancellationLink: false, cancellationEntry: nil,
            category: .other,
            matchedTransactions: ["2026-10-01", "2026-11-01"].map { buchung($0, 970, an: "Carola Klotz-Verhulst") })
        let liste = Verpflichtungen.zusammenfuehren(erkannt: [zwilling], dauerauftraege: [auftrag()],
                                                    zuordnung: RecurringAssignments.decode(""),
                                                    jetzt: stichtag("2026-11-20"))
        XCTAssertEqual(liste.count, 1)
        XCTAssertTrue(liste[0].vonDerBank)
        XCTAssertEqual(liste[0].matchedTransactions.count, 2)
        XCTAssertEqual(liste[0].lastAmount, 970)
    }

    func test_abgelaufenerDauerauftragFliegtRaus() {
        let liste = Verpflichtungen.zusammenfuehren(erkannt: [], dauerauftraege: [auftrag(ende: stichtag("2026-06-30"))],
                                                    zuordnung: RecurringAssignments.decode(""),
                                                    jetzt: stichtag("2026-11-20"))
        XCTAssertTrue(liste.isEmpty)
    }

    // MARK: Fixkosten offen

    private func kandidat(_ name: String, betrag: Double, letzte: String, bank: Bool = false,
                          umbuchung: Bool = false, konfidenz: Int = 12,
                          gebucht: [String] = []) -> SubscriptionCandidate {
        SubscriptionCandidate(id: "\(name)|1234", displayName: name, averageAmount: betrag, lastAmount: betrag,
                              lastDate: stichtag(letzte), cadence: .monthly, occurrences: 6, confidence: konfidenz,
                              hasCancellationLink: false, cancellationEntry: nil, category: .other,
                              matchedTransactions: gebucht.map { buchung($0, betrag, an: name) },
                              istUmbuchung: umbuchung, vonDerBank: bank)
    }

    private let leer = RecurringAssignments.decode("")

    /// Zyklus 15.11. bis 15.12.: Was noch kommt, getrennt nach Kosten und Sparen.
    func test_offenTrenntKostenUndSparen() {
        let o = LeftToPayCalculator.offen(
            kandidaten: [
                kandidat("Versicherung", betrag: 25, letzte: "2026-11-01"),              // 01.12. faellig
                kandidat("Abo", betrag: 9.99, letzte: "2026-11-20"),                     // schon gebucht
                kandidat("Haushaltsgeld", betrag: 1000, letzte: "2026-11-01", bank: true, umbuchung: true),
                kandidat("Unsicher", betrag: 50, letzte: "2026-11-01", konfidenz: 8),    // nur moeglich
            ],
            zuordnung: leer, gehaltAm: stichtag("2026-12-15"), heute: stichtag("2026-11-20"))
        XCTAssertEqual(o.kosten, 25, accuracy: 0.001)
        XCTAssertEqual(o.sparen, 1000, accuracy: 0.001)
    }

    /// Entscheidung vom 20.11.2026: Unter „Sparen" zieht „Verfügbar" nur ab, was von selbst
    /// rausgeht. 1.000 EUR an die ING, jeden Monat selbst überwiesen und im November
    /// noch nicht, machten das Konto sonst „überzogen".
    func test_sparenNurAutomatisch() {
        let selbst = kandidat("ING", betrag: 1000, letzte: "2026-10-15", umbuchung: true,
                              gebucht: ["2026-09-15", "2026-10-15"])
        let lastschrift = SubscriptionCandidate(
            id: "quirion|1234", displayName: "quirion", averageAmount: 25, lastAmount: 25,
            lastDate: stichtag("2026-11-06"), cadence: .monthly, occurrences: 6, confidence: 12,
            hasCancellationLink: false, cancellationEntry: nil, category: .finance,
            matchedTransactions: [TransactionsResponse.Transaction(
                bookingDate: "2026-11-06", valueDate: "2026-11-06", status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "-25,00"),
                creditor: nil, debtor: nil, remittanceInformation: ["Sparrate"],
                additionalInformation: "SEPA LASTSCHRIFT", purposeCode: nil)])
        let o = LeftToPayCalculator.offen(
            kandidaten: [selbst, lastschrift],
            zuordnung: leer, gehaltAm: stichtag("2026-12-15"), heute: stichtag("2026-11-20"))
        XCTAssertEqual(o.sparen, 25, accuracy: 0.001, "die Lastschrift zaehlt, die eigene Ueberweisung nicht")
        XCTAssertFalse(Verpflichtungen.laeuftAutomatisch(selbst))
        XCTAssertTrue(Verpflichtungen.laeuftAutomatisch(lastschrift))
    }

    /// Ein Dauerauftrag der Bank zählt mit seinem Termin, auch wenn der Abruf älter ist.
    func test_dauerauftragMitTerminDerBank() {
        let o = LeftToPayCalculator.offen(
            kandidaten: [kandidat("Miete", betrag: 970, letzte: "2026-11-01", bank: true)],
            zuordnung: leer, gehaltAm: stichtag("2026-12-15"), heute: stichtag("2026-11-20"))
        XCTAssertEqual(o.kosten, 970, accuracy: 0.001, "vom 01.11. weitergezaehlt auf den 01.12.")
    }

    /// Liegt am Termin schon eine Buchung, ist er erledigt.
    func test_gebuchterTerminIstErledigt() {
        let o = LeftToPayCalculator.offen(
            kandidaten: [kandidat("Miete", betrag: 970, letzte: "2026-12-01", bank: true, gebucht: ["2026-12-01"])],
            zuordnung: leer, gehaltAm: stichtag("2026-12-15"), heute: stichtag("2026-11-20"))
        XCTAssertEqual(o.kosten, 0)
    }

    /// Gemeldet am 20.11.2026: Ein Auftrag zum 15., wegen des Sonntags am 16.11. gebucht.
    /// Zyklus 15.11. bis 15.12. Er ist für diesen Zyklus erledigt; der 15.12. gehört zum
    /// nächsten, auch wenn er auf dem Zyklusende liegt.
    func test_imZyklusGebuchterAuftragZaehltNichtNochmal() {
        let o = LeftToPayCalculator.offen(
            kandidaten: [kandidat("C24", betrag: 600, letzte: "2026-11-15", bank: true,
                                  umbuchung: true, gebucht: ["2026-10-14", "2026-11-16"])],
            zuordnung: leer, gehaltAm: stichtag("2026-12-15"), heute: stichtag("2026-11-20"))
        XCTAssertEqual(o.sparen, 0)
    }

    /// Am Wochenende vorgezogen: am 13.11. gebucht für den 15.11., das ist dieser Zyklus.
    func test_vorgezogeneBuchungZaehltFuerDiesenZyklus() {
        let o = LeftToPayCalculator.offen(
            kandidaten: [kandidat("Rate", betrag: 100, letzte: "2026-11-15", bank: true, gebucht: ["2026-11-13"])],
            zuordnung: leer, gehaltAm: stichtag("2026-12-15"), heute: stichtag("2026-11-20"))
        XCTAssertEqual(o.kosten, 0)
    }

    // MARK: Kontoinhaber nach einem Neustart

    /// Gemessen am 20.11.2026 an der laufenden App: Nach einem Neustart kannte das
    /// Register nur die IBANs der eigenen Konten, nicht den Namen. Der Dauerauftrag an
    /// einen Broker (IBAN kein Konto in der App) stand deshalb als „Maik Klotz" unter Abos.
    /// Die Liste lernt den Namen jetzt aus den Buchungen, die sie ohnehin bekommt.
    func test_listeLerntDenKontoinhaberSelbst() throws {
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: "DE83460500010001808336", inhaber: nil)])
        defer { OwnPartyRegistry.leeren() }

        func zahlung(_ datum: String) -> TransactionsResponse.Transaction {
            TransactionsResponse.Transaction(
                bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "-200,00"),
                creditor: TransactionsResponse.Party(name: "Maik Klotz", fullName: "Maik Klotz",
                                                     iban: "DE22110101015694035121", bic: nil),
                debtor: TransactionsResponse.Party(name: "Maik Klotz", fullName: "Maik Klotz",
                                                   iban: "DE83460500010001808336", bic: nil),
                remittanceInformation: ["BISON App"], additionalInformation: nil, purposeCode: nil)
        }
        let buchungen = ["2026-08-02", "2026-09-02", "2026-10-02", "2026-11-02"].map(zahlung)
        let k = try XCTUnwrap(Verpflichtungen.liste(buchungen: buchungen, dauerauftraege: [],
                                                   zuordnung: RecurringAssignments.decode(""),
                                                   jetzt: stichtag("2026-11-20")).first)
        XCTAssertTrue(k.istUmbuchung)
        XCTAssertEqual(k.defaultTab, .sparen)
        XCTAssertEqual(k.displayName, "BISON")
    }

    // MARK: Statistik = Kopfzeile (Audit-Gegencheck b11c407)

    /// Die Statistik rechnet über `alsZahlung` und `SubscriptionStatsCalc`, die Kopfzeile über
    /// `monatsbetrag`. Bei derselben Auswahl müssen beide auf denselben Monatswert kommen,
    /// für jeden Takt.
    func test_statistikUndKopfzeileRechnenGleich() {
        let posten = [posten("m", betrag: 9.99, takt: .monthly), posten("q", betrag: 55.08, takt: .quarterly),
                      posten("y", betrag: 120, takt: .yearly), posten("i", betrag: 40, takt: .irregular)]
        let kopf = posten.reduce(0) { $0 + Verpflichtungen.monatsbetrag($1) }
        let statistik = SubscriptionStatsCalc.compute(payments: posten.map(Verpflichtungen.alsZahlung)).avgMonthly
        XCTAssertEqual(statistik, kopf, accuracy: 0.001)
    }

    /// Und die Statistik der Ansicht nimmt dieselbe Auswahl wie die Kopfzeile. Bis b11c407
    /// nahm sie alle Posten, auch mögliche und Sparen.
    func test_statistikNimmtDieFixkostenAuswahl() throws {
        let quelle = Quelltext.ohneKommentare(try Quelltext.datei("SubscriptionsView.swift"))
        let stats = Quelltext.abschnitt(quelle, von: "private var statsContent", bis: "return ScrollView")
        XCTAssertTrue(stats.contains("fixkostenPosten"), "Statistik rechnet nicht mit der Auswahl der Kopfzeile")
        XCTAssertFalse(stats.contains("allCandidates"))
    }
}
