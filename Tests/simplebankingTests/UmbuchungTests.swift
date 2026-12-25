import XCTest
@testable import simplebanking

// MARK: - Überträge zwischen eigenen Konten
//
// Überträge verschieben die ausgewiesenen Monatssummen deutlich: Auf der einen Seite
// zählten sie als Einnahme, auf der anderen als Ausgabe, beide Zahlen falsch.
//
// Zwei Wege sind nötig, keiner reicht allein:
// - Viele tragen **nur** die eigene IBAN. Die Gegenseite nennt oft keinen Namen
//   („Haushaltsgeld", Empfänger leer) oder einen verkürzten.
// - Andere tragen **nur** den eigenen Namen. Das sind Konten bei Banken, die gar nicht in
//   der App stehen, deren IBAN die App also nicht kennen kann.
//
// Beides hat `OwnPartyRegistry` längst; hier wird es nur gefragt.

final class UmbuchungTests: XCTestCase {

    private let eigeneIban = "DE73460500010001234567"
    private let zweiteIban = "DE65500240242345678912"

    override func setUp() {
        super.setUp()
        OwnPartyRegistry.ersetzen([
            (slotId: "a", iban: eigeneIban, inhaber: "Karl Mustermann"),
            (slotId: "b", iban: zweiteIban, inhaber: "Karl Mustermann"),
        ])
    }

    override func tearDown() {
        OwnPartyRegistry.leeren()
        super.tearDown()
    }

    // MARK: Erkennung

    /// Ausgang auf ein eigenes Konto. Die Gegenseite ist der Empfänger.
    func test_ausgangAufEigenesKonto() {
        XCTAssertTrue(TransactionCategorizer.istUmbuchung(
            amount: -1200, empfaenger: "Karl Mustermann", absender: nil, gegenseiteIban: zweiteIban, istLastschrift: false))
    }

    /// Eingang vom eigenen Konto. Die Gegenseite ist der Absender.
    func test_eingangVomEigenenKonto() {
        XCTAssertTrue(TransactionCategorizer.istUmbuchung(
            amount: 1200, empfaenger: nil, absender: "Karl Mustermann", gegenseiteIban: eigeneIban, istLastschrift: false))
    }

    /// Der Fall, den die IBAN-Liste nicht fangen kann: ein Konto bei einer Bank, die
    /// nicht in der App steht. Nur der Name verrät ihn.
    func test_nurNamensgleichheit() {
        XCTAssertTrue(TransactionCategorizer.istUmbuchung(
            amount: -500, empfaenger: "Karl Mustermann", absender: nil,
            gegenseiteIban: "DE99999999999999999999", istLastschrift: false))
    }

    /// Der Fall, den die Namensgleichheit nicht fangen kann: „Haushaltsgeld" ohne Namen.
    func test_nurIban() {
        XCTAssertTrue(TransactionCategorizer.istUmbuchung(
            amount: -1200, empfaenger: nil, absender: nil, gegenseiteIban: zweiteIban, istLastschrift: false))
    }

    /// Die eigene Seite darf nicht zählen. Bei einer Ausgabe sind wir der Absender —
    /// würde die geprüft, wäre **jede** Ausgabe eine Umbuchung.
    func test_eigeneSeiteMachtKeineUmbuchung() {
        XCTAssertFalse(TransactionCategorizer.istUmbuchung(
            amount: -42.00, empfaenger: "Rewe", absender: "Karl Mustermann", gegenseiteIban: nil, istLastschrift: false))
    }

    func test_fremdeZahlungBleibtFremd() {
        XCTAssertFalse(TransactionCategorizer.istUmbuchung(
            amount: -42.00, empfaenger: "Rewe", absender: nil,
            gegenseiteIban: "DE02120300000000202051", istLastschrift: false))
    }

    /// Ohne eingetragene Konten verhält sich alles wie vorher.
    func test_ohneRegisterKeineUmbuchung() {
        OwnPartyRegistry.leeren()
        XCTAssertFalse(TransactionCategorizer.istUmbuchung(
            amount: -1200, empfaenger: "Karl Mustermann", absender: nil, gegenseiteIban: zweiteIban, istLastschrift: false))
    }

    // MARK: Kategorie

    private func kategorie(_ betrag: Double, empfaenger: String?, absender: String?,
                           iban: String?, zweck: String = "Haushaltsgeld") -> TransactionCategory {
        TransactionCategorizer.category(
            txID: "test-\(UUID().uuidString)", slotId: "a", amount: betrag,
            empfaenger: empfaenger, absender: absender, verwendungszweck: zweck,
            additionalInformation: nil, effectiveMerchant: empfaenger ?? absender,
            gegenseiteIban: iban)
    }

