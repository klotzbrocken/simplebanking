import XCTest
import SwiftUI
@testable import simplebanking

// MARK: - Balancebar mit drei Ansichten
//
// Konzept: docs/konzepte/balancebar-umschalter/BALANCEBAR-UMSCHALTER.md
// Entscheidungen vom 21.11.2026: Sparraten sind keine Ausgabe, „Bis zum Gehalt" gibt
// es bei „Alle Konten" nicht, gemerkt wird je Ort, Gehaltsbetrag aus `salaryAmount`.

@MainActor
final class BalancebarTests: XCTestCase {

    // MARK: Umschaltregel

    func test_verfuegbar() {
        XCTAssertEqual(BalancebarAnsicht.verfuegbar(alleKonten: false, paypal: false, gestaltet: false),
                       [.gehalt, .einAus, .bisGehalt])
        XCTAssertEqual(BalancebarAnsicht.verfuegbar(alleKonten: true, paypal: false, gestaltet: false),
                       [.gehalt, .einAus], "Alle Konten ohne Bis zum Gehalt")
        XCTAssertEqual(BalancebarAnsicht.verfuegbar(alleKonten: false, paypal: true, gestaltet: false),
                       [.gehalt, .einAus], "PayPal hat keinen Gehaltstag")
        XCTAssertEqual(BalancebarAnsicht.verfuegbar(alleKonten: false, paypal: false, gestaltet: true),
                       [.gehalt], "gestaltete Themes nur Ansicht 1")
    }

    func test_naechsteLaeuftImKreis() {
        let alle = BalancebarAnsicht.allCases
        XCTAssertEqual(BalancebarAnsicht.naechste(nach: .gehalt, verfuegbar: alle), .einAus)
        XCTAssertEqual(BalancebarAnsicht.naechste(nach: .einAus, verfuegbar: alle), .bisGehalt)
        XCTAssertEqual(BalancebarAnsicht.naechste(nach: .bisGehalt, verfuegbar: alle), .gehalt)
        XCTAssertEqual(BalancebarAnsicht.naechste(nach: .einAus, verfuegbar: [.gehalt, .einAus]), .gehalt)
    }

    /// Gemerkt ist 3, „Alle Konten" kennt sie nicht: Gezeigt wird 1, der gemerkte Wert
    /// bleibt. Zurück beim Einzelkonto steht wieder 3 da.
    func test_gemerkteAnsichtFaelltZurueckOhneUeberschreiben() {
        let gemerkt = BalancebarAnsicht.bisGehalt.rawValue
        XCTAssertEqual(BalancebarAnsicht.wirksam(gemerkt, verfuegbar: [.gehalt, .einAus]), .gehalt)
        XCTAssertEqual(BalancebarAnsicht.wirksam(gemerkt, verfuegbar: BalancebarAnsicht.allCases), .bisGehalt)
        XCTAssertEqual(BalancebarAnsicht.wirksam(99, verfuegbar: BalancebarAnsicht.allCases), .gehalt)
    }

    /// Eine Wahl für Flyout und Umsatzliste (Entscheidung vom 22.11.2026): Vorher zeigte
    /// das Flyout „Bis zum Geldeingang" und die Liste daneben „Ein/Aus".
    func test_eineWahlFuerAlleOrte() throws {
        for datei in ["BalanceBar.swift", "TransactionsPanelView.swift"] {
            XCTAssertTrue(try Quelltext.datei(datei).contains("@AppStorage(BalancebarAnsicht.schluessel)"), datei)
        }
    }

    /// Nach einem Kontowechsel gehören die Balken bis zum Ende der neuen Rechnung zum
    /// vorigen Konto. Dann werden sie nicht gezeigt (gemeldet am 22.11.2026: ING mit
    /// den Proportionen der Sparkasse).
    func test_datenNurFuerDasGezeigteKonto() {
        let vm = TransactionsViewModel()
        XCTAssertFalse(vm.isUnifiedMode)
        XCTAssertFalse(vm.balancebarAktuell, "noch nichts gerechnet")
        vm.balancebarKontext = YaxiService.activeSlotId
        XCTAssertTrue(vm.balancebarAktuell)
        vm.balancebarKontext = "ein-anderes-konto"
        XCTAssertFalse(vm.balancebarAktuell)
    }

