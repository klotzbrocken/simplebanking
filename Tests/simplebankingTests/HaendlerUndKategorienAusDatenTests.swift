import XCTest
@testable import simplebanking

// MARK: - Drei Lücken (19.11.2026)
//
// Alle Zeilen hier sind erfunden. Nachgebaut ist nur der Aufbau, den die Banken liefern.
//
// 1. **Der Händler hinter dem Kartenabwickler.** Über YAXI heißt der Empfänger
//    „Landesbank Hessen-Thüringen", im Export steht der Laden. Das Feld dafür heißt im
//    SDK `Party.ultimate` und wurde beim Mapping verworfen.
// 2. **Zwei Kategorien ohne Regel.** „Gesundheit" und „Gastronomie" gibt es seit 2.1.0,
//    aber `categoryOrder` kannte sie nicht. Sie kamen deshalb **nie** vor: Die Apotheke
//    lief unter „Essen & Alltag".
// 3. **Kreditraten.** Eine monatliche Rate landete jedes Mal unter „Sonstiges".
//
// Die beiden Fallen am Ende sind der Grund, warum hier kein Schlüsselwort „rate" steht.

final class HaendlerUndKategorienAusDatenTests: XCTestCase {

    // MARK: - 1. ultimateCreditor

    private func partei(_ name: String, ultimate: String? = nil) -> TransactionsResponse.Party {
        TransactionsResponse.Party(name: name, fullName: name, iban: nil, bic: nil, ultimate: ultimate)
    }

