import XCTest
@testable import simplebanking

// MARK: - Ein gekündigtes Abo verschwindet
//
// Gemeldet am 19.11.2026: Ein Dienst, der seit Monaten nichts mehr abbucht, stand
// weiter in „Abos & Verträge" und zählte in jeder Summe mit. Die Erkennung sieht nur
// auf die Vergangenheit und fragte nie, ob seitdem noch etwas gekommen ist.
//
// Gemessen wird am **eigenen** Rhythmus: Ein Jahresbeitrag ist nach vier Monaten
// Stille pünktlich, nicht beendet.

final class BeendeteAbosTests: XCTestCase {

    private func tag(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)!
    }

    // MARK: Die reine Regel

    /// Eine ausgefallene Buchung ist noch kein Ende: Der Einzug kann sich verspäten.
    func test_eineAusgefalleneBuchungZaehltNochNicht() {
        XCTAssertFalse(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-09-20"), abstandTage: 30, jetzt: tag("2026-11-19")))
    }

    /// Zwei ausgefallene schon.
    func test_zweiAusgefalleneBuchungenBeendenDenPosten() {
        XCTAssertTrue(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-09-01"), abstandTage: 30, jetzt: tag("2026-11-19")))
    }

    /// Ein Jahresbeitrag darf nicht an der Zwei-Monats-Untergrenze scheitern.
    func test_jahresbeitragUeberlebtDieStillenMonate() {
        XCTAssertFalse(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-03-01"), abstandTage: 365, jetzt: tag("2026-11-19")))
    }

    /// Ohne gemessenen Abstand (eine einzige Buchung) gilt die Untergrenze.
    func test_ohneAbstandGiltDieUntergrenze() {
        XCTAssertFalse(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-10-01"), abstandTage: 0, jetzt: tag("2026-11-19")))
        XCTAssertTrue(SubscriptionDetector.istBeendet(
            letzteBuchung: tag("2026-07-01"), abstandTage: 0, jetzt: tag("2026-11-19")))
    }

    // MARK: Der Weg durch die Erkennung

    private func abo(_ daten: [String]) -> [TransactionsResponse.Transaction] {
        daten.map { datum in
            TransactionsResponse.Transaction(
                bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "-14,99"),
                creditor: TransactionsResponse.Party(name: "Juniper Systems", fullName: "Juniper Systems",
                                                     iban: "DE02120300000000202051", bic: nil),
                debtor: nil, remittanceInformation: ["Mitgliedsbeitrag"],
                additionalInformation: "SEPA LASTSCHRIFT", purposeCode: nil)
        }
    }

    func test_laufendesAboBleibt() {
        let treffer = SubscriptionDetector.detect(
            in: abo(["2026-09-15", "2026-10-15", "2026-11-15"]), jetzt: tag("2026-11-19"))
        XCTAssertEqual(treffer.count, 1)
    }

    /// Derselbe Posten, nur vier Monate alt: weg aus der Ansicht und aus den Summen.
    func test_beendetesAboVerschwindet() {
        let treffer = SubscriptionDetector.detect(
            in: abo(["2026-05-15", "2026-06-15", "2026-07-15"]), jetzt: tag("2026-11-19"))
        XCTAssertTrue(treffer.isEmpty)
    }
}

// MARK: - Der monatliche Übertrag aufs eigene Konto
//
// Gemeldet am 19.11.2026: „Ich buche jeden Monat 1000 auf Haushaltsgeld, das ist auch
// ein Fixkost." Beide Konten stehen in der App, also ist es ein Übertrag und zählt in
// keiner Ausgabensumme mit — sonst kehrten die 42 % erfundener Monatsausgaben zurück,
// die 2.3.1 gerade beseitigt hat. Sichtbar sein muss er trotzdem: 1.000 EUR sind jeden
// Monat weg von diesem Konto. Deshalb der Reiter „Sparen", und wer es anders sieht,
// schiebt ihn über das Kontextmenü.

final class UebertragAlsPostenTests: XCTestCase {

    private let eigeneIban = "DE83460500010001808336"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: eigeneIban, inhaber: "Maik Klotz")])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func uebertrag(_ datum: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-1000,00"),
            creditor: TransactionsResponse.Party(name: "Maik Klotz", fullName: "Maik Klotz",
                                                 iban: eigeneIban, bic: nil),
            debtor: nil, remittanceInformation: ["Haushaltsgeld"],
            additionalInformation: nil, purposeCode: nil)
    }

    func test_uebertragStehtUnterSparen() throws {
        let treffer = SubscriptionDetector.detect(
            in: [uebertrag("2026-09-15"), uebertrag("2026-10-15"), uebertrag("2026-11-15")],
            jetzt: stichtag("2026-11-19"))

        let posten = try XCTUnwrap(treffer.first, "der Uebertrag fehlt in der Ansicht")
        XCTAssertTrue(posten.istUmbuchung)
        XCTAssertEqual(posten.defaultTab, .sparen)
    }

    /// Die Gegenprobe: In den Fixkosten hat er nichts verloren, dort wird gerechnet.
    func test_uebertragZaehltNichtAlsFixkosten() {
        let ergebnis = FixedCostsAnalyzer.analyze(
            transactions: [uebertrag("2026-09-15"), uebertrag("2026-10-15"), uebertrag("2026-11-15")],
            jetzt: stichtag("2026-11-19"))
        XCTAssertTrue(ergebnis.isEmpty)
    }

    /// Ein echter Empfänger bleibt, was er war.
    func test_fremderEmpfaengerIstKeinUebertrag() throws {
        let miete = ["2026-09-01", "2026-10-01", "2026-11-01"].map { datum in
            TransactionsResponse.Transaction(
                bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "-1000,00"),
                creditor: TransactionsResponse.Party(name: "Erika Beispiel", fullName: "Erika Beispiel",
                                                     iban: "DE02120300000000202051", bic: nil),
                debtor: nil, remittanceInformation: ["Miete"],
                additionalInformation: nil, purposeCode: nil)
        }
        let posten = try XCTUnwrap(SubscriptionDetector.detect(in: miete, jetzt: stichtag("2026-11-19")).first)
        XCTAssertFalse(posten.istUmbuchung)
        XCTAssertNotEqual(posten.defaultTab, .sparen)
    }
}