    // MARK: Höhe

    /// Die Höhe der Leiste ändert sich in keinem Zustand. Ansicht 1 wird immer gelegt,
    /// 2 und 3 liegen darüber; geprüft mit einer Ansicht 1, die höher ist als jede Zone.
    func test_hoeheGleichInAllenAnsichten() {
        for groesse in [BalancebarGroesse.flyout, .schmal, .gross] {
            for hoehe in [CGFloat(72), 90, 112] {
                let gemessen = BalancebarAnsicht.allCases.map { a -> CGFloat in
                    let ansicht = BalancebarUmschalter(
                        gemerkt: .constant(a.rawValue),
                        verfuegbar: BalancebarAnsicht.allCases,
                        groesse: groesse,
                        einAus: [], bisGehalt: nil
                    ) {
                        Color.gray.frame(height: hoehe)
                    } links: {
                        Text("4.643,51 €").font(.system(size: groesse.saldoSchrift, weight: .bold))
                    }
                    .frame(width: groesse == .gross ? 808 : 316)
                    return NSHostingView(rootView: ansicht).fittingSize.height
                }
                XCTAssertEqual(Set(gemessen).count, 1, "\(groesse) bei \(hoehe): \(gemessen)")
                XCTAssertEqual(gemessen[0], hoehe, accuracy: 0.5)
            }
        }
    }

    // MARK: Einnahmen vs. Ausgaben

