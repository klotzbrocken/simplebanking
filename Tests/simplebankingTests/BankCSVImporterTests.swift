import XCTest
@testable import simplebanking

// MARK: - Die CSV-Exporte der Banken
//
// Jede Kopfzeile und jede Datenzeile hier ist aus einer echten Exportdatei abgeschrieben
// (19.11.2026), nur Namen und Kontonummern sind ersetzt. Erfundene Beispiele hätten den
// Zweck verfehlt: Die Formate unterscheiden sich an genau den Stellen, die man sich
// nicht ausdenkt — Trennzeichen, Kodierung, Datumsformat, Währungszeichen im Betrag,
// und dieselbe Information mal als Spalte, mal in einen Fließtext gequetscht.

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
        XCTAssertEqual(BankCSVImporter.betrag("-687,42"), -687.42)
        XCTAssertEqual(BankCSVImporter.betrag("1.234,56"), 1234.56, "Tausenderpunkt")
        XCTAssertEqual(BankCSVImporter.betrag("600,00 €"), 600.00, "C24 schreibt das Zeichen mit")
        XCTAssertEqual(BankCSVImporter.betrag("-79.95"), -79.95, "Punkt ohne Komma ist Dezimaltrenner")
        XCTAssertNil(BankCSVImporter.betrag(""))
    }

    func test_datumsformate() {
        XCTAssertEqual(BankCSVImporter.datum("18.11.26"), "2026-11-18", "Sparkasse")
        XCTAssertEqual(BankCSVImporter.datum("16.11.2026"), "2026-11-16", "C24 und Commerzbank")
        XCTAssertEqual(BankCSVImporter.datum("2018-10-02"), "2018-10-02", "bunq")
        XCTAssertNil(BankCSVImporter.datum("irgendwas"))
    }

    // MARK: MT940-Präfixe und Fließtext-Label

    func test_mt940Praefixe() {
        let block = "EREF+1054535303376MREF+4QB2224MX8KAUCRED+LU96ZZZ0000000000000000058"
            + "SVWZ+1054535303376/PP.6847.PP/. Samsung Electronics GmbH"
        XCTAssertEqual(BankCSVImporter.teil(block, "EREF+"), "1054535303376")
        XCTAssertEqual(BankCSVImporter.teil(block, "MREF+"), "4QB2224MX8KAU")
        XCTAssertEqual(BankCSVImporter.teil(block, "CRED+"), "LU96ZZZ0000000000000000058")
        XCTAssertEqual(BankCSVImporter.teil(block, "SVWZ+"),
                       "1054535303376/PP.6847.PP/. Samsung Electronics GmbH")
        XCTAssertNil(BankCSVImporter.teil(block, "ABWA+"))
    }

    /// Der Händler hinter dem Kartenabwickler, hier im MT940-Format.
    func test_abwaTraegtDenHaendler() {
        let block = "SVWZ+2026-11-17T11.26Debitk.1 2028-12 Zahl.System DebitMastercard"
            + "ABWA+CRV.Grossbaeckerei Sch/Burgermeeter Rijnderslaan554/Amsterdam/NL/1"
        XCTAssertEqual(BankCSVImporter.teil(block, "ABWA+"),
                       "CRV.Grossbaeckerei Sch/Burgermeeter Rijnderslaan554/Amsterdam/NL/1")
    }

    func test_labelImFliesstext() {
        let block = "BAUHAUS Berlin ELV50700371 16.11 11.00 End-to-End-Ref.: N50700371221181161126110011"
            + " Mandatsref: J9K8XTTF8SWMPVH6 Gläubiger-ID: NL48ZZZ342764500000 SEPA-BASISLASTSCHRIFT"
        XCTAssertEqual(BankCSVImporter.hinterLabel(block, "Mandatsref:"), "J9K8XTTF8SWMPVH6")
        XCTAssertEqual(BankCSVImporter.hinterLabel(block, "Gläubiger-ID:"), "NL48ZZZ342764500000")
        XCTAssertEqual(BankCSVImporter.hinterLabel(block, "End-to-End-Ref.:"), "N50700371221181161126110011")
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
            "\"DE83460500010001808336\";\"18.11.26\";\"19.11.26\";\"FOLGELASTSCHRIFT\";"
            + "\"Ihr Einkauf bei Samsung\";\"LU96ZZZ0000000000000000058\";\"4QB2224MX8KAU\";"
            + "\"1054535303376\";\"\";\"\";\"\";\"PayPal Europe S.a.r.l. et Cie S.C.A\";"
            + "\"LU89751000135104200E\";\"PPLXLUL2\";\"-4,99\";\"EUR\";\"Umsatz gebucht\";\"\"")
        XCTAssertEqual(tx.bookingDate, "2026-11-18")
        XCTAssertEqual(tx.valueDate, "2026-11-19")
        XCTAssertEqual(tx.amount?.amount, "-4,99")
        XCTAssertEqual(tx.additionalInformation, "FOLGELASTSCHRIFT")
        XCTAssertEqual(tx.mandateId, "4QB2224MX8KAU")
        XCTAssertEqual(tx.creditorId, "LU96ZZZ0000000000000000058")
        XCTAssertEqual(tx.endToEndId, "1054535303376")
        // Ausgabe: Die Gegenseite ist der Empfänger, wir sind der Zahler.
        XCTAssertEqual(tx.creditor?.iban, "LU89751000135104200E")
        XCTAssertEqual(tx.debtor?.iban, "DE83460500010001808336")
    }

    /// Dieselbe Buchung im anderen Sparkassen-Format: alles Strukturierte steckt im
    /// Verwendungszweck.
    func test_sparkasseMT940Zeile() throws {
        let tx = try eine(kopfSparkasseMT,
            "\"DE83460500010001808336\";\"18.11.26\";\"18.11.26\";\"KARTENZAHLUNG\";"
            + "\"SVWZ+2026-11-17T11.26Debitk.1 2028-12 Zahl.System DebitMastercard"
            + "ABWA+CRV.Grossbaeckerei Sch/Burgermeeter Rijnderslaan554/Amsterdam/NL/1\";"
            + "\"Landesbank Hessen-Thuringen\";\"DE97500500000959561150\";\"HELADEFFXXX\";"
            + "\"-7,84\";\"EUR\";\"Umsatz gebucht\"")
        XCTAssertEqual(tx.additionalInformation, "KARTENZAHLUNG")
        XCTAssertEqual(tx.remittanceInformation?.first,
                       "2026-11-17T11.26Debitk.1 2028-12 Zahl.System DebitMastercard")
        XCTAssertEqual(tx.creditor?.ultimate,
                       "CRV.Grossbaeckerei Sch/Burgermeeter Rijnderslaan554/Amsterdam/NL/1")
        XCTAssertEqual(tx.creditor?.name, "Landesbank Hessen-Thuringen")
    }

    func test_c24Zeile() throws {
        let tx = try eine(kopfC24,
            "SEPA-Lastschrift,03.11.2026,,\"-263,00 €\",WEG Blücherstr. 25 57072 Siegen,"
            + "DE93550104000386013601,AARBDE5WDOM,30053.001.009.02 Hausgeldeinzug 11/2026,,"
            + "7929453801,C24 Smartkonto,Weitere Ausgaben,Weitere Ausgaben,")
        XCTAssertEqual(tx.bookingDate, "2026-11-03")
        XCTAssertEqual(tx.amount?.amount, "-263,00")
        XCTAssertEqual(tx.additionalInformation, "SEPA-Lastschrift")
        XCTAssertEqual(tx.creditor?.iban, "DE93550104000386013601")
        XCTAssertEqual(tx.remittanceInformation?.first, "30053.001.009.02 Hausgeldeinzug 11/2026")
    }

    /// C24 führt den Zeitpunkt der Kartenzahlung in einer eigenen Spalte. Er gehört in
    /// den Zweck, sonst geht er beim Speichern verloren.
    func test_c24KarteneinsatzWandertInDenZweck() throws {
        let tx = try eine(kopfC24,
            "Kartenzahlung,03.07.2026,28.07.2026 10:03,\"-4,80 €\",Starbucks,,,,,"
            + "7929453801,C24 Smartkonto,Restaurant,Restaurant,")
        XCTAssertTrue(tx.remittanceInformation?.first?.contains("10:03") == true,
                      "Zeitstempel fehlt: \(tx.remittanceInformation ?? [])")
    }

    func test_bunqZeile() throws {
        let tx = try eine(kopfBunq,
            "\"2018-10-04\";\"2018-10-04\";\"-79,95\";\"NL20BUNQ2207070387\";\"\";"
            + "\"IHR HIT-MARKT\";\"IHR HIT-MARKT FREUDENBERG, DE\"")
        XCTAssertEqual(tx.bookingDate, "2018-10-04")
        XCTAssertEqual(tx.amount?.amount, "-79,95")
        XCTAssertEqual(tx.creditor?.fullName, "IHR HIT-MARKT")
        XCTAssertEqual(tx.debtor?.iban, "NL20BUNQ2207070387")
    }

    func test_commerzbankZeile() throws {
        let tx = try eine(kopfCoba,
            "18.11.2026;18.11.2026;Lastschrift;BAUHAUS Berlin ELV50700371 16.11 11.00 "
            + "End-to-End-Ref.: N507003712211811 Mandatsref: J9K8XTTF8SWMPVH6 "
            + "Gläubiger-ID: NL48ZZZ342764500000 SEPA-BASISLASTSCHRIFT erstmalig;"
            + "-68,15;EUR;DE28100400480385331400;;;BAUHAUS Berlin Kurfuerstendamm 129a;ELV50700371")
        XCTAssertEqual(tx.bookingDate, "2026-11-18")
        XCTAssertEqual(tx.amount?.amount, "-68,15")
        XCTAssertEqual(tx.additionalInformation, "Lastschrift")
        XCTAssertEqual(tx.mandateId, "J9K8XTTF8SWMPVH6")
        XCTAssertEqual(tx.creditorId, "NL48ZZZ342764500000")
        XCTAssertEqual(tx.creditor?.fullName, "BAUHAUS Berlin Kurfuerstendamm 129a")
    }

    /// Commerzbank mischt CRLF und CR in derselben Datei.
    func test_gemischteZeilenenden() throws {
        let gelesen = try BankCSVImporter.parse(text:
            kopfCoba + "\r\n18.11.2026;18.11.2026;Überweisung;x;794,02;EUR;DE28100400480385331400;;"
            + "Twins Company e.K.;;RNr. 55\r19.11.2026;19.11.2026;Überweisung;y;-10,00;EUR;"
            + "DE28100400480385331400;;;Jemand;Zweck\r\n")
        XCTAssertEqual(gelesen.transaktionen.count, 2)
    }

    /// Ein Eingang dreht die Seiten: Dann sind wir der Empfänger.
    func test_eingangDrehtDieSeiten() throws {
        let tx = try eine(kopfBunq,
            "\"2026-11-16\";\"2026-11-16\";\"600,00\";\"NL20BUNQ2207070387\";"
            + "\"DE83460500010001808336\";\"Maik Klotz\";\"Ausgleich\"")
        XCTAssertEqual(tx.creditor?.iban, "NL20BUNQ2207070387", "wir bekommen das Geld")
        XCTAssertEqual(tx.debtor?.iban, "DE83460500010001808336", "die Gegenseite zahlt")
    }

    /// Eine kaputte Zeile darf die Datei nicht wegwerfen.
    func test_unlesbareZeileWirdUebersprungen() throws {
        let gelesen = try BankCSVImporter.parse(text:
            kopfBunq
            + "\n\"kein Datum\";\"\";\"-1,00\";\"NL20BUNQ2207070387\";\"\";\"X\";\"\""
            + "\n\"2026-11-16\";\"2026-11-16\";\"-2,00\";\"NL20BUNQ2207070387\";\"\";\"Y\";\"\"")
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
    /// 3.686 fremde Buchungen, und heraus kommen sie nur noch über die Datenbank.
    func test_falschesKontoWirdErkannt() {
        let p = BankCSVImporter.pruefeKonto(dateiKonto: "DE83460500010001808336",
                                            slotIban: "DE08500240247929453801")
        XCTAssertEqual(p, .anderesKonto(datei: "DE83460500010001808336",
                                        slot: "DE08500240247929453801"))
    }

    func test_passendesKonto() {
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "DE83460500010001808336",
                                                   slotIban: "DE83460500010001808336"), .passt)
        // Leerzeichen und Kleinschreibung dürfen nicht stören.
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "de83 4605 0001 0001 8083 36",
                                                   slotIban: "DE83460500010001808336"), .passt)
    }

    /// C24 schreibt statt der IBAN die blanke Kontonummer. Die steckt in der IBAN des
    /// Kontos, also zählt auch das Ende als Treffer.
    func test_blankeKontonummerZaehlt() {
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "7929453801",
                                                   slotIban: "DE08500240247929453801"), .passt)
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "7929453801",
                                                   slotIban: "DE83460500010001808336"),
                       .anderesKonto(datei: "7929453801", slot: "DE83460500010001808336"))
    }

    /// Nennt die Datei kein Konto oder der Slot keine IBAN, wird nicht geraten.
    func test_nichtPruefbar() {
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: nil,
                                                   slotIban: "DE83460500010001808336"), .nichtPruefbar)
        XCTAssertEqual(BankCSVImporter.pruefeKonto(dateiKonto: "DE83460500010001808336",
                                                   slotIban: ""), .nichtPruefbar)
    }

    /// Das Konto der Datei muss beim Lesen herausfallen, sonst gibt es nichts zu prüfen.
    func test_dateiKontoWirdGelesen() throws {
        let g = try BankCSVImporter.parse(text:
            kopfBunq + "\n\"2026-11-16\";\"2026-11-16\";\"-2,00\";"
            + "\"NL20BUNQ2207070387\";\"\";\"Y\";\"\"")
        XCTAssertEqual(g.dateiKonto, "NL20BUNQ2207070387")
    }

    /// In Meldungen steht die IBAN gekürzt — sie identifiziert ein Konto, und die
    /// Meldung landet im Zweifel in einer Support-Mail.
    func test_ibanWirdGekuerzt() {
        XCTAssertEqual(BankCSVImporter.gekuerzt("DE83460500010001808336"), "DE834605…8336")
        XCTAssertEqual(BankCSVImporter.gekuerzt("7929453801"), "7929453801", "kurz bleibt ganz")
    }
}
