import XCTest
@testable import simplebanking

// MARK: - Die CSV-Exporte der Banken
//
// Die Kopfzeilen und der Aufbau der Datenzeilen folgen den Exporten der Banken. Die Formate
// unterscheiden sich an Stellen, die man sich nicht ausdenkt: Trennzeichen, Kodierung,
// Datumsformat, Währungszeichen im Betrag, und dieselbe Information mal als Spalte, mal in
// einen Fließtext gequetscht. Die Buchungen darin sind frei erfunden.

final class BankCSVImporterTests: XCTestCase {

    // MARK: Formaterkennung

    private let kopfSparkasseCamt = "\"Auftragskonto\";\"Buchungstag\";\"Valutadatum\";\"Buchungstext\";\"Verwendungszweck\";\"Glaeubiger ID\";\"Mandatsreferenz\";\"Kundenreferenz (End-to-End)\";\"Sammlerreferenz\";\"Lastschrift Ursprungsbetrag\";\"Auslagenersatz Ruecklastschrift\";\"Beguenstigter/Zahlungspflichtiger\";\"Kontonummer/IBAN\";\"BIC (SWIFT-Code)\";\"Betrag\";\"Waehrung\";\"Info\";\"Kategorie\""
    private let kopfSparkasseMT = "\"Auftragskonto\";\"Buchungstag\";\"Valutadatum\";\"Buchungstext\";\"Verwendungszweck\";\"Beguenstigter/Zahlungspflichtiger\";\"Kontonummer\";\"BLZ\";\"Betrag\";\"Waehrung\";\"Info\""
    private let kopfC24 = "Transaktionstyp,Buchungsdatum,Karteneinsatz,Betrag,Zahlungsempfänger,IBAN,BIC,Verwendungszweck,Beschreibung,Kontonummer,Kontoname,Kategorie,Unterkategorie,Bargeldabhebung"
    private let kopfBunq = "\"Date\";\"Interest Date\";\"Amount\";\"Account\";\"Counterparty\";\"Name\";\"Description\""
    private let kopfCoba = "Buchungstag;Wertstellung;Umsatzart;Buchungstext;Betrag;Währung;IBAN Kontoinhaber;Kategorie;Sender;Empfänger;Verwendungszweck"

    func test_formateWerdenAnDerKopfzeileErkannt() {
        XCTAssertEqual(BankCSVImporter.erkenneFormat(kopfzeile: kopfSparkasseCamt), .sparkasseCamt)
        XCTAssertEqual(BankCSVImporter.erkenneFormat(kopfzeile: kopfSparkasseMT), .sparkasseMT940)
        XCTAssertEqual(BankCSVImporter.erkenneFormat(kopfzeile: kopfC24), .c24)
        XCTAssertEqual(BankCSVImporter.erkenneFormat(kopfzeile: kopfBunq), .bunq)
        XCTAssertEqual(BankCSVImporter.erkenneFormat(kopfzeile: kopfCoba), .commerzbank)
    }

    /// Die beiden Sparkassen-Formate tragen dieselben ersten fünf Spalten. Nur die
    /// hinteren unterscheiden sie, und genau deshalb prüft die Erkennung mehrere.
    func test_dieBeidenSparkassenFormateVerwechselnSichNicht() {
        XCTAssertNotEqual(BankCSVImporter.erkenneFormat(kopfzeile: kopfSparkasseCamt),
                          BankCSVImporter.erkenneFormat(kopfzeile: kopfSparkasseMT))
    }

    func test_fremdesFormatWirdAbgelehnt() {
        XCTAssertNil(BankCSVImporter.erkenneFormat(kopfzeile: "Datum;Text;Summe"))
        XCTAssertThrowsError(try BankCSVImporter.parse(text: "Datum;Text;Summe\n01.01.2026;x;1,00"))
    }

    // MARK: Zerlegen

    /// Ein Verwendungszweck enthält Semikolons. Ein blankes `split` zerlegt die Zeile
    /// an genau dieser Stelle in zu viele Felder, und alles danach rutscht in die
    /// falsche Spalte — lautlos.
    func test_trennerInAnfuehrungszeichenZaehltNicht() {
        let felder = BankCSVImporter.felder("\"a\";\"b;c\";\"d\"", trenner: ";")
        XCTAssertEqual(felder, ["a", "b;c", "d"])
    }