// MARK: - Vier eigene Konten, vier Namen
//
// Gemeldet am 20.11.2026 aus dem laufenden Programm: In „Sparen" standen vier
// monatliche Überträge auf vier verschiedene eigene Konten (1.200, 1.000, 700, 200
// EUR) alle unter demselben Namen. Daran hingen drei Fehler auf einmal: Der Posten
// stand doppelt (einmal als abgerufener Dauerauftrag, einmal erkannt), und „diesen
// ausblenden" traf alle vier, weil `canonicalKey` nach dem Namen zusammenfasst.

final class EigenesKontoAlsNameTests: XCTestCase {

    private let meine = "DE83460500010001808336"
    private let andere = "NL20BUNQ2207070387"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([
            (slotId: "a", iban: meine, inhaber: "Maik Klotz"),
            (slotId: "b", iban: andere, inhaber: "Maik Klotz"),
        ])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func uebertrag(nach iban: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: "2026-11-15", valueDate: "2026-11-15", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-1000,00"),
            creditor: TransactionsResponse.Party(name: "Maik Klotz", fullName: "Maik Klotz",
                                                 iban: iban, bic: nil),
            debtor: nil, remittanceInformation: ["Haushaltsgeld"],
            additionalInformation: nil, purposeCode: nil)
    }

    /// Zwei Ziele, zwei Namen. Vorher hießen beide „Unbekannt".
    func test_zweiZieleZweiNamen() {
        let a = MerchantResolver.resolve(transaction: uebertrag(nach: andere)).effectiveMerchant
        let b = MerchantResolver.resolve(transaction: uebertrag(nach: "DE11500105170000000999")).effectiveMerchant

        XCTAssertTrue(a.hasPrefix("Übertrag an"), a)
        XCTAssertNotEqual(a, b, "sonst teilen sich zwei fremde Ziele einen Eintrag")
        XCTAssertNotEqual(a, MerchantResolver.unknownMerchant)
    }

    /// Die Präposition bleibt klein: Der Name kommt von der App, nicht von der Bank,
    /// und `normalizeWordCasing` würde ihn zu „Übertrag An" anheben.
    func test_namePassiertDieReinigungNicht() {
        let name = MerchantResolver.resolve(transaction: uebertrag(nach: andere)).effectiveMerchant
        XCTAssertFalse(name.contains("An "), name)
    }

    /// Und der kanonische Schlüssel trennt sie, sonst trifft „ausblenden" beide.
    func test_kanonischeSchluesselBleibenGetrennt() {
        let a = MerchantResolver.resolve(transaction: uebertrag(nach: andere)).effectiveMerchant
        let b = MerchantResolver.resolve(transaction: uebertrag(nach: "DE11500105170000000999")).effectiveMerchant
        XCTAssertNotEqual(RecurringAssignments.canonicalKey(a), RecurringAssignments.canonicalKey(b))
    }

    /// Ein fremder Empfänger behält seinen Namen.
    func test_fremderEmpfaengerUnberuehrt() {
        let fremd = TransactionsResponse.Transaction(
            bookingDate: "2026-11-15", valueDate: "2026-11-15", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-50,00"),
            creditor: TransactionsResponse.Party(name: "Rewe Markt", fullName: "Rewe Markt",
                                                 iban: "DE02120300000000202051", bic: nil),
            debtor: nil, remittanceInformation: ["Einkauf"], additionalInformation: nil, purposeCode: nil)
        // „Rewe Markt" wird über die Markenliste zu „Rewe" — das ist gewollt und alt.
        // Hier zählt nur: Er wird nicht zum Übertrag.
        let name = MerchantResolver.resolve(transaction: fremd).effectiveMerchant
        XCTAssertFalse(name.hasPrefix("Übertrag"), name)
        XCTAssertTrue(name.hasPrefix("Rewe"), name)
    }
}