    /// Der Eingang darf **nicht** mehr „Einkommen" heißen. Das ist die Zeile, die 31
    /// Buchungen in der Einkommensstatistik erfunden hat.
    func test_eingangIstUmbuchungUndNichtEinkommen() {
        XCTAssertEqual(kategorie(1200, empfaenger: nil, absender: "Karl Mustermann",
                                 iban: eigeneIban), .umbuchung)
    }

    func test_ausgangIstUmbuchungUndNichtSonstiges() {
        XCTAssertEqual(kategorie(-1200, empfaenger: "Karl Mustermann", absender: nil,
                                 iban: zweiteIban), .umbuchung)
    }

    /// Gehalt bleibt Einkommen.
    func test_echterEingangBleibtEinkommen() {
        XCTAssertEqual(kategorie(3200, empfaenger: nil, absender: "Arbeitgeber GmbH",
                                 iban: "DE02120300000000202051", zweck: "Lohn/Gehalt"), .einkommen)
    }

    // MARK: Fixkosten

    /// Ein monatlicher Dauerauftrag aufs eigene Tagesgeld sieht für jede Erkennung aus
    /// wie ein Abo: gleicher Empfänger, gleicher Betrag, gleicher Abstand.
    func test_fixkostenZaehlenUmbuchungenNichtMit() {
        let uebertraege = (0..<6).map { monat in
            TransactionsResponse.Transaction(
                bookingDate: String(format: "2026-%02d-15", monat + 1),
                valueDate: String(format: "2026-%02d-15", monat + 1),
                status: "booked", endToEndId: nil,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: "-1000,00"),
                creditor: TransactionsResponse.Party(name: "Karl Mustermann", fullName: "Karl Mustermann",
                                                     iban: zweiteIban, bic: nil),
                debtor: nil,
                remittanceInformation: ["Sparen"], additionalInformation: "DAUERAUFTRAG",
                purposeCode: nil)
        }
        XCTAssertTrue(FixedCostsAnalyzer.analyze(transactions: uebertraege).isEmpty,
                      "der Dauerauftrag auf das eigene Konto wurde als Fixkosten gezaehlt")
    }

    // MARK: Lastschrift ist nie eine Umbuchung

    /// Gemeldet am 19.11.2026: Die monatliche Kreditrate fehlte in den Fixkosten.
    ///
    /// Bei einem Darlehen trägt die Bank den **Kontoinhaber** als Gläubiger ein, die
    /// Gegen-IBAN ist das Darlehenskonto. Über die Namensgleichheit wäre das eine
    /// Umbuchung, und die Rate verschwände aus Kategorie und Fixkosten.
    func test_kreditrateIstKeineUmbuchung() {
        XCTAssertTrue(TransactionCategorizer.istUmbuchung(
            amount: -687.42, empfaenger: "Karl Mustermann", absender: nil,
            gegenseiteIban: "DE24460500010765432198", istLastschrift: false),
            "Vorbedingung: ohne die Lastschrift-Regel schlaegt die Namensgleichheit zu")

        XCTAssertFalse(TransactionCategorizer.istUmbuchung(
            amount: -687.42, empfaenger: "Karl Mustermann", absender: nil,
            gegenseiteIban: "DE24460500010765432198", istLastschrift: true))
    }

    /// Jede Bank sagt es anders: Sparkasse und ING im Buchungstext, C24 im ISO-Code.
    func test_lastschriftErkennungProBank() {
        XCTAssertTrue(TransactionCategorizer.istLastschrift(
            bankTransactionCode: "ISO:PMNT/RDDT/ESDD", additionalInformation: nil), "C24")
        XCTAssertTrue(TransactionCategorizer.istLastschrift(
            bankTransactionCode: "SWIFT:DDT;GVC:105", additionalInformation: "FOLGELASTSCHRIFT"), "Sparkasse")
        XCTAssertTrue(TransactionCategorizer.istLastschrift(
            bankTransactionCode: nil, additionalInformation: "EINZUG RATE/ANNUITAET"), "Sparkasse, Darlehen")
        XCTAssertFalse(TransactionCategorizer.istLastschrift(
            bankTransactionCode: "ISO:PMNT/RCDT/ESCT", additionalInformation: nil), "Ueberweisung")
        XCTAssertFalse(TransactionCategorizer.istLastschrift(
            bankTransactionCode: nil, additionalInformation: "DAUERAUFTRAG"))
    }

    /// Der Dauerauftrag aufs eigene Konto bleibt eine Umbuchung — er ist keine
    /// Lastschrift.
    func test_dauerauftragBleibtUmbuchung() {
        XCTAssertTrue(TransactionCategorizer.istUmbuchung(
            amount: -1000, empfaenger: "Karl Mustermann", absender: nil, gegenseiteIban: zweiteIban,
            istLastschrift: TransactionCategorizer.istLastschrift(
                bankTransactionCode: "ISO:PMNT/ICDT/STDO", additionalInformation: "DAUERAUFTRAG")))
    }

    // MARK: Inhaber aus den Buchungen lernen

    /// `BankSlot.ownerName` fuellt sich erst bei einem Kontenabruf. Bis dahin steht der
    /// Name trotzdem in jeder eigenen Ausgabe: Dort sind wir der Debtor.
    func test_inhaberWirdAusEigenerAusgabeGelernt() {
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: eigeneIban, inhaber: nil)])
        XCTAssertFalse(OwnPartyRegistry.istEigeneSeite(name: "Karl Mustermann", iban: nil, slotId: "a"))

        OwnPartyRegistry.lerneInhaber(ausAusgabe: -42, debtorName: "Karl Mustermann", debtorIban: eigeneIban)
        XCTAssertTrue(OwnPartyRegistry.istEigeneSeite(name: "Karl Mustermann", iban: nil, slotId: "a"))
    }

    /// Nur aus Ausgaben und nur von eigenen IBANs — sonst wuerde ein fremder Zahler
    /// zum Kontoinhaber erklaert.
    func test_lernenNurAusEigenerAusgabe() {
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: eigeneIban, inhaber: nil)])
        OwnPartyRegistry.lerneInhaber(ausAusgabe: 500, debtorName: "Fremde GmbH", debtorIban: eigeneIban)
        OwnPartyRegistry.lerneInhaber(ausAusgabe: -500, debtorName: "Fremde GmbH", debtorIban: "DE99999999999999999999")
        XCTAssertFalse(OwnPartyRegistry.istEigeneSeite(name: "Fremde GmbH", iban: nil, slotId: "a"))
    }

    /// Als Schuldner steht bei Kartenzahlungen mitunter „issuer" und bei anderen nur ein
    /// Nachname. Ein einzelnes Wort ist kein Kontoinhaber, sonst wird jeder Händler mit diesem Wort zur eigenen Seite.
    func test_einzelnesWortWirdNichtGelernt() {
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: eigeneIban, inhaber: nil)])
        OwnPartyRegistry.lerneInhaber(ausAusgabe: -12, debtorName: "ISSUER", debtorIban: eigeneIban)
        OwnPartyRegistry.lerneInhaber(ausAusgabe: -12, debtorName: "MUSTERMANN", debtorIban: eigeneIban)
        XCTAssertFalse(OwnPartyRegistry.istEigeneSeite(name: "Issuer", iban: nil, slotId: "a"))
        XCTAssertFalse(OwnPartyRegistry.istEigeneSeite(name: "Mustermann", iban: nil, slotId: "a"))

        OwnPartyRegistry.lerneInhaber(ausAusgabe: -12, debtorName: "Mustermann, Karl", debtorIban: eigeneIban)
        XCTAssertTrue(OwnPartyRegistry.istEigeneSeite(name: "Mustermann, Karl", iban: nil, slotId: "a"))
    }

    /// Bei einer Darlehens-Lastschrift trägt die Bank den Kontoinhaber als Gläubiger
    /// ein. Der Name wird unterdrückt, „Unbekannt" hülfe aber niemandem: Die IBAN
    /// verrät das Institut, und genau so steht es im Auszug der Gegenbank.
    func test_eigenerNameMitFremderIbanWirdZurBank() {
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: zweiteIban, inhaber: "Karl Mustermann")])
        let aufloesung = MerchantResolver.resolve(
            empfaenger: "Karl Mustermann", absender: "KARL MUSTERMANN",
            verwendungszweck: "Rechnung Darl-Leist. 765432198 01.10.2026- 30.10.20 Saldo: 123.456,78",
            additionalInformation: nil,
            direction: .outgoing,
            empfaengerIban: "DE24460500010765432198",
            absenderIban: zweiteIban)
        XCTAssertEqual(aufloesung.source, "bank_aus_iban")
        XCTAssertFalse(aufloesung.effectiveMerchant.localizedCaseInsensitiveContains("mustermann"),
                       "der Kontoinhaber steht wieder als Haendler da: \(aufloesung.effectiveMerchant)")
    }
}