    func test_doppeltesAnfuehrungszeichenIstEinEchtes() {
        XCTAssertEqual(BankCSVImporter.felder("\"sagt \"\"hallo\"\"\";\"x\"", trenner: ";"),
                       ["sagt \"hallo\"", "x"])
    }

    // MARK: Beträge und Daten

    func test_betraege() {
        XCTAssertEqual(BankCSVImporter.betrag("-123,45"), -123.45)
        XCTAssertEqual(BankCSVImporter.betrag("1.234,56"), 1234.56, "Tausenderpunkt")
        XCTAssertEqual(BankCSVImporter.betrag("500,00 €"), 500.00, "C24 schreibt das Zeichen mit")
        XCTAssertEqual(BankCSVImporter.betrag("-12.34"), -12.34, "Punkt ohne Komma ist Dezimaltrenner")
        XCTAssertNil(BankCSVImporter.betrag(""))
    }

    func test_datumsformate() {
        XCTAssertEqual(BankCSVImporter.datum("05.01.26"), "2026-01-05", "Sparkasse")
        XCTAssertEqual(BankCSVImporter.datum("06.01.2026"), "2026-01-06", "C24 und Commerzbank")
        XCTAssertEqual(BankCSVImporter.datum("2026-01-07"), "2026-01-07", "bunq")
        XCTAssertNil(BankCSVImporter.datum("irgendwas"))
    }

    // MARK: MT940-Präfixe und Fließtext-Label

    func test_mt940Praefixe() {
        let block = "EREF+2345678912345MREF+1AB2345CD6EFGCRED+DE98ZZZ09999999999"
            + "SVWZ+2345678912345/PP.1234.PP/. Musterladen GmbH"
        XCTAssertEqual(BankCSVImporter.teil(block, "EREF+"), "2345678912345")
        XCTAssertEqual(BankCSVImporter.teil(block, "MREF+"), "1AB2345CD6EFG")
        XCTAssertEqual(BankCSVImporter.teil(block, "CRED+"), "DE98ZZZ09999999999")
        XCTAssertEqual(BankCSVImporter.teil(block, "SVWZ+"),
                       "2345678912345/PP.1234.PP/. Musterladen GmbH")
        XCTAssertNil(BankCSVImporter.teil(block, "ABWA+"))
    }

    /// Der Händler hinter dem Kartenabwickler, hier im MT940-Format.
    func test_abwaTraegtDenHaendler() {
        let block = "SVWZ+2026-01-05T10.00Debitk.1 2030-01 Zahl.System DebitMastercard"
            + "ABWA+CRV.Musterbaeckerei Sch/Beispielstraat 1/Musterdam/NL/1"
        XCTAssertEqual(BankCSVImporter.teil(block, "ABWA+"),
                       "CRV.Musterbaeckerei Sch/Beispielstraat 1/Musterdam/NL/1")
    }

    func test_labelImFliesstext() {
        let block = "MUSTERBAUMARKT Musterstadt ELV12345678 05.01 10.00 End-to-End-Ref.: N12345678912345678912345678"
            + " Mandatsref: A1B2CDEF3GHJKLM4 Gläubiger-ID: DE98ZZZ09999999999 SEPA-BASISLASTSCHRIFT"
        XCTAssertEqual(BankCSVImporter.hinterLabel(block, "Mandatsref:"), "A1B2CDEF3GHJKLM4")
        XCTAssertEqual(BankCSVImporter.hinterLabel(block, "Gläubiger-ID:"), "DE98ZZZ09999999999")
        XCTAssertEqual(BankCSVImporter.hinterLabel(block, "End-to-End-Ref.:"), "N12345678912345678912345678")
    }

