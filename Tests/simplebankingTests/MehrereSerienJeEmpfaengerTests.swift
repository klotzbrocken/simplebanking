import XCTest
@testable import simplebanking

// MARK: - Mehrere laufende Zahlungen beim selben Empfänger
//
// Audit-Gegencheck b11c407 (`docs/bewertung-auswertungen.md`), gemessen an drei echten
// Exporten. Die Serienteilung gab es nur für Sammelposten über PayPal und Klarna; beim
// selben direkten Empfänger verdeckten mehrere Verträge einander. Jeder Test bildet einen
// Fall aus den Dateien nach.

final class MehrereSerienJeEmpfaengerTests: XCTestCase {

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.leeren()
    }

    private func zahlung(_ datum: String, _ betrag: Double, an name: String, zweck: String = "",
                         art: String? = nil, iban: String = "DE02120300000000202051",
                         mandat: String? = nil) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(
                currency: "EUR", amount: String(format: "%.2f", -betrag).replacingOccurrences(of: ".", with: ",")),
            creditor: TransactionsResponse.Party(name: name, fullName: name, iban: iban, bic: nil),
            debtor: nil, remittanceInformation: [zweck], additionalInformation: art, purposeCode: nil,
            mandateId: mandat, creditorId: mandat == nil ? nil : "DE98ZZZ09999999999")
    }

    private func erkannt(_ txs: [TransactionsResponse.Transaction]) -> [SubscriptionCandidate] {
        SubscriptionDetector.detect(in: txs, jetzt: stichtag("2026-11-20"))
    }

    private let monate = ["2026-06-16", "2026-07-16", "2026-08-16", "2026-09-16", "2026-10-16", "2026-11-16"]

    /// bunq: jeden Monat zwei Gebühren zu 9,99 am selben Tag, jede mit eigener
    /// Rechnungsnummer. Vorher eine unregelmäßige Gruppe mit 0,00 im Monat.
    func test_zweiGleicheGebuehrenAmSelbenTag() {
        var nr = 32_943_808
        let txs = monate.flatMap { tag -> [TransactionsResponse.Transaction] in
            nr += 1_000
            return [zahlung(tag, 9.99, an: "bunq BV", zweck: "invoice \(nr)"),
                    zahlung(tag, 9.99, an: "bunq BV", zweck: "invoice \(nr + 7)")]
        }
        let posten = erkannt(txs)
        XCTAssertEqual(posten.count, 2)
        XCTAssertEqual(posten.reduce(0) { $0 + Verpflichtungen.monatsbetrag($1) }, 19.98, accuracy: 0.001)
    }

    /// HD+: dieselbe Auftragsnummer dreimal, eine andere einmal. Die Einzelnummer fällt
    /// heraus, statt die Trennung zu verhindern.
    func test_einzelneAndereAuftragsnummerFaelltHeraus() throws {
        let txs = [zahlung("2026-09-17", 6.99, an: "HD PLUS GmbH", zweck: "HD+ sagt Danke Auftragsnr.: 100000045561"),
                   zahlung("2026-09-25", 6.99, an: "HD PLUS GmbH", zweck: "HD+ sagt Danke Auftragsnr.: 100000049173"),
                   zahlung("2026-10-19", 6.99, an: "HD PLUS GmbH", zweck: "HD+ sagt Danke Auftragsnr.: 100000045561"),
                   zahlung("2026-11-17", 6.99, an: "HD PLUS GmbH", zweck: "HD+ sagt Danke Auftragsnr.: 100000045561")]
        let hd = try XCTUnwrap(erkannt(txs).first { $0.occurrences == 3 })
        XCTAssertEqual(hd.cadence, .monthly)
    }

    /// Fehlt älteren Buchungen die Nummer ganz, hat nur das Format gewechselt. Gemessen an
    /// quirion: Die zwei jüngsten trugen die Kontonummer am Stück, die elf älteren nicht.
    /// Getrennt wären die älteren als „beendet" verschwunden.
    func test_fehlendeNummerTrenntNicht() throws {
        let alt = ["2026-05-04", "2026-06-02", "2026-07-07", "2026-08-07", "2026-09-07"].map {
            zahlung($0, 25, an: "quirion AG", zweck: "Sparrate quirion AG Kontonummer 3 1679 5162") }
        let neu = ["2026-10-06", "2026-11-06"].map {
            zahlung($0, 25, an: "quirion AG", zweck: "Sparrate quirion AG Kontonummer 316795162") }
        let posten = try XCTUnwrap(erkannt(alt + neu).first)
        XCTAssertEqual(posten.occurrences, 7)
    }

    /// Steuerberatung: zwei Rechnungen am selben Tag, anfangs unregelmäßig überwiesen,
    /// zuletzt monatlich. Vorher kein Kandidat.
    func test_zweiRechnungenZuletztImMonatstakt() {
        let tage = ["2026-01-12", "2026-04-13", "2026-05-04", "2026-06-01", "2026-07-01",
                    "2026-08-03", "2026-09-02", "2026-10-01", "2026-11-09"]
        let txs = tage.flatMap { [zahlung($0, 215.39, an: "Petra Sohr", art: "Überweisung"),
                                  zahlung($0, 252.88, an: "Petra Sohr", art: "Überweisung")] }
        let posten = erkannt(txs)
        XCTAssertEqual(Set(posten.map(\.lastAmount)), [215.39, 252.88])
        XCTAssertEqual(posten.reduce(0) { $0 + Verpflichtungen.monatsbetrag($1) }, 468.27, accuracy: 0.001)
    }

    /// Ein Dauerauftrag zwischen Einzelüberweisungen an dieselbe Person: Die Buchungsart
    /// trennt ihn. Vorher verschwand er in der Gruppe.
    func test_dauerauftragZwischenEinzelueberweisungen() throws {
        let auftrag = ["2026-05-05", "2026-06-05", "2026-07-06", "2026-08-05", "2026-09-07", "2026-10-05", "2026-11-05"]
            .map { zahlung($0, 1500, an: "Thomas Klotz", zweck: "monatliche Privatentnahme", art: "Dauerauftrag") }
        let einzeln = [zahlung("2026-06-26", 1500, an: "Thomas Klotz", art: "Überweisung"),
                       zahlung("2026-09-10", 1500, an: "Thomas Klotz", art: "Überweisung"),
                       zahlung("2026-10-28", 500, an: "Thomas Klotz", art: "Überweisung"),
                       zahlung("2026-11-02", 500, an: "Thomas Klotz", art: "Überweisung")]
        let posten = try XCTUnwrap(erkannt(auftrag + einzeln).first { $0.lastAmount == 1500 })
        XCTAssertEqual(posten.occurrences, 7)
        XCTAssertEqual(posten.cadence, .monthly)
    }

    /// Eine Preisstufe an dieselbe Person (1.200 → 1.000): Die aktuelle Stufe zählt. Vorher
    /// schwächte die Mischung den Beleg, und der 600-EUR-Deckel verwarf beide.
    func test_aktuellePreisstufeZaehlt() throws {
        let alt = ["2026-03-01", "2026-04-01", "2026-05-01", "2026-06-01", "2026-07-01", "2026-08-01"]
            .map { zahlung($0, 1200, an: "Heike Walcher") }
        let neu = ["2026-09-01", "2026-10-01", "2026-11-01"].map { zahlung($0, 1000, an: "Heike Walcher") }
        let posten = try XCTUnwrap(erkannt(alt + neu).first)
        XCTAssertEqual(posten.lastAmount, 1000)
        XCTAssertEqual(Verpflichtungen.monatsbetrag(posten), 1000, accuracy: 0.001)
    }

    /// Ein SEPA-Mandat belegt einen Vertrag: Seine Preisstufen bleiben zusammen, sonst ginge
    /// die Zeile „seit … teurer" verloren.
    func test_mandatsgruppeBleibtGanz() throws {
        let txs = ["2026-04-01", "2026-05-01", "2026-06-01", "2026-07-01"].map {
            zahlung($0, 21.48, an: "Versicherung AG", art: "FOLGELASTSCHRIFT", mandat: "M-1") }
            + ["2026-08-01", "2026-09-01", "2026-10-01", "2026-11-01"].map {
            zahlung($0, 33.27, an: "Versicherung AG", art: "FOLGELASTSCHRIFT", mandat: "M-1") }
        let posten = try XCTUnwrap(erkannt(txs).first)
        XCTAssertEqual(posten.occurrences, 8)
        XCTAssertNotNil(posten.preisaenderung)
    }

    /// Künstlersozialkasse: zwei Schreibweisen, dasselbe Mandat. Vorher zwei Gruppen und
    /// in der Historie drei von elf Abbuchungen.
    func test_gleichesMandatVerschiedeneNamen() throws {
        let a = ["2026-02-05", "2026-03-05", "2026-04-07", "2026-05-05", "2026-06-05"].map {
            zahlung($0, 847.71, an: "Künstlersozialkasse bei der", art: "Lastschrift", mandat: "KSK-1") }
        let b = ["2026-07-06", "2026-08-05", "2026-09-07", "2026-10-05", "2026-11-05"].map {
            zahlung($0, 847.71, an: "Kuenstlersozialkasse", art: "Lastschrift", mandat: "KSK-1") }
        let posten = try XCTUnwrap(erkannt(a + b).first)
        XCTAssertEqual(posten.occurrences, 10)
    }

    /// Zwei Empfänger mit verschiedenen Mandaten bleiben getrennt.
    func test_verschiedeneMandateBleibenGetrennt() {
        let a = monate.map { zahlung($0, 12, an: "Anbieter A", art: "Lastschrift", mandat: "A-1") }
        let b = monate.map { zahlung($0, 15, an: "Anbieter B", art: "Lastschrift", mandat: "B-1") }
        XCTAssertEqual(erkannt(a + b).count, 2)
    }

    /// PayPal zieht über **ein** Mandat für alle Händler ein. Gemessen am 20.11.2026: Ohne
    /// diese Schranke landeten Formel Skin, Ionos, Uber und Samsung unter einem Namen.
    func test_paypalMandatVereintKeineHaendler() {
        func ueberPaypal(_ datum: String, _ betrag: Double, _ shop: String) -> TransactionsResponse.Transaction {
            zahlung(datum, betrag, an: "PayPal Europe", zweck: "1051581431562/PP.6847.PP/. \(shop), Ihr Einkauf bei \(shop)",
                    art: "Lastschrift", iban: "LU89751000135104200E", mandat: "PAYPAL-1")
        }
        let txs = monate.flatMap { [ueberPaypal($0, 349, "Formel Skin"), ueberPaypal($0, 4.99, "Uber")] }
        XCTAssertEqual(Set(erkannt(txs).map(\.lastAmount)), [349, 4.99])
    }

    /// „monatlicher Unterhalt", zweimal 970 im Abstand von 32 Tagen. Vorher verwarf der
    /// 600-EUR-Deckel den Posten, weil zwei Buchungen allein kein starker Beleg sind.
    func test_ausdruecklichMonatlichIstEinBeleg() throws {
        let txs = [zahlung("2026-10-01", 970, an: "Carola Klotz-Verhulst", zweck: "monatlicher Unterhalt"),
                   zahlung("2026-11-02", 970, an: "Carola Klotz-Verhulst", zweck: "monatlicher Unterhalt")]
        let posten = try XCTUnwrap(erkannt(txs).first)
        XCTAssertEqual(Verpflichtungen.monatsbetrag(posten), 970, accuracy: 0.001)
    }

    /// Ohne das Wort bleibt es beim Deckel: zwei große gleiche Überweisungen sind noch kein
    /// Vertrag.
    func test_ohneMonatlichBleibtDerDeckel() {
        let txs = [zahlung("2026-10-01", 970, an: "Erika Beispiel", zweck: "Danke"),
                   zahlung("2026-11-02", 970, an: "Erika Beispiel", zweck: "Danke")]
        XCTAssertTrue(erkannt(txs).isEmpty)
    }

    // MARK: Reiter

    /// Eine Kreditrate ist eine Verbindlichkeit, auch wenn der Empfänger eine Bank ohne
    /// eigene Kategorie ist.
    func test_kreditrateIstVerbindlichkeit() throws {
        // Mit „Ü" fiel die Rate bis 30.11.2026 ganz heraus: Der Erstattungsfilter kannte
        // „rückzahlung", nicht „ruec…". Es fehlten 568,34 € im Monat.
        for zweck in ["RUECKZAHLUNG C24 Sofortkredit 1234567", "RÜCKZAHLUNG C24 Sofortkredit 1234567"] {
            let txs = ["2026-09-02", "2026-10-02", "2026-11-02"].map {
                zahlung($0, 568.34, an: "C24 Bank", zweck: zweck) }
            let posten = try XCTUnwrap(erkannt(txs).first, zweck)
            XCTAssertEqual(posten.defaultTab, .verbindlichkeiten, zweck)
        }
    }

    /// UX-Audit 30.11.2026: 970 € monatlicher Unterhalt standen unter „Abos".
    func test_unterhaltIstVerbindlichkeit() throws {
        let txs = ["2026-09-01", "2026-10-01", "2026-11-01"].map {
            zahlung($0, 970, an: "Kim Beispiel", zweck: "monatlicher Unterhalt") }
        XCTAssertEqual(try XCTUnwrap(erkannt(txs).first).defaultTab, .verbindlichkeiten)

        let streaming = ["2026-09-01", "2026-10-01", "2026-11-01"].map {
            zahlung($0, 12.99, an: "Kim Beispiel", zweck: "Unterhaltung Monatsabo") }
        XCTAssertNotEqual(try XCTUnwrap(erkannt(streaming).first).defaultTab, .verbindlichkeiten,
                          "„Unterhaltung“ ist kein Unterhalt")
    }

    func test_dkvUndAlteosSindVersicherungen() {
        XCTAssertEqual(FixedCostsAnalyzer.categoryForMerchant("Dkv Deutsche"), .insurance)
        XCTAssertEqual(FixedCostsAnalyzer.categoryForMerchant("Alteos GmbH"), .insurance)
        XCTAssertNotEqual(FixedCostsAnalyzer.categoryForMerchant("DKV Mobility"), .insurance,
                          "der Tankkartenanbieter ist keine Versicherung")
    }
}
