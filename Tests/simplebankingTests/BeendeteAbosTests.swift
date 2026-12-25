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

    private let eigeneIban = "DE73460500010001234567"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: eigeneIban, inhaber: "Karl Mustermann")])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func uebertrag(_ datum: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-1000,00"),
            creditor: TransactionsResponse.Party(name: "Karl Mustermann", fullName: "Karl Mustermann",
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

// MARK: - Eigene Konten heißen wie das Konto
//
// Gemeldet am 20.11.2026 aus dem laufenden Programm, in drei Runden: erst hießen vier
// Überträge auf vier eigene Konten alle „Unbekannt", dann „Übertrag an Konto 0387",
// dann stand in der Liste wörtlich „Übertrag an Optional("bunq")" und „Übertrag an
// nil". Gewünscht ist der Name des Kontos und sonst nichts.

final class EigenesKontoAlsNameTests: XCTestCase {

    private let andere = "NL83BUNQ3456789123"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([
            (slotId: "a", iban: "DE73460500010001234567", inhaber: "Karl Mustermann"),
            (slotId: "b", iban: andere, inhaber: "Karl Mustermann"),
        ])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    private func uebertrag(nach iban: String, zweck: String = "Haushaltsgeld") -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: "2026-11-15", valueDate: "2026-11-15", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-1000,00"),
            creditor: TransactionsResponse.Party(name: "Karl Mustermann", fullName: "Karl Mustermann",
                                                 iban: iban, bic: nil),
            debtor: nil, remittanceInformation: [zweck],
            additionalInformation: nil, purposeCode: nil)
    }

    /// Kein Füllwort, kein „Unbekannt", und zwei Ziele heißen verschieden.
    func test_zweiZieleZweiNamenOhneFuellwort() {
        let a = MerchantResolver.resolve(transaction: uebertrag(nach: andere)).effectiveMerchant
        let b = MerchantResolver.resolve(transaction: uebertrag(nach: "DE11500105170000000999")).effectiveMerchant

        XCTAssertNotEqual(a, b)
        XCTAssertNotEqual(a, MerchantResolver.unknownMerchant)
        XCTAssertFalse(a.contains("Übertrag"), a)
    }

    /// Eine Marke im Verwendungszweck benennt ein Konto, das nicht in der App ist.
    func test_markeImZweckBenenntDasKonto() {
        let name = MerchantResolver.resolve(
            transaction: uebertrag(nach: "DE74110101018912345678", zweck: "BISON App")).effectiveMerchant
        XCTAssertEqual(name, "BISON")
    }

    /// Der Fehler, der „Optional("bunq")" in die Liste schrieb: Die Funktion liefert
    /// immer einen fertigen Namen, auch wenn sie gar nichts weiß.
    func test_nameIstNieOptionalOderNil() {
        for iban in [andere, "DE74110101018912345678", "XX00"] {
            let name = MerchantResolver.eigenesKontoName(iban: iban, zweck: nil)
            XCTAssertFalse(name.contains("Optional"), name)
            XCTAssertFalse(name.contains("nil"), name)
            XCTAssertFalse(name.isEmpty)
        }
    }

    /// Ein abgerufener Dauerauftrag aufs eigene Konto: derselbe Name wie der erkannte
    /// Zwilling, Reiter „Sparen", und ein Schlüssel, den keine gleichnamige Marke teilt.
    func test_dauerauftragAufsEigeneKonto() {
        let auftrag = Dauerauftrag(
            id: "x", empfaenger: "Karl Mustermann", empfaengerIban: "DE74110101018912345678",
            betrag: 100, waehrung: "EUR", takt: .monthly,
            naechsteFaelligkeit: stichtag("2026-12-10"), start: stichtag("2025-01-01"),
            ende: nil, zweck: "BISON App")
        let k = auftrag.alsKandidat()
        XCTAssertEqual(k.displayName, "BISON")
        XCTAssertTrue(k.istUmbuchung)
        XCTAssertEqual(k.defaultTab, .sparen)
        XCTAssertFalse(k.displayName.contains("Optional"))
    }

    /// „C24 Bank" heißt das Zielkonto **und** die Bank daneben. Der Schlüssel trennt sie,
    /// sonst löscht ein Klick beide.
    func test_gleichnamigeMarkeTeiltKeinenSchluessel() {
        let uebertrag = "C24 Bank|\(MerchantResolver.eigenesKontoZusatz)45678912"
        XCTAssertNotEqual(RecurringAssignments.canonicalKey(uebertrag),
                          RecurringAssignments.canonicalKey("C24 Bank|76543219"))
    }
}