    /// `NOTPROVIDED` ist die Art der Banken, „keine Angabe" zu sagen. Als Referenz
    /// gespeichert wäre es eine, und zwar für jede Buchung dieselbe.
    func test_notprovidedIstKeineReferenz() {
        XCTAssertNil(BankCSVImporter.hinterLabel("End-to-End-Ref.: NOTPROVIDED Dauerauftrag",
                                                 "End-to-End-Ref.:"))
    }

    // MARK: Ganze Zeilen

    private func eine(_ kopf: String, _ zeile: String) throws -> TransactionsResponse.Transaction {
        let gelesen = try BankCSVImporter.parse(text: kopf + "\n" + zeile)
        return try XCTUnwrap(gelesen.transaktionen.first)
    }

    func test_sparkasseCamtZeile() throws {
        let tx = try eine(kopfSparkasseCamt,
            "\"DE73460500010001234567\";\"05.01.26\";\"07.01.26\";\"FOLGELASTSCHRIFT\";"
            + "\"Ihr Einkauf bei Musterladen\";\"DE98ZZZ09999999999\";\"1AB2345CD6EFG\";"
            + "\"2345678912345\";\"\";\"\";\"\";\"PayPal Europe S.a.r.l. et Cie S.C.A\";"
            + "\"LU89751000567891234E\";\"PPLXLUL2\";\"-12,34\";\"EUR\";\"Umsatz gebucht\";\"\"")
        XCTAssertEqual(tx.bookingDate, "2026-01-05")
        XCTAssertEqual(tx.valueDate, "2026-01-07")
        XCTAssertEqual(tx.amount?.amount, "-12,34")
        XCTAssertEqual(tx.additionalInformation, "FOLGELASTSCHRIFT")
        XCTAssertEqual(tx.mandateId, "1AB2345CD6EFG")
        XCTAssertEqual(tx.creditorId, "DE98ZZZ09999999999")
        XCTAssertEqual(tx.endToEndId, "2345678912345")
        // Ausgabe: Die Gegenseite ist der Empfänger, wir sind der Zahler.
        XCTAssertEqual(tx.creditor?.iban, "LU89751000567891234E")
        XCTAssertEqual(tx.debtor?.iban, "DE73460500010001234567")
    }

    /// Dieselbe Buchung im anderen Sparkassen-Format: alles Strukturierte steckt im
    /// Verwendungszweck.
    func test_sparkasseMT940Zeile() throws {
        let tx = try eine(kopfSparkasseMT,
            "\"DE73460500010001234567\";\"05.01.26\";\"05.01.26\";\"KARTENZAHLUNG\";"
            + "\"SVWZ+2026-01-05T10.00Debitk.1 2030-01 Zahl.System DebitMastercard"
            + "ABWA+CRV.Musterbaeckerei Sch/Beispielstraat 1/Musterdam/NL/1\";"
            + "\"Landesbank Hessen-Thuringen\";\"DE85500500000456789123\";\"HELADEFFXXX\";"
            + "\"-12,34\";\"EUR\";\"Umsatz gebucht\"")
        XCTAssertEqual(tx.additionalInformation, "KARTENZAHLUNG")
        XCTAssertEqual(tx.remittanceInformation?.first,
                       "2026-01-05T10.00Debitk.1 2030-01 Zahl.System DebitMastercard")
        XCTAssertEqual(tx.creditor?.ultimate,
                       "CRV.Musterbaeckerei Sch/Beispielstraat 1/Musterdam/NL/1")
        XCTAssertEqual(tx.creditor?.name, "Landesbank Hessen-Thuringen")
    }

    func test_c24Zeile() throws {
        let tx = try eine(kopfC24,
            "SEPA-Lastschrift,05.01.2026,,\"-100,00 €\",WEG Musterstr. 1 99999 Musterstadt,"
            + "DE91550104000876543219,MARKDEF1100,12345.678.912.34 Hausgeldeinzug 01/2026,,"
            + "2345678912,C24 Smartkonto,Weitere Ausgaben,Weitere Ausgaben,")
        XCTAssertEqual(tx.bookingDate, "2026-01-05")
        XCTAssertEqual(tx.amount?.amount, "-100,00")
        XCTAssertEqual(tx.additionalInformation, "SEPA-Lastschrift")
        XCTAssertEqual(tx.creditor?.iban, "DE91550104000876543219")
        XCTAssertEqual(tx.remittanceInformation?.first, "12345.678.912.34 Hausgeldeinzug 01/2026")
    }

