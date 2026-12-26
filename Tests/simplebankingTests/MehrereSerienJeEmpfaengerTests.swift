import XCTest
@testable import simplebanking

// MARK: - Mehrere laufende Zahlungen beim selben Empfänger
//
// Die Serienteilung gab es nur für Sammelposten über PayPal und Klarna; beim selben
// direkten Empfänger verdeckten mehrere Verträge einander. Namen, Beträge und Tage sind
// erfunden.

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

    private let monate = ["2026-06-12", "2026-07-12", "2026-08-12", "2026-09-12", "2026-10-12", "2026-11-12"]

    /// Jeden Monat zwei gleich hohe Gebühren am selben Tag, jede mit eigener
    /// Rechnungsnummer. Vorher eine unregelmäßige Gruppe mit 0,00 im Monat.
    func test_zweiGleicheGebuehrenAmSelbenTag() {
        var nr = 10_000_000
        let txs = monate.flatMap { tag -> [TransactionsResponse.Transaction] in
            nr += 1_000
            return [zahlung(tag, 8, an: "Musterbank BV", zweck: "invoice \(nr)"),
                    zahlung(tag, 8, an: "Musterbank BV", zweck: "invoice \(nr + 7)")]
        }
        let posten = erkannt(txs)
        XCTAssertEqual(posten.count, 2)
        XCTAssertEqual(posten.reduce(0) { $0 + Verpflichtungen.monatsbetrag($1) }, 16, accuracy: 0.001)
    }

    /// Dieselbe Auftragsnummer dreimal, eine andere einmal. Die Einzelnummer fällt
    /// heraus, statt die Trennung zu verhindern.
    func test_einzelneAndereAuftragsnummerFaelltHeraus() throws {
        let txs = [zahlung("2026-09-10", 7, an: "Musterfunk GmbH", zweck: "Musterfunk sagt Danke Auftragsnr.: 765432198765"),
                   zahlung("2026-09-18", 7, an: "Musterfunk GmbH", zweck: "Musterfunk sagt Danke Auftragsnr.: 654321987654"),
                   zahlung("2026-10-12", 7, an: "Musterfunk GmbH", zweck: "Musterfunk sagt Danke Auftragsnr.: 765432198765"),
                   zahlung("2026-11-10", 7, an: "Musterfunk GmbH", zweck: "Musterfunk sagt Danke Auftragsnr.: 765432198765")]
        let posten = try XCTUnwrap(erkannt(txs).first { $0.occurrences == 3 })
        XCTAssertEqual(posten.cadence, .monthly)
    }

    /// Fehlt älteren Buchungen die Nummer ganz, hat nur das Format gewechselt: Die jüngsten
    /// tragen die Kontonummer am Stück, die älteren nicht. Getrennt wären die älteren als
    /// „beendet" verschwunden.
    func test_fehlendeNummerTrenntNicht() throws {
        let alt = ["2026-05-11", "2026-06-10", "2026-07-10", "2026-08-10", "2026-09-10"].map {
            zahlung($0, 30, an: "Musterdepot AG", zweck: "Sparrate Musterdepot AG Kontonummer 6 5432 1987") }
        let neu = ["2026-10-12", "2026-11-10"].map {
            zahlung($0, 30, an: "Musterdepot AG", zweck: "Sparrate Musterdepot AG Kontonummer 654321987") }
        let posten = try XCTUnwrap(erkannt(alt + neu).first)
        XCTAssertEqual(posten.occurrences, 7)
    }

    /// Zwei Rechnungen am selben Tag, anfangs unregelmäßig überwiesen,
    /// zuletzt monatlich. Vorher kein Kandidat.
    func test_zweiRechnungenZuletztImMonatstakt() {
        let tage = ["2026-01-15", "2026-04-15", "2026-05-06", "2026-06-03", "2026-07-03",
                    "2026-08-05", "2026-09-04", "2026-10-05", "2026-11-06"]
        let txs = tage.flatMap { [zahlung($0, 200, an: "Anna Beispiel", art: "Überweisung"),
                                  zahlung($0, 250, an: "Anna Beispiel", art: "Überweisung")] }
        let posten = erkannt(txs)
        XCTAssertEqual(Set(posten.map(\.lastAmount)), [200, 250])
        XCTAssertEqual(posten.reduce(0) { $0 + Verpflichtungen.monatsbetrag($1) }, 450, accuracy: 0.001)
    }

    /// Ein Dauerauftrag zwischen Einzelüberweisungen an dieselbe Person: Die Buchungsart
    /// trennt ihn. Vorher verschwand er in der Gruppe.
    func test_dauerauftragZwischenEinzelueberweisungen() throws {
        let auftrag = ["2026-05-08", "2026-06-08", "2026-07-08", "2026-08-10", "2026-09-08", "2026-10-08", "2026-11-09"]
            .map { zahlung($0, 800, an: "Otto Mustermann", zweck: "monatlicher Beitrag", art: "Dauerauftrag") }
        let einzeln = [zahlung("2026-06-22", 800, an: "Otto Mustermann", art: "Überweisung"),
                       zahlung("2026-09-14", 800, an: "Otto Mustermann", art: "Überweisung"),
                       zahlung("2026-10-23", 300, an: "Otto Mustermann", art: "Überweisung"),
                       zahlung("2026-11-03", 300, an: "Otto Mustermann", art: "Überweisung")]
        let posten = try XCTUnwrap(erkannt(auftrag + einzeln).first { $0.lastAmount == 800 })
        XCTAssertEqual(posten.occurrences, 7)
        XCTAssertEqual(posten.cadence, .monthly)
    }

    /// Eine Preisstufe an dieselbe Person (900 → 700): Die aktuelle Stufe zählt. Vorher
    /// schwächte die Mischung den Beleg, und der 600-EUR-Deckel verwarf beide.
    func test_aktuellePreisstufeZaehlt() throws {
        let alt = ["2026-03-04", "2026-04-04", "2026-05-04", "2026-06-04", "2026-07-04", "2026-08-04"]
            .map { zahlung($0, 900, an: "Erika Beispiel") }
        let neu = ["2026-09-04", "2026-10-04", "2026-11-04"].map { zahlung($0, 700, an: "Erika Beispiel") }
        let posten = try XCTUnwrap(erkannt(alt + neu).first)
        XCTAssertEqual(posten.lastAmount, 700)
        XCTAssertEqual(Verpflichtungen.monatsbetrag(posten), 700, accuracy: 0.001)
    }

    /// Ein SEPA-Mandat belegt einen Vertrag: Seine Preisstufen bleiben zusammen, sonst ginge
    /// die Zeile „seit … teurer" verloren.
    func test_mandatsgruppeBleibtGanz() throws {
        let txs = ["2026-04-01", "2026-05-01", "2026-06-01", "2026-07-01"].map {
            zahlung($0, 20, an: "Versicherung AG", art: "FOLGELASTSCHRIFT", mandat: "M-1") }
            + ["2026-08-01", "2026-09-01", "2026-10-01", "2026-11-01"].map {
            zahlung($0, 30, an: "Versicherung AG", art: "FOLGELASTSCHRIFT", mandat: "M-1") }
        let posten = try XCTUnwrap(erkannt(txs).first)
        XCTAssertEqual(posten.occurrences, 8)
        XCTAssertEqual(posten.preis?.imJahr, 12_000)
    }

    /// Zwei Schreibweisen, dasselbe Mandat. Vorher zwei Gruppen und eine lückenhafte
    /// Historie.
    func test_gleichesMandatVerschiedeneNamen() throws {
        let a = ["2026-02-09", "2026-03-09", "2026-04-09", "2026-05-11", "2026-06-09"].map {
            zahlung($0, 100, an: "Müllerkasse bei der", art: "Lastschrift", mandat: "MK-1") }
        let b = ["2026-07-09", "2026-08-10", "2026-09-09", "2026-10-09", "2026-11-09"].map {
            zahlung($0, 100, an: "Muellerkasse", art: "Lastschrift", mandat: "MK-1") }
        let posten = try XCTUnwrap(erkannt(a + b).first)
        XCTAssertEqual(posten.occurrences, 10)
    }

    /// Zwei Empfänger mit verschiedenen Mandaten bleiben getrennt.
    func test_verschiedeneMandateBleibenGetrennt() {
        let a = monate.map { zahlung($0, 12, an: "Anbieter A", art: "Lastschrift", mandat: "A-1") }
        let b = monate.map { zahlung($0, 15, an: "Anbieter B", art: "Lastschrift", mandat: "B-1") }
        XCTAssertEqual(erkannt(a + b).count, 2)
    }

    /// PayPal zieht über **ein** Mandat für alle Händler ein. Ohne diese Schranke landeten
    /// verschiedene Händler unter einem Namen.
    func test_paypalMandatVereintKeineHaendler() {
        func ueberPaypal(_ datum: String, _ betrag: Double, _ shop: String) -> TransactionsResponse.Transaction {
            zahlung(datum, betrag, an: "PayPal Europe", zweck: "8912345678912/PP.1234.PP/. \(shop), Ihr Einkauf bei \(shop)",
                    art: "Lastschrift", iban: "LU89751000567891234E", mandat: "PAYPAL-1")
        }
        let txs = monate.flatMap { [ueberPaypal($0, 50, "Musterladen"), ueberPaypal($0, 5, "Beispielshop")] }
        XCTAssertEqual(Set(erkannt(txs).map(\.lastAmount)), [50, 5])
    }

    /// „monatliche Pacht", zweimal derselbe hohe Betrag im Monatsabstand. Vorher verwarf der
    /// 600-EUR-Deckel den Posten, weil zwei Buchungen allein kein starker Beleg sind.
    func test_ausdruecklichMonatlichIstEinBeleg() throws {
        let txs = [zahlung("2026-10-05", 700, an: "Beispiel Hausverwaltung", zweck: "monatliche Pacht"),
                   zahlung("2026-11-06", 700, an: "Beispiel Hausverwaltung", zweck: "monatliche Pacht")]
        let posten = try XCTUnwrap(erkannt(txs).first)
        XCTAssertEqual(Verpflichtungen.monatsbetrag(posten), 700, accuracy: 0.001)
    }

    /// Ohne das Wort bleibt es beim Deckel: zwei große gleiche Überweisungen sind noch kein
    /// Vertrag.
    func test_ohneMonatlichBleibtDerDeckel() {
        let txs = [zahlung("2026-10-05", 700, an: "Erika Beispiel", zweck: "Danke"),
                   zahlung("2026-11-06", 700, an: "Erika Beispiel", zweck: "Danke")]
        XCTAssertTrue(erkannt(txs).isEmpty)
    }

    // MARK: Reiter

    /// Eine Kreditrate ist eine Verbindlichkeit, auch wenn der Empfänger eine Bank ohne
    /// eigene Kategorie ist.
    func test_kreditrateIstVerbindlichkeit() throws {
        // Mit „Ü" fiel die Rate bis 30.11.2026 ganz heraus: Der Erstattungsfilter kannte
        // „rückzahlung", nicht „ruec…".
        for zweck in ["RUECKZAHLUNG Sofortkredit 1234567", "RÜCKZAHLUNG Sofortkredit 1234567"] {
            let txs = ["2026-09-08", "2026-10-08", "2026-11-09"].map {
                zahlung($0, 400, an: "Musterbank", zweck: zweck) }
            let posten = try XCTUnwrap(erkannt(txs).first, zweck)
            XCTAssertEqual(posten.defaultTab, .verbindlichkeiten, zweck)
        }
    }

    /// Unterhalt ist eine Verbindlichkeit, kein Abo (UX-Audit 30.11.2026).
    func test_unterhaltIstVerbindlichkeit() throws {
        let txs = ["2026-09-01", "2026-10-01", "2026-11-01"].map {
            zahlung($0, 500, an: "Kim Beispiel", zweck: "monatlicher Unterhalt") }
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