// MARK: - Abo zwischen Einzelkäufen beim selben Anbieter
//
// Über Klarna laufen ein monatliches Abo und Einzelkäufe beim selben Anbieter unter einem
// Namen. Zusammen ergeben sie einen Mittelwert, den niemand zahlt.

final class AboAusSammelpostenTests: XCTestCase {

    private func kauf(_ datum: String, _ betrag: Double) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR",
                                                amount: String(format: "%.2f", -betrag).replacingOccurrences(of: ".", with: ",")),
            creditor: TransactionsResponse.Party(name: "Klarna Bank", fullName: "Klarna Bank", iban: nil, bic: nil),
            debtor: nil, remittanceInformation: ["Purchase at Anthropic"],
            additionalInformation: nil, purposeCode: nil)
    }

    func test_claudeHeisstAnthropic() {
        let alt = TransactionsResponse.Transaction(
            bookingDate: "2026-10-10", valueDate: "2026-10-10", status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-100,00"),
            creditor: TransactionsResponse.Party(name: "Klarna Bank", fullName: "Klarna Bank", iban: nil, bic: nil),
            debtor: nil, remittanceInformation: ["Purchase at Claude"], additionalInformation: nil, purposeCode: nil)
        XCTAssertEqual(MerchantResolver.resolve(transaction: alt).effectiveMerchant, "Anthropic")
    }

    func test_aboWirdAusDenEinzelkaeufenGeloest() {
        let abo = ["2026-06-10", "2026-07-10", "2026-08-11", "2026-09-10", "2026-10-12", "2026-11-10"].map { kauf($0, 100) }
        let kaeufe = [kauf("2026-06-17", 12), kauf("2026-06-22", 24), kauf("2026-07-15", 24),
                      kauf("2026-08-27", 21), kauf("2026-11-02", 20)]
        let ergebnis = SubscriptionDetector.aboAusSammelposten(["Anthropic|agg": abo + kaeufe])
        XCTAssertEqual(ergebnis["Anthropic|agg"]?.count, 6)
        XCTAssertEqual(Set(ergebnis["Anthropic|agg"]?.map { abs($0.parsedAmount) } ?? []), [100])
    }

    /// Ein Abo wird von 12,00 auf 8,00 billiger. Ein Betragsfenster schnitt die neuen
    /// Buchungen ab, und das Abo galt danach als beendet. Die Fortsetzung im
    /// Rhythmus gehört dazu, egal zu welchem Preis.
    func test_preissenkungBleibtImAbo() {
        let zwoelf = ["2026-05-20", "2026-06-22", "2026-07-20", "2026-08-20", "2026-09-21"].map { kauf($0, 12) }
        let acht = ["2026-10-20", "2026-11-20"].map { kauf($0, 8) }
        let ergebnis = SubscriptionDetector.aboAusSammelposten(["Musterabo|agg": zwoelf + acht])
        XCTAssertEqual(ergebnis["Musterabo|agg"]?.count, 7)
    }

    /// Ohne wiederkehrenden Kern bleibt alles, wie es ist.
    func test_ohneKernUnveraendert() {
        let kaeufe = [kauf("2026-06-02", 6), kauf("2026-06-05", 18), kauf("2026-08-15", 45)]
        XCTAssertEqual(SubscriptionDetector.aboAusSammelposten(["Shop|agg": kaeufe])["Shop|agg"]?.count, 3)
    }
}

// MARK: - Zwei Verträge beim selben Anbieter
//
// Gemeldet am 20.11.2026: zweimal derselbe Monatsbeitrag bei einer Versicherung,
// gleicher Empfänger, gleiche IBAN, gleicher Tag. Erkannt wurde einer, und die Hälfte
// des Geldes fehlte in jeder Summe. Unterscheidbar sind sie nur an der Vertragsnummer
// im Verwendungszweck.

final class ZweiVertraegeTests: XCTestCase {