// MARK: - Zwei Verträge beim selben Anbieter
//
// Gemeldet am 20.11.2026: zweimal 25 EUR monatlich bei derselben Versicherung,
// gleicher Empfänger, gleiche IBAN, gleicher Tag. Erkannt wurde eine, und die Hälfte
// des Geldes fehlte in jeder Summe. Unterscheidbar sind sie nur an der Vertragsnummer
// im Verwendungszweck.

final class ZweiVertraegeTests: XCTestCase {

    private func beitrag(_ datum: String, _ zweck: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-25,00"),
            creditor: TransactionsResponse.Party(name: "Provinzial", fullName: "Provinzial",
                                                 iban: "DE02120300000061028", bic: nil),
            debtor: nil, remittanceInformation: [zweck],
            additionalInformation: nil, purposeCode: nil)
    }

    private let monate = ["2026-08-01", "2026-09-01", "2026-10-01", "2026-11-01"]

    func test_vertragsnummerWirdErkannt() {
        XCTAssertEqual(SubscriptionDetector.vertragsnummer("Basis GarantRente Vario L111505184 01.11.2026"),
                       "L111505184")
        XCTAssertNil(SubscriptionDetector.vertragsnummer("Beitrag 01.11.2026"),
                     "ein Datum ist keine Vertragsnummer")
    }

    func test_zweiVertraegeWerdenGetrennt() {
        let txs = monate.flatMap { [beitrag($0, "Basis GarantRente Vario L111505184 \($0)"),
                                    beitrag($0, "Fondsgeb. Rentenversicherung L111505192 \($0)")] }
        let treffer = SubscriptionDetector.detect(in: txs, jetzt: stichtag("2026-11-05"))

        XCTAssertEqual(treffer.count, 2)
        XCTAssertEqual(Set(treffer.map(\.displayName)), ["Provinzial"],
                       "die Vertragsnummer gehoert in die Identitaet, nicht in den Namen")
        XCTAssertEqual(Set(treffer.map(\.id)).count, 2, "zwei Identitaeten, sonst trifft Verschieben beide")
        XCTAssertEqual(treffer.map(\.averageAmount), [25, 25])
    }

    /// Eine Nummer, die sich jeden Monat ändert, darf die Gruppe nicht zerlegen: Aus
    /// einem erkannten Posten würde sonst gar keiner.
    func test_wechselndeNummerTeiltNicht() {
        let txs = monate.enumerated().map { beitrag($0.element, "Rechnung 90000\($0.offset)1 Beitrag") }
        XCTAssertEqual(SubscriptionDetector.detect(in: txs, jetzt: stichtag("2026-11-05")).count, 1)
    }

    /// Versicherungen sind Verträge, nie Abos.
    func test_versicherungIstEinVertrag() throws {
        let txs = monate.map { beitrag($0, "Beitrag Vertrag L111505184") }
        let posten = try XCTUnwrap(SubscriptionDetector.detect(in: txs, jetzt: stichtag("2026-11-05")).first)
        XCTAssertEqual(posten.category, .insurance)
        XCTAssertEqual(posten.defaultTab, .vertraege)
    }
}