    private func buchung(empfaenger: TransactionsResponse.Party,
                         zweck: String,
                         betrag: String = "-12,34",
                         buchungstext: String? = "KARTENZAHLUNG") -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: "2026-01-05", valueDate: "2026-01-05", status: "booked",
            endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: betrag),
            creditor: empfaenger, debtor: nil,
            remittanceInformation: [zweck],
            additionalInformation: buchungstext,
            purposeCode: nil
        )
    }

    /// Der gemeldete Fall: Ohne `ultimate` trägt die Buchung den Namen des Abwicklers.
    func test_ultimateSchlaegtDenKartenabwickler() {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen", ultimate: "Musterbaeckerei Sch"),
            zweck: "2026-01-05T10:00      Debitk.1 2030-01 Zahl.System DebitMastercard")
        let aufloesung = MerchantResolver.resolve(transaction: tx)
        XCTAssertEqual(aufloesung.source, "ultimate_creditor")
        XCTAssertTrue(aufloesung.effectiveMerchant.localizedCaseInsensitiveContains("musterbaeckerei"),
                      "statt des Laden-Namens kam: \(aufloesung.effectiveMerchant)")
    }

    /// Ohne das Feld bleibt es beim bisherigen Verhalten. Sonst wäre der Rückfall weg.
    func test_ohneUltimateBleibtDerRueckfall() {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen"),
            zweck: "2026-01-05T10:00      Debitk.1 2030-01 Zahl.System DebitMastercard")
        XCTAssertEqual(MerchantResolver.resolve(transaction: tx).source, "card_processor_intermediary")
    }

    /// Die Textparser laufen seit Jahren verlässlich und bleiben vorn: `ultimate` ist
    /// neu und bei manchen Banken leer oder grob.
    func test_paypalZweckGewinntGegenUltimate() {
        let tx = buchung(
            empfaenger: partei("PayPal Europe S.a.r.l. et Cie S.C.A", ultimate: "PayPal"),
            zweck: "2345678912345/PP.1234.PP/. Musterladen GmbH, "
                + "Ihr Einkauf bei Musterladen GmbH",
            betrag: "-12,34", buchungstext: "FOLGELASTSCHRIFT")
        XCTAssertEqual(MerchantResolver.resolve(transaction: tx).source, "paypal_purpose")
    }

    /// Manche Banken wiederholen im `ultimate` den Abwickler. Das ist keine Auskunft,
    /// und „Adyen" als Händler wäre schlechter als der ehrliche Rückfall.
    func test_ultimateDasNurDenAbwicklerWiederholt() {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen", ultimate: "Adyen N.V."),
            zweck: "2026-01-05T10:00      Debitk.1 2030-01 Zahl.System DebitMastercard")
        XCTAssertEqual(MerchantResolver.resolve(transaction: tx).source, "card_processor_intermediary")
    }

    /// Der Rohwert trägt den Acquirer-Marker und dessen Anschrift in Amsterdam. Beides
    /// gehört nicht in die Umsatzliste. Drei Formen kommen vor.
    func test_kartenHaendlerNameSchaeltDenLadenHeraus() {
        XCTAssertEqual(MerchantResolver.kartenHaendlerName(
            "CRV.Musterbaeckerei Sch/Beispielstraat 1/Musterdam/NL/1"),
            "Musterbaeckerei Sch")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName(
            "TIERARZTPRAXIS DR. MUSTER//MUSTERSTADT/DE"), "TIERARZTPRAXIS DR. MUSTER")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName(
            "Musterbahn AG/Musterallee 1-3/Musterstadt/DE/0"), "Musterbahn AG")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Musterfutter"), "Musterfutter")
    }

    /// Nur `CRV.` fliegt raus. Bei `LIME.` und `BOLT.` ist das Präfix die Marke und der
    /// Rest die Fahrt; generisches Abschneiden machte daraus „FAHRT ABCD".
    func test_markenPraefixeBleibenStehen() {
        XCTAssertEqual(MerchantResolver.kartenHaendlerName(
            "LIME.FAHRT ABCD/Musterstrae 1, Tor 1/MUSTERSTADT/DE/0"), "LIME.FAHRT ABCD")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Dr. Meier/Hauptstr. 1/Musterstadt/DE"),
                       "Dr. Meier")
    }

    /// Die Terminalnummer der Girocard spaltet denselben Laden in zwei Händler: Mal heißt
    /// er „Baeckerei Muster KG", mal „Baeckerei Muster KG 1234 Gir 12345678". Zwei Zeilen
    /// in der Liste, zwei Gruppen in der Auswertung.
    func test_terminalnummerFaelltWeg() {
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Baeckerei Muster KG 1234 Gir 12345678"),
                       "Baeckerei Muster KG")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Abc Bistro Musterstadt Gir 12345678"),
                       "Abc Bistro Musterstadt")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Muster S Gemuese Kebap Gir 12345678"),
                       "Muster S Gemuese Kebap")
    }

    /// Ohne folgende Ziffern bleibt „Gir" ein Namensbestandteil, und ein Name, der nur
    /// aus der Nummer bestünde, wird nicht zu nichts gekürzt.
    func test_girOhneZiffernBleibtStehen() {
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Gir Bistro Hamburg"), "Gir Bistro Hamburg")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Cafe Gir"), "Cafe Gir")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Gir 12345678"), "Gir 12345678")
    }

    /// Der gemeldete Fall vom 19.11.2026: Im Fenster stand der ganze Rohwert.
    func test_ultimateLandetGeschaeltInDerListe() {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen",
                               ultimate: "CRV.Beispiel s Stadtmet/Beispielstraat 1/Musterdam/NL/1"),
            zweck: "2026-01-05T10:00      Debitk.1 2030-01 Zahl.System DebitMastercard",
            betrag: "-12,34")
        let aufloesung = MerchantResolver.resolve(transaction: tx)
        XCTAssertEqual(aufloesung.source, "ultimate_creditor")
        XCTAssertFalse(aufloesung.effectiveMerchant.contains("/"),
                       "die Acquirer-Anschrift steht noch drin: \(aufloesung.effectiveMerchant)")
        XCTAssertFalse(aufloesung.effectiveMerchant.uppercased().hasPrefix("CRV."),
                       "der Marker steht noch davor: \(aufloesung.effectiveMerchant)")
    }

    func test_leeresUltimateWirdIgnoriert() {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen", ultimate: "   "),
            zweck: "2026-01-05T10:00      Debitk.1 2030-01 Zahl.System DebitMastercard")
        XCTAssertEqual(MerchantResolver.resolve(transaction: tx).source, "card_processor_intermediary")
    }

    /// `ultimate` muss die Fahrt durch `raw_json` überleben, sonst ist es beim nächsten
    /// Lesen aus der Datenbank wieder weg.
    func test_ultimateUeberstehtDieSpeicherform() throws {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen", ultimate: "Baeckerei Muster KG"),
            zweck: "2026-01-05T10:00      Debitk.1 2030-01 Zahl.System DebitMastercard")
        let satz = try TransactionRecord(transaction: tx, updatedAt: "2026-11-19T00:00:00Z")
        let zurueck = try XCTUnwrap(satz.toTransaction())
        XCTAssertEqual(zurueck.creditor?.ultimate, "Baeckerei Muster KG")
    }

    // MARK: - 2. Gesundheit und Gastronomie

    private func kategorie(_ empfaenger: String,
                           zweck: String,
                           betrag: Double = -12.34,
                           buchungstext: String? = nil,
                           merchant: String? = nil) -> TransactionCategory {
        TransactionCategorizer.category(
            txID: "test-\(UUID().uuidString)",
            slotId: "test-slot",
            amount: betrag,
            empfaenger: empfaenger,
            absender: nil,
            verwendungszweck: zweck,
            additionalInformation: buchungstext,
            effectiveMerchant: merchant ?? empfaenger
        )
    }

    /// Die Apotheke lief unter „Essen & Alltag", obwohl es „Gesundheit" gibt.
    func test_apothekeIstGesundheitUndNichtEssen() {
        XCTAssertEqual(kategorie("MUSTER APOTHEKE", zweck: "MUSTER APOTHEKE MUSTERSTADT"), .gesundheit)
        XCTAssertEqual(kategorie("Apotheke am Markt", zweck: "Kartenzahlung Apotheke am Markt",
                                 buchungstext: "KARTENZAHLUNG"), .gesundheit)
        XCTAssertEqual(kategorie("Shop-Apotheke", zweck: "Bestellung 1234"), .gesundheit)
    }

    func test_arztUndKlinikSindGesundheit() {
        XCTAssertEqual(kategorie("Zahnarztpraxis Muster", zweck: "Rechnung 2026-001"), .gesundheit)
        XCTAssertEqual(kategorie("Klinikum Musterstadt", zweck: "Rechnung Aufenthalt"), .gesundheit)
    }

    /// Der Tierarzt bleibt, wo er war. Es gibt keine eingebaute Kategorie für Haustiere
    /// (C24 hat eine), und ihn nach „Gesundheit" zu schieben wäre eine andere
    /// Entscheidung als die hier gemeinte.
    func test_tierarztBleibtWoErWar() {
        XCTAssertEqual(kategorie("TIERARZTPRAXIS DR. MUSTER", zweck: "TIERARZTPRAXIS DR. MUSTER MUSTERSTADT",
                                 betrag: -50.00), .essenAlltag)
    }

    /// Restaurant und Café gehören nicht in denselben Topf wie der Supermarkt.
    func test_gastronomieIstEigeneKategorie() {
        XCTAssertEqual(kategorie("Starbucks", zweck: "Kartenzahlung Starbucks", betrag: -12.34,
                                 buchungstext: "KARTENZAHLUNG"), .gastronomie)
        XCTAssertEqual(kategorie("Restaurant Muster", zweck: "Restaurant Muster Musterstadt", betrag: -30.00), .gastronomie)
        XCTAssertEqual(kategorie("Pizzeria Muster", zweck: "Pizzeria Muster"), .gastronomie)
    }

    /// Bäcker, Metzger und Supermarkt bleiben Alltag. Die Trennung soll den Einkauf
    /// nicht zerreißen, nur das Essengehen herausziehen.
    func test_einkaufBleibtEssenUndAlltag() {
        XCTAssertEqual(kategorie("Baeckerei Muster KG", zweck: "Baeckerei Muster KG"), .essenAlltag)
        XCTAssertEqual(kategorie("Rewe Supermarkt", zweck: "REWE SAGT DANKE"), .essenAlltag)
        XCTAssertEqual(kategorie("Beispiels Stadtmetzgerei", zweck: "Metzgerei Beispiel"), .essenAlltag)
    }

    /// Der Rückfall „kartenzahlung" in `essen_alltag` bleibt bewusst stehen: Solange
    /// der Händler unbekannt ist, ist „Essen & Alltag" die wahrscheinlichste Antwort.
    /// Er darf aber nur greifen, wenn sonst nichts greift.
    func test_unbekannteKartenzahlungBehaeltDenRueckfall() {
        XCTAssertEqual(kategorie("Landesbank Hessen-Thuringen",
                                 zweck: "2026-01-05T10:00 Debitk.1 2030-01 Zahl.System DebitMastercard",
                                 buchungstext: "KARTENZAHLUNG",
                                 merchant: "Kartenzahlung (Intermediaer)"), .essenAlltag)
    }

    /// Kino und Parkhaus. „Freizeit" war die dritte
    /// Kategorie ohne Regel; beim Parken verbietet sich das Wort „park" allein
    /// (Park Hotel, Europa-Park), deshalb stehen die Betreiber als Marken drin.
    func test_kinoUndParkhaus() {
        XCTAssertEqual(kategorie("CineStar Musterstadt Mu", zweck: "CineStar Musterstadt", betrag: -30.00,
                                 buchungstext: "KARTENZAHLUNG"), .freizeit)
        XCTAssertEqual(kategorie("Q Park Operations Germ", zweck: "Q-Park Musterstadt", betrag: -12.00,
                                 buchungstext: "DIG. KARTE (APPLE PAY)"), .mobilitaet)
        XCTAssertEqual(kategorie("PARKSTER GER", zweck: "Parken Musterstadt", betrag: -12.00), .mobilitaet)
    }

    /// „Park" als ganzes Wort darf nicht zünden.
    func test_parkHotelIstKeineMobilitaet() {
        XCTAssertNotEqual(kategorie("Park Hotel Musterstadt", zweck: "Uebernachtung", betrag: -100.00),
                          .mobilitaet)
    }

    // MARK: - 3. Kreditraten

    func test_darlehenUndAnnuitaetSindWohnenKredit() {
        XCTAssertEqual(kategorie("Musterkasse",
                                 zweck: "Rechnung Darl-Leist. 765432198 01.01.2026- 30.01.20 Saldo: 12.345,67",
                                 betrag: -400.00), .wohnenKredit)
        XCTAssertEqual(kategorie("MUSTERKASSE", zweck: "Darlehenskonto 765432198",
                                 betrag: -400.00, buchungstext: "EINZUG RATE/ANNUITAET"), .wohnenKredit)
        XCTAssertEqual(kategorie("Beispielbank", zweck: "FINANZIERUNGSNR.5432198765 BLZ.12345678",
                                 betrag: -200.00), .wohnenKredit)
        XCTAssertEqual(kategorie("Consors Finanz",
                                 zweck: "91234567891234567891 1 - Ihre Rate fuer Monat 01.2030 - Musterfinanz",
                                 betrag: -30.00), .wohnenKredit)
    }

    // MARK: - Die zwei Fallen, die „rate" als Schlüsselwort verbieten

    /// Ein Sparplan ist kein Kredit. „Sparrate" enthält „rate".
    func test_sparrateIstKeineKreditrate() {
        XCTAssertNotEqual(kategorie("Karl Mustermann",
                                    zweck: "Sparrate Musterdepot AG - Kontonummer 1 987654321",
                                    betrag: -30.00), .wohnenKredit)
    }

    /// „Hörgeräte" wird zu „horgerate" gefaltet und enthält damit ebenfalls „rate".
    func test_hoergeraeteSchutzIstKeineKreditrate() {
        XCTAssertNotEqual(kategorie("Musterschutz GmbH",
                                    zweck: "HorgerateSchutz/12ABCD/R1234567-2026/01/2026",
                                    betrag: -12.34), .wohnenKredit)
    }
}