    private func beitrag(_ datum: String, _ zweck: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-30,00"),
            creditor: TransactionsResponse.Party(name: "Beispiel Versicherung", fullName: "Beispiel Versicherung",
                                                 iban: "DE02120300000061028", bic: nil),
            debtor: nil, remittanceInformation: [zweck],
            additionalInformation: nil, purposeCode: nil)
    }

    private let monate = ["2026-08-01", "2026-09-01", "2026-10-01", "2026-11-01"]

    func test_vertragsnummerWirdErkannt() {
        XCTAssertEqual(SubscriptionDetector.vertragsnummer("Rente Muster L567891234 01.11.2026"),
                       "L567891234")
        XCTAssertNil(SubscriptionDetector.vertragsnummer("Beitrag 01.11.2026"),
                     "ein Datum ist keine Vertragsnummer")
    }

    func test_zweiVertraegeWerdenGetrennt() {
        let txs = monate.flatMap { [beitrag($0, "Rente Muster L567891234 \($0)"),
                                    beitrag($0, "Rente Beispiel L678912345 \($0)")] }
        let treffer = SubscriptionDetector.detect(in: txs, jetzt: stichtag("2026-11-05"))

        XCTAssertEqual(treffer.count, 2)
        XCTAssertEqual(Set(treffer.map(\.displayName)), ["Beispiel Versicherung"],
                       "die Vertragsnummer gehoert in die Identitaet, nicht in den Namen")
        XCTAssertEqual(Set(treffer.map(\.id)).count, 2, "zwei Identitaeten, sonst trifft Verschieben beide")
        XCTAssertEqual(treffer.map(\.averageAmount), [30, 30])
    }

    /// Eine Nummer, die sich jeden Monat ändert, darf die Gruppe nicht zerlegen: Aus
    /// einem erkannten Posten würde sonst gar keiner.
    func test_wechselndeNummerTeiltNicht() {
        let txs = monate.enumerated().map { beitrag($0.element, "Rechnung 90000\($0.offset)1 Beitrag") }
        XCTAssertEqual(SubscriptionDetector.detect(in: txs, jetzt: stichtag("2026-11-05")).count, 1)
    }

    /// Versicherungen sind Verträge, nie Abos.
    func test_versicherungIstEinVertrag() throws {
        let txs = monate.map { beitrag($0, "Beitrag Vertrag L567891234") }
        let posten = try XCTUnwrap(SubscriptionDetector.detect(in: txs, jetzt: stichtag("2026-11-05")).first)
        XCTAssertEqual(posten.category, .insurance)
        XCTAssertEqual(posten.defaultTab, .vertraege)
    }
}

// MARK: - Nachtraege vom 20.11.2026

extension ZweiVertraegeTests {

    /// Die Nummer eines Versicherers hat den Buchstaben **mittendrin**. Ein Muster,
    /// das ihn nur am Anfang zuliess, fand hier nichts, und zwei Vertraege blieben
    /// einer.
    func test_buchstabeMittendrin() {
        XCTAssertEqual(SubscriptionDetector.vertragsnummer("078912345A67891 05.01.2026 Krankenversicherung"),
                       "078912345A67891")
        XCTAssertEqual(SubscriptionDetector.vertragsnummer("089123456C78912 05.01.2026 Sachversicherung"),
                       "089123456C78912")
    }

    /// Und nichts, was nur nach Nummer aussieht.
    func test_keineNummerInDatumUndBetrag() {
        XCTAssertNil(SubscriptionDetector.vertragsnummer("Beitrag 01.11.2026 30,00 EUR"))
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
            (slotId: "a", iban: "DE73460500010001234567", inhaber: "Karl Mustermann"),
            (slotId: "b", iban: "DE65500240242345678912", inhaber: "Karl Mustermann"),
            (slotId: "c", iban: "NL83BUNQ3456789123", inhaber: "Karl Mustermann"),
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
            creditor: TransactionsResponse.Party(name: "Karl Mustermann", fullName: "Karl Mustermann",
                                                 iban: iban, bic: nil),
            debtor: nil, remittanceInformation: ["Uebertrag"],
            additionalInformation: nil, purposeCode: nil)
    }

    func test_zweiZieleBleibenZweiSchluessel() {
        let monate = ["2026-08-15", "2026-09-15", "2026-10-15", "2026-11-15"]
        let txs = monate.flatMap { [
            uebertrag($0, nach: "DE65500240242345678912", "-700,00"),
            uebertrag($0, nach: "NL83BUNQ3456789123", "-1200,00"),
        ] }
        let treffer = SubscriptionDetector.detect(in: txs, jetzt: stichtag("2026-11-19"))

        XCTAssertEqual(treffer.count, 2)
        XCTAssertEqual(Set(treffer.map { RecurringAssignments.canonicalKey($0.id) }).count, 2,
                       "ein gemeinsamer Schluessel hiesse: loeschen trifft beide")
    }
}