    /// C24 führt den Zeitpunkt der Kartenzahlung in einer eigenen Spalte. Er gehört in
    /// den Zweck, sonst geht er beim Speichern verloren.
    func test_c24KarteneinsatzWandertInDenZweck() throws {
        let tx = try eine(kopfC24,
            "Kartenzahlung,07.01.2026,05.01.2026 10:00,\"-12,34 €\",Musterkaffee,,,,,"
            + "2345678912,C24 Smartkonto,Restaurant,Restaurant,")
        XCTAssertTrue(tx.remittanceInformation?.first?.contains("10:00") == true,
                      "Zeitstempel fehlt: \(tx.remittanceInformation ?? [])")
    }

    func test_bunqZeile() throws {
        let tx = try eine(kopfBunq,
            "\"2026-01-05\";\"2026-01-05\";\"-12,34\";\"NL83BUNQ3456789123\";\"\";"
            + "\"MUSTERMARKT\";\"MUSTERMARKT MUSTERSTADT, DE\"")
        XCTAssertEqual(tx.bookingDate, "2026-01-05")
        XCTAssertEqual(tx.amount?.amount, "-12,34")
        XCTAssertEqual(tx.creditor?.fullName, "MUSTERMARKT")
        XCTAssertEqual(tx.debtor?.iban, "NL83BUNQ3456789123")
    }

    func test_commerzbankZeile() throws {
        let tx = try eine(kopfCoba,
            "05.01.2026;05.01.2026;Lastschrift;MUSTERBAUMARKT Musterstadt ELV12345678 05.01 10.00 "
            + "End-to-End-Ref.: N234567891234567 Mandatsref: A1B2CDEF3GHJKLM4 "
            + "Gläubiger-ID: DE98ZZZ09999999999 SEPA-BASISLASTSCHRIFT erstmalig;"
            + "-12,34;EUR;DE62100400480321987654;;;MUSTERBAUMARKT Musterstadt Musterstrasse 1;ELV12345678")
        XCTAssertEqual(tx.bookingDate, "2026-01-05")
        XCTAssertEqual(tx.amount?.amount, "-12,34")
        XCTAssertEqual(tx.additionalInformation, "Lastschrift")
        XCTAssertEqual(tx.mandateId, "A1B2CDEF3GHJKLM4")
        XCTAssertEqual(tx.creditorId, "DE98ZZZ09999999999")
        XCTAssertEqual(tx.creditor?.fullName, "MUSTERBAUMARKT Musterstadt Musterstrasse 1")
    }

    /// Commerzbank mischt CRLF und CR in derselben Datei.
    func test_gemischteZeilenenden() throws {
        let gelesen = try BankCSVImporter.parse(text:
            kopfCoba + "\r\n05.01.2026;05.01.2026;Überweisung;x;500,00;EUR;DE62100400480321987654;;"
            + "Musterfirma e.K.;;RNr. 12\r06.01.2026;06.01.2026;Überweisung;y;-10,00;EUR;"
            + "DE62100400480321987654;;;Jemand;Zweck\r\n")
        XCTAssertEqual(gelesen.transaktionen.count, 2)
    }

    /// Ein Eingang dreht die Seiten: Dann sind wir der Empfänger.
    func test_eingangDrehtDieSeiten() throws {
        let tx = try eine(kopfBunq,
            "\"2026-01-05\";\"2026-01-05\";\"500,00\";\"NL83BUNQ3456789123\";"
            + "\"DE73460500010001234567\";\"Karl Mustermann\";\"Ausgleich\"")
        XCTAssertEqual(tx.creditor?.iban, "NL83BUNQ3456789123", "wir bekommen das Geld")
        XCTAssertEqual(tx.debtor?.iban, "DE73460500010001234567", "die Gegenseite zahlt")
    }