    private let eigeneIban = "DE83460500010001808336"
    private let zweiteIban = "DE08500240247929453801"
    private let broker = "DE22110101015694035121"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([
            (slotId: "a", iban: eigeneIban, inhaber: "Maik Klotz"),
            (slotId: "b", iban: zweiteIban, inhaber: "Maik Klotz"),
        ])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func buchung(_ tag: String, _ betrag: String,
                         an empfaenger: String? = nil, iban empfaengerIban: String? = nil,
                         von absender: String? = nil, ibanVon absenderIban: String? = nil,
                         zweck: String = "Test") -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: tag, valueDate: tag, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: betrag),
            creditor: empfaenger == nil && empfaengerIban == nil ? nil
                : TransactionsResponse.Party(name: empfaenger, fullName: empfaenger, iban: empfaengerIban, bic: nil),
            debtor: absender == nil && absenderIban == nil ? nil
                : TransactionsResponse.Party(name: absender, fullName: absender, iban: absenderIban, bic: nil),
            remittanceInformation: [zweck], additionalInformation: nil, purposeCode: nil)
    }

    private func tag(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s) ?? Date()
    }

    func test_monatsgrenzenUndLaufenderMonat() {
        let m = EinAusDaten.monate(buchungen: [
            buchung("2026-09-30", "-10,00", an: "Rewe", iban: "DE02120300000000202051"),
            buchung("2026-10-01", "3000,00", von: "Arbeitgeber GmbH", ibanVon: "DE02120300000000202051"),
            buchung("2026-10-31", "-20,00", an: "Rewe", iban: "DE02120300000000202051"),
            buchung("2026-11-02", "-5,00", an: "Rewe", iban: "DE02120300000000202051"),
        ], sparKennungen: [], ohneUmbuchungen: true, anzahl: 6, jetzt: tag("2026-11-21"))

        XCTAssertEqual(m.count, 3, "Monate vor der aeltesten Buchung entfallen")
        XCTAssertEqual(m.map(\.ausgaben), [10, 20, 5])
        XCTAssertEqual(m[1].einnahmen, 3000)
        XCTAssertEqual(m.map(\.laufend), [false, false, true])
    }

    func test_anzahlBegrenzt() {
        let m = EinAusDaten.monate(buchungen: [
            buchung("2025-01-15", "-10,00", an: "Rewe", iban: "DE02120300000000202051"),
        ], sparKennungen: [], ohneUmbuchungen: true, anzahl: 6, jetzt: tag("2026-11-21"))
        XCTAssertEqual(m.count, 6)
        XCTAssertTrue(m.last?.laufend == true)
        XCTAssertEqual(m.reduce(0) { $0 + $1.ausgaben }, 0, "die alte Buchung liegt vor dem Fenster")
    }

    /// Übertrag zwischen App-Konten zählt nicht, in keine Richtung.
    func test_umbuchungZwischenAppKontenFaelltHeraus() {
        let m = EinAusDaten.monate(buchungen: [
            buchung("2026-11-01", "-1200,00", an: "Maik Klotz", iban: zweiteIban),
            buchung("2026-11-01", "1200,00", von: "Maik Klotz", ibanVon: eigeneIban),
        ], sparKennungen: [], ohneUmbuchungen: true, anzahl: 1, jetzt: tag("2026-11-21"))
        XCTAssertEqual(m.first?.einnahmen, 0)
        XCTAssertEqual(m.first?.ausgaben, 0)
    }

    /// Entscheidung vom 21.11.2026: Die Sparrate an den Broker ist keine Ausgabe, die
    /// Rückholung keine Einnahme. Die Kreditkarte begleichen bleibt Ausgabe.
    func test_sparrateKeineAusgabeKreditkarteSchon() {
        let m = EinAusDaten.monate(buchungen: [
            buchung("2026-11-03", "-200,00", an: "Maik Klotz", iban: broker, zweck: "BISON App"),
            buchung("2026-11-04", "500,00", von: "Maik Klotz", ibanVon: broker),
            buchung("2026-11-05", "-1500,00", an: "Maik Klotz", iban: "NO1393572455724", zweck: "DATUM 16.10.2026"),
        ], sparKennungen: [], ohneUmbuchungen: true, anzahl: 1, jetzt: tag("2026-11-21"))
        XCTAssertEqual(m.first?.ausgaben, 1500)
        XCTAssertEqual(m.first?.einnahmen, 0)
    }

    /// Einzelkonto: Überweisungen vom eigenen Girokonto sind hier Einnahmen, der
    /// Kreditkartenausgleich Ausgabe. Gemessen am 22.11.2026 (ING, Oktober): ohne das
    /// „0 ein, 3.129 aus" statt „1.200 ein, 3.129 aus".
    func test_einzelkontoZaehltUeberweisungenVomEigenenKonto() {
        let m = EinAusDaten.monate(buchungen: [
            buchung("2026-10-14", "200,00", von: "Maik Klotz", ibanVon: eigeneIban),
            buchung("2026-10-16", "1000,00", von: "Maik Klotz", ibanVon: eigeneIban),
            buchung("2026-10-15", "-2000,00", an: "Maik Klotz", iban: "NO1393572455724"),
            buchung("2026-10-20", "-52,93", an: "Kino", iban: "DE02120300000000202051"),
            buchung("2026-10-21", "-200,00", an: "Maik Klotz", iban: broker, zweck: "BISON App"),
        ], sparKennungen: [], ohneUmbuchungen: false, anzahl: 1, jetzt: tag("2026-10-31"))
        XCTAssertEqual(m.first?.einnahmen, 1200)
        XCTAssertEqual(m.first?.ausgaben ?? 0, 2052.93, accuracy: 0.001, "Sparrate an BISON bleibt draussen")
    }

    /// Ein Posten unter „Sparen" (vom Nutzer verschoben) ist ebenfalls keine Ausgabe.
    func test_sparPostenKeineAusgabe() {
        let rate = buchung("2026-11-01", "-25,00", an: "Provinzial", iban: "DE12345678901234567890")
        let m = EinAusDaten.monate(buchungen: [rate],
                                   sparKennungen: [MMIViewModel.savingsKey(for: rate)], ohneUmbuchungen: false,
                                   anzahl: 1, jetzt: tag("2026-11-21"))
        XCTAssertEqual(m.first?.ausgaben, 0)
    }

    /// Alle Konten: Buchungen beider Konten werden summiert, der Übertrag dazwischen
    /// fällt auf beiden Seiten heraus.
    func test_alleKontenSummiert() {
        let m = EinAusDaten.monate(buchungen: [
            buchung("2026-11-01", "-42,00", an: "Rewe", iban: "DE02120300000000202051"),
            buchung("2026-11-01", "-1200,00", an: "Maik Klotz", iban: zweiteIban),
            buchung("2026-11-01", "1200,00", von: "Maik Klotz", ibanVon: eigeneIban),
            buchung("2026-11-02", "-58,00", an: "Aldi", iban: "DE02120300000000202052"),
        ], sparKennungen: [], ohneUmbuchungen: true, anzahl: 1, jetzt: tag("2026-11-21"))
        XCTAssertEqual(m.first?.ausgaben, 100)
    }

    // MARK: Bis zum Gehalt

    private func posten(_ name: String, betrag: Double, zuletzt: String) -> SubscriptionCandidate {
        SubscriptionCandidate(id: name.lowercased(), displayName: name, averageAmount: betrag, lastAmount: betrag,
                              lastDate: tag(zuletzt), cadence: .monthly, occurrences: 4, confidence: 12,
                              hasCancellationLink: false, cancellationEntry: nil, category: .other,
                              matchedTransactions: [])
    }

    /// Die Summe ist **dieselbe Zahl** wie „Fixkosten offen", die Punkte stehen an den
    /// Fälligkeiten, die `offen` bestimmt hat.
    func test_summeUndTermineAusOffen() {
        let zuordnung = RecurringAssignments.decode("")
        let offen = LeftToPayCalculator.offen(
            kandidaten: [posten("Miete", betrag: 850, zuletzt: "2026-11-01"),
                         posten("Strom", betrag: 82, zuletzt: "2026-10-25"),
                         posten("Netflix", betrag: 19.99, zuletzt: "2026-10-18")],
            zuordnung: zuordnung, gehaltAm: tag("2026-12-15"), heute: tag("2026-11-21"))
        let daten = BisGehaltDaten.aus(offen: offen, zuordnung: zuordnung, gehaltAm: tag("2026-12-15"),
                                       gehaltsbetrag: 4180, gehaltErkannt: true, heute: tag("2026-11-21"))

        XCTAssertEqual(offen.posten.count, 3, "sonst prueft der Test nichts")
        XCTAssertEqual(daten.summe, offen.kosten)
        XCTAssertEqual(daten.summe, 951.99, accuracy: 0.001)
        XCTAssertEqual(daten.punkte.count, offen.posten.count)
        XCTAssertEqual(daten.punkte.map(\.datum), daten.punkte.map(\.datum).sorted())
        for p in daten.punkte {
            let id = p.name.lowercased()
            XCTAssertEqual(p.datum, max(offen.faellig[id]?.first ?? .distantPast, tag("2026-11-21")))
        }
        XCTAssertEqual(daten.gehalt, 4180)
    }

    func test_ueberfaelligesStehtAufHeute() {
        var offen = LeftToPayCalculator.Offen()
        let k = posten("Kredit", betrag: 293, zuletzt: "2026-10-16")
        offen.posten = [k]
        offen.kosten = 293
        offen.faellig[k.id] = [tag("2026-11-16")]
        let daten = BisGehaltDaten.aus(offen: offen, zuordnung: RecurringAssignments.decode(""),
                                       gehaltAm: tag("2026-12-15"), gehaltsbetrag: 0,
                                       gehaltErkannt: true, heute: tag("2026-11-21"))
        XCTAssertEqual(daten.punkte.first?.datum, tag("2026-11-21"))
    }

    /// Ohne eingetragenen Betrag kein Gehaltsbetrag, kein geschätzter Wert.
    func test_gehaltNurAusSalaryAmount() {
        let ohne = BisGehaltDaten.aus(offen: .init(), zuordnung: RecurringAssignments.decode(""),
                                      gehaltAm: tag("2026-12-15"), gehaltsbetrag: 0, gehaltErkannt: true)
        XCTAssertNil(ohne.gehalt)
        let nichtErkannt = BisGehaltDaten.aus(offen: .init(), zuordnung: RecurringAssignments.decode(""),
                                              gehaltAm: tag("2026-12-15"), gehaltsbetrag: 0, gehaltErkannt: false)
        XCTAssertFalse(nichtErkannt.gehaltErkannt)
        let eingetragen = BisGehaltDaten.aus(offen: .init(), zuordnung: RecurringAssignments.decode(""),
                                             gehaltAm: tag("2026-12-15"), gehaltsbetrag: 3450, gehaltErkannt: false)
        XCTAssertTrue(eingetragen.gehaltErkannt, "ein eingetragenes Gehalt gilt als erkannt")
    }

    /// Ein Posten unter „Sparen" wird gezeichnet, zählt aber nicht in Anzahl und Summe.
    func test_sparenNichtInDerSumme() {
        let zuordnung = RecurringAssignments.decode(#"{"byKey":{"bison":{"state":"confirmed","tab":"Sparen"}}}"#)
        var offen = LeftToPayCalculator.Offen()
        let miete = posten("Miete", betrag: 850, zuletzt: "2026-11-01")
        let bison = posten("BISON", betrag: 200, zuletzt: "2026-11-01")
        offen.posten = [miete, bison]
        offen.kosten = 850
        offen.sparen = 200
        let daten = BisGehaltDaten.aus(offen: offen, zuordnung: zuordnung, gehaltAm: tag("2026-12-15"),
                                       gehaltsbetrag: 0, gehaltErkannt: true, heute: tag("2026-11-21"))
        XCTAssertEqual(daten.summe, 850)
        XCTAssertEqual(daten.anzahlKosten, 1)
        XCTAssertEqual(daten.punkte.filter(\.sparen).map(\.name), ["BISON"])
    }

    // MARK: Beschriftungen auf der Zeitleiste

    private func k(_ i: Int, x: CGFloat, breite: CGFloat = 80, betrag: Double) -> BisGehaltBeschriftung.Kandidat {
        .init(index: i, x: x, breite: breite, betrag: betrag)
    }

    /// Gemessen am 21.11.2026: zehn Abbuchungen zwischen dem 01. und 03.12. Bei Gefahr
    /// der Überlappung bekommt nur die größte einen Namen.
    func test_beiUeberlappungGewinntDerGroessteBetrag() {
        let gesetzt = BisGehaltBeschriftung.setze(
            [k(0, x: 200, betrag: 970), k(1, x: 210, betrag: 1200), k(2, x: 220, betrag: 568)],
            breite: 500, belegtOben: [], belegtUnten: [])
        XCTAssertEqual(gesetzt.map(\.index), [1, 0], "1.200 oben, 970 unten, 568 ohne Namen")
        XCTAssertEqual(gesetzt.map(\.oben), [true, false])
    }

    func test_ohneUeberlappungAlleOben() {
        let gesetzt = BisGehaltBeschriftung.setze(
            [k(0, x: 100, betrag: 850), k(1, x: 300, betrag: 293)],
            breite: 500, belegtOben: [], belegtUnten: [])
        XCTAssertEqual(Set(gesetzt.map(\.index)), [0, 1])
        XCTAssertTrue(gesetzt.allSatisfy(\.oben))
    }

    /// Gehalt rechts oben, „heute" und Datum unten sind belegt.
    func test_belegteBereicheBleibenFrei() {
        let gesetzt = BisGehaltBeschriftung.setze(
            [k(0, x: 480, betrag: 293)],
            breite: 500, belegtOben: [400 ... 500], belegtUnten: [460 ... 500])
        XCTAssertTrue(gesetzt.isEmpty)
    }

    func test_beschriftungBleibtImRahmen() {
        let gesetzt = BisGehaltBeschriftung.setze([k(0, x: 2, breite: 60, betrag: 100)],
                                                  breite: 500, belegtOben: [], belegtUnten: [])
        XCTAssertEqual(gesetzt.first?.mitte, 30)
    }

    // MARK: Klicks

    /// Klick auf die Leiste wechselt die Ansicht. Das ist eine Geste, kein Button; für
    /// Tastatur und VoiceOver steht dieselbe Handlung als benannte Aktion daneben.
    func test_wechselIstBenannteAktion() throws {
        let quelle = try Quelltext.datei("BalancebarUmschalter.swift")
        XCTAssertTrue(quelle.contains(".accessibilityAction(named: Text(L10n.t(\"Nächste Ansicht\""))
        for datei in ["BalanceBar.swift", "TransactionsPanelView.swift"] {
            let q = try Quelltext.datei(datei)
            XCTAssertTrue(q.contains(".balancebarWechsel("), datei)
            XCTAssertTrue(q.contains(".rippleBeiKlick()"), datei)
        }
    }
}