// MARK: - Nachtraege vom 20.11.2026

extension ZweiVertraegeTests {

    /// Die Nummer eines Versicherers hat den Buchstaben **mittendrin**. Ein Muster,
    /// das ihn nur am Anfang zuliess, fand hier nichts, und zwei Vertraege blieben
    /// einer: 6,80 Kranken- und 10,03 Sachversicherung, 26 Buchungen in einer Gruppe.
    func test_buchstabeMittendrin() {
        XCTAssertEqual(SubscriptionDetector.vertragsnummer("061118726A00016 01.11.2026 Krankenversicherung"),
                       "061118726A00016")
        XCTAssertEqual(SubscriptionDetector.vertragsnummer("081738792C00012 01.11.2026 Sachversicherung"),
                       "081738792C00012")
    }

    /// Und nichts, was nur nach Nummer aussieht.
    func test_keineNummerInDatumUndBetrag() {
        XCTAssertNil(SubscriptionDetector.vertragsnummer("Beitrag 01.11.2026 25,00 EUR"))
        XCTAssertNil(SubscriptionDetector.vertragsnummer("Monatlicher Mitgliedsbeitrag"))
    }
}

/// Ein Übertrag behält seine IBAN im Gruppenschlüssel, auch wenn der Kontoname eine
/// bekannte Marke enthält.
///
/// Gemeldet am 20.11.2026: „Übertrag an C24 Bank" enthält „C24", galt deshalb als
/// bekannte Marke, und bei bekannten Marken fällt die IBAN aus dem Schlüssel. Der
/// Abgleich mit dem abgerufenen Dauerauftrag scheiterte, es standen zwei Zeilen da,
/// und beide teilten sich den kanonischen Schlüssel: Löschen traf zwei auf einmal.
final class UebertragSchluesselTests: XCTestCase {

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([
            (slotId: "a", iban: "DE83460500010001808336", inhaber: "Maik Klotz"),
            (slotId: "b", iban: "DE08500240247929453801", inhaber: "Maik Klotz"),
            (slotId: "c", iban: "NL20BUNQ2207070387", inhaber: "Maik Klotz"),
        ])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func uebertrag(_ datum: String, nach iban: String, _ betrag: String)
    -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: betrag),
            creditor: TransactionsResponse.Party(name: "Maik Klotz", fullName: "Maik Klotz",
                                                 iban: iban, bic: nil),
            debtor: nil, remittanceInformation: ["Uebertrag"],
            additionalInformation: nil, purposeCode: nil)
    }

    func test_zweiZieleBleibenZweiSchluessel() {
        let monate = ["2026-08-15", "2026-09-15", "2026-10-15", "2026-11-15"]
        let txs = monate.flatMap { [
            uebertrag($0, nach: "DE08500240247929453801", "-700,00"),
            uebertrag($0, nach: "NL20BUNQ2207070387", "-1200,00"),
        ] }
        let treffer = SubscriptionDetector.detect(in: txs, jetzt: stichtag("2026-11-19"))

        XCTAssertEqual(treffer.count, 2)
        XCTAssertEqual(Set(treffer.map { RecurringAssignments.canonicalKey($0.id) }).count, 2,
                       "ein gemeinsamer Schluessel hiesse: loeschen trifft beide")
    }
}