    /// Eine kaputte Zeile darf die Datei nicht wegwerfen.
    func test_unlesbareZeileWirdUebersprungen() throws {
        let gelesen = try BankCSVImporter.parse(text:
            kopfBunq
            + "\n\"kein Datum\";\"\";\"-1,00\";\"NL83BUNQ3456789123\";\"\";\"X\";\"\""
            + "\n\"2026-11-16\";\"2026-11-16\";\"-2,00\";\"NL83BUNQ3456789123\";\"\";\"Y\";\"\"")
        XCTAssertEqual(gelesen.transaktionen.count, 1)
    }

    // MARK: Kodierung

    /// Die Sparkasse liefert ISO-8859-1. Als UTF-8 gelesen zerfallen daran alle Umlaute,
    /// und zwar ohne Fehlermeldung.
    func test_isoLatin1WirdErkannt() throws {
        let daten = try XCTUnwrap("Beguenstigter;Grüße".data(using: .isoLatin1))
        XCTAssertEqual(BankCSVImporter.text(aus: daten), "Beguenstigter;Grüße")
    }

    func test_utf8MitBOM() throws {
        let daten = try XCTUnwrap("\u{feff}Transaktionstyp,Betrag".data(using: .utf8))
        XCTAssertEqual(BankCSVImporter.text(aus: daten), "Transaktionstyp,Betrag")
    }

    // MARK: Gehört die Datei zu diesem Konto?

    /// Der Import schreibt in den Slot, der gerade gewählt ist, und die Datei sagt von
    /// sich aus nichts dazu. Wer den Sparkassen-Export in das C24-Konto lädt, bekommt
    /// lauter fremde Buchungen, und heraus kommen sie nur noch über die Datenbank.
    func test_falschesKontoWirdErkannt() {
        let p = BankCSVImporter.pruefeKonto(dateiKonto: "DE73460500010001234567",
                                            slotIban: "DE65500240242345678912")
        XCTAssertEqual(p, .anderesKonto(datei: "DE73460500010001234567",
                                        slot: "DE65500240242345678912"))
    }

    func test_passendesKonto() {
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "DE73460500010001234567",
                                                   slotIban: "DE73460500010001234567"), .passt)
        // Leerzeichen und Kleinschreibung dürfen nicht stören.
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "de73 4605 0001 0001 2345 67",
                                                   slotIban: "DE73460500010001234567"), .passt)
    }

    /// C24 schreibt statt der IBAN die blanke Kontonummer. Die steckt in der IBAN des
    /// Kontos, also zählt auch das Ende als Treffer.
    func test_blankeKontonummerZaehlt() {
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "2345678912",
                                                   slotIban: "DE65500240242345678912"), .passt)
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "2345678912",
                                                   slotIban: "DE73460500010001234567"),
                       .anderesKonto(datei: "2345678912", slot: "DE73460500010001234567"))
    }

    /// Nennt die Datei kein Konto oder der Slot keine IBAN, wird nicht geraten.
    func test_nichtPruefbar() {
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: nil,
                                                   slotIban: "DE73460500010001234567"), .nichtPruefbar)
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "DE73460500010001234567",
                                                   slotIban: ""), .nichtPruefbar)
    }

    /// Das Konto der Datei muss beim Lesen herausfallen, sonst gibt es nichts zu prüfen.
    func test_dateiKontoWirdGelesen() throws {
        let g = try BankCSVImporter.parse(text:
            kopfBunq + "\n\"2026-11-16\";\"2026-11-16\";\"-2,00\";"
            + "\"NL83BUNQ3456789123\";\"\";\"Y\";\"\"")
        XCTAssertEqual(g.dateiKonto, "NL83BUNQ3456789123")
    }

    /// In Meldungen steht die IBAN gekürzt — sie identifiziert ein Konto, und die
    /// Meldung landet im Zweifel in einer Support-Mail.
    func test_ibanWirdGekuerzt() {
        XCTAssertEqual(BankCSVImporter.gekuerzt("DE73460500010001234567"), "DE734605…4567")
        XCTAssertEqual(BankCSVImporter.gekuerzt("2345678912"), "2345678912", "kurz bleibt ganz")
    }
}
