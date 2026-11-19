import XCTest
@testable import simplebanking

// MARK: - Drei Lücken, gefunden an echten Daten (19.11.2026)
//
// Grundlage: 2 Jahre Sparkassen-Export (3.686 Buchungen), 29 Monate C24 (237) und der
// YAXI-Cache derselben Konten. Alle Fälle hier sind abgeschriebene Zeilen, keine
// erfundenen.
//
// 1. **Der Händler hinter dem Kartenabwickler.** Über YAXI heißt der Empfänger
//    „Landesbank Hessen-Thüringen", im Export steht der Laden. Das Feld dafür heißt im
//    SDK `Party.ultimate` und wurde beim Mapping verworfen. Betroffen: 1.322 von 3.686
//    Buchungen, also jede dritte.
// 2. **Zwei Kategorien ohne Regel.** „Gesundheit" und „Gastronomie" gibt es seit 2.1.0,
//    aber `categoryOrder` kannte sie nicht. In 2.293 kategorisierten Buchungen kamen sie
//    deshalb **nie** vor: Die Apotheke lief unter „Essen & Alltag".
// 3. **Kreditraten.** 687,42 EUR monatlich, sechs Belege, von uns jedes Mal
//    „Sonstiges", von C24 korrekt als Kreditrate geführt.
//
// Die beiden Fallen am Ende sind der Grund, warum hier kein Schlüsselwort „rate" steht.

final class HaendlerUndKategorienAusDatenTests: XCTestCase {

    // MARK: - 1. ultimateCreditor

    private func partei(_ name: String, ultimate: String? = nil) -> TransactionsResponse.Party {
        TransactionsResponse.Party(name: name, fullName: name, iban: nil, bic: nil, ultimate: ultimate)
    }

    private func buchung(empfaenger: TransactionsResponse.Party,
                         zweck: String,
                         betrag: String = "-7,84",
                         buchungstext: String? = "KARTENZAHLUNG") -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: "2026-11-18", valueDate: "2026-11-18", status: "booked",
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
            empfaenger: partei("Landesbank Hessen-Thuringen", ultimate: "Grossbaeckerei Sch"),
            zweck: "2026-11-11T17:54      Debitk.1 2028-12 Zahl.System DebitMastercard")
        let aufloesung = MerchantResolver.resolve(transaction: tx)
        XCTAssertEqual(aufloesung.source, "ultimate_creditor")
        XCTAssertTrue(aufloesung.effectiveMerchant.localizedCaseInsensitiveContains("grossbaeckerei"),
                      "statt des Laden-Namens kam: \(aufloesung.effectiveMerchant)")
    }

    /// Ohne das Feld bleibt es beim bisherigen Verhalten. Sonst wäre der Rückfall weg.
    func test_ohneUltimateBleibtDerRueckfall() {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen"),
            zweck: "2026-11-11T17:54      Debitk.1 2028-12 Zahl.System DebitMastercard")
        XCTAssertEqual(MerchantResolver.resolve(transaction: tx).source, "card_processor_intermediary")
    }

    /// Die Textparser laufen seit Jahren verlässlich und bleiben vorn: `ultimate` ist
    /// neu und bei manchen Banken leer oder grob.
    func test_paypalZweckGewinntGegenUltimate() {
        let tx = buchung(
            empfaenger: partei("PayPal Europe S.a.r.l. et Cie S.C.A", ultimate: "PayPal"),
            zweck: "1054535303376/PP.6847.PP/. Samsung Electronics GmbH, "
                + "Ihr Einkauf bei Samsung Electronics GmbH",
            betrag: "-4,99", buchungstext: "FOLGELASTSCHRIFT")
        XCTAssertEqual(MerchantResolver.resolve(transaction: tx).source, "paypal_purpose")
    }

    /// Manche Banken wiederholen im `ultimate` den Abwickler. Das ist keine Auskunft,
    /// und „Adyen" als Händler wäre schlechter als der ehrliche Rückfall.
    func test_ultimateDasNurDenAbwicklerWiederholt() {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen", ultimate: "Adyen N.V."),
            zweck: "2026-11-11T17:54      Debitk.1 2028-12 Zahl.System DebitMastercard")
        XCTAssertEqual(MerchantResolver.resolve(transaction: tx).source, "card_processor_intermediary")
    }

    /// Der Rohwert trägt den Acquirer-Marker und dessen Anschrift in Amsterdam. Beides
    /// gehört nicht in die Umsatzliste. Alle drei Formen sind aus dem 2-Jahres-Export.
    func test_kartenHaendlerNameSchaeltDenLadenHeraus() {
        XCTAssertEqual(MerchantResolver.kartenHaendlerName(
            "CRV.Grossbaeckerei Sch/Burgermeeter Rijnderslaan 554/Amsterdam/NL/1"),
            "Grossbaeckerei Sch")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName(
            "TIERARZTPRAXIS DR. ULRIKE//SIEGEN/DE"), "TIERARZTPRAXIS DR. ULRIKE")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName(
            "DB Fernverkehr AG/Europa-Allee 78-84/Frankfurt/DE/0"), "DB Fernverkehr AG")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Fressnapf"), "Fressnapf")
    }

    /// Nur `CRV.` fliegt raus. Bei `LIME.` und `BOLT.` ist das Präfix die Marke und der
    /// Rest die Fahrt; generisches Abschneiden machte daraus „FAHRT JPLK".
    func test_markenPraefixeBleibenStehen() {
        XCTAssertEqual(MerchantResolver.kartenHaendlerName(
            "LIME.FAHRT JPLK/Vulkanstrae 13, Tor 4S/BERLIN/DE/0"), "LIME.FAHRT JPLK")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Dr. Meier/Hauptstr. 1/Siegen/DE"),
                       "Dr. Meier")
    }

    /// Die Terminalnummer der Girocard spaltet denselben Laden in zwei Händler:
    /// „Baeckerei Hesse KG" sieben Mal und „Baeckerei Hesse KG 9109 Gir 79997054" ein
    /// Mal. Zwei Zeilen in der Liste, zwei Gruppen in der Auswertung.
    func test_terminalnummerFaelltWeg() {
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Baeckerei Hesse KG 9109 Gir 79997054"),
                       "Baeckerei Hesse KG")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Hbb Bistro Dortmund Gir 79507062"),
                       "Hbb Bistro Dortmund")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Mustafa Can S Gemuese Kebap Gir 79507377"),
                       "Mustafa Can S Gemuese Kebap")
    }

    /// Ohne folgende Ziffern bleibt „Gir" ein Namensbestandteil, und ein Name, der nur
    /// aus der Nummer bestünde, wird nicht zu nichts gekürzt.
    func test_girOhneZiffernBleibtStehen() {
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Gir Bistro Hamburg"), "Gir Bistro Hamburg")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Cafe Gir"), "Cafe Gir")
        XCTAssertEqual(MerchantResolver.kartenHaendlerName("Gir 79997054"), "Gir 79997054")
    }

    /// Der gemeldete Fall vom 19.11.2026: Im Fenster stand der ganze Rohwert.
    func test_ultimateLandetGeschaeltInDerListe() {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen",
                               ultimate: "CRV.Hennche s Stadtmet/Burgermeeter Rijnderslaan 554/Amsterdam/NL/1"),
            zweck: "2026-11-17T11:24      Debitk.1 2028-12 Zahl.System DebitMastercard",
            betrag: "-5,67")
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
            zweck: "2026-11-11T17:54      Debitk.1 2028-12 Zahl.System DebitMastercard")
        XCTAssertEqual(MerchantResolver.resolve(transaction: tx).source, "card_processor_intermediary")
    }

    /// `ultimate` muss die Fahrt durch `raw_json` überleben, sonst ist es beim nächsten
    /// Lesen aus der Datenbank wieder weg.
    func test_ultimateUeberstehtDieSpeicherform() throws {
        let tx = buchung(
            empfaenger: partei("Landesbank Hessen-Thuringen", ultimate: "Baeckerei Hesse KG"),
            zweck: "2026-11-17T06:47      Debitk.1 2028-12 Zahl.System DebitMastercard")
        let satz = try TransactionRecord(transaction: tx, updatedAt: "2026-11-19T00:00:00Z")
        let zurueck = try XCTUnwrap(satz.toTransaction())
        XCTAssertEqual(zurueck.creditor?.ultimate, "Baeckerei Hesse KG")
    }

    // MARK: - 2. Gesundheit und Gastronomie

    private func kategorie(_ empfaenger: String,
                           zweck: String,
                           betrag: Double = -20.98,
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
        XCTAssertEqual(kategorie("ENGEL APOTHEKE", zweck: "ENGEL APOTHEKE SIEGEN"), .gesundheit)
        XCTAssertEqual(kategorie("Apotheke am Markt", zweck: "Kartenzahlung Apotheke am Markt",
                                 buchungstext: "KARTENZAHLUNG"), .gesundheit)
        XCTAssertEqual(kategorie("Shop-Apotheke", zweck: "Bestellung 4711"), .gesundheit)
    }

    func test_arztUndKlinikSindGesundheit() {
        XCTAssertEqual(kategorie("Zahnarztpraxis Mueller", zweck: "Rechnung 2026-114"), .gesundheit)
        XCTAssertEqual(kategorie("Klinikum Siegen", zweck: "Rechnung Aufenthalt"), .gesundheit)
    }

    /// Der Tierarzt bleibt, wo er war. Es gibt keine eingebaute Kategorie für Haustiere
    /// (C24 hat eine), und ihn nach „Gesundheit" zu schieben wäre eine andere
    /// Entscheidung als die hier gemeinte. 20 Buchungen in zwei Jahren.
    func test_tierarztBleibtWoErWar() {
        XCTAssertEqual(kategorie("TIERARZTPRAXIS DR. ULRIKE", zweck: "TIERARZTPRAXIS DR. ULRIKE SIEGEN",
                                 betrag: -73.64), .essenAlltag)
    }

    /// Restaurant und Café gehören nicht in denselben Topf wie der Supermarkt.
    func test_gastronomieIstEigeneKategorie() {
        XCTAssertEqual(kategorie("Starbucks", zweck: "Kartenzahlung Starbucks", betrag: -4.80,
                                 buchungstext: "KARTENZAHLUNG"), .gastronomie)
        XCTAssertEqual(kategorie("India Express", zweck: "India Express Siegen", betrag: -33.00), .gastronomie)
        XCTAssertEqual(kategorie("Pizzeria Da Vinci", zweck: "Pizzeria Da Vinci"), .gastronomie)
    }

    /// Bäcker, Metzger und Supermarkt bleiben Alltag. Die Trennung soll den Einkauf
    /// nicht zerreißen, nur das Essengehen herausziehen.
    func test_einkaufBleibtEssenUndAlltag() {
        XCTAssertEqual(kategorie("Baeckerei Hesse KG", zweck: "Baeckerei Hesse KG", betrag: -6.47), .essenAlltag)
        XCTAssertEqual(kategorie("Rewe Supermarkt", zweck: "REWE SAGT DANKE", betrag: -15.21), .essenAlltag)
        XCTAssertEqual(kategorie("Hennches Stadtmetzgerei", zweck: "Metzgerei Hennche", betrag: -5.67), .essenAlltag)
    }

    /// Der Rückfall „kartenzahlung" in `essen_alltag` bleibt bewusst stehen: Solange
    /// der Händler unbekannt ist, ist „Essen & Alltag" die wahrscheinlichste Antwort.
    /// Er darf aber nur greifen, wenn sonst nichts greift.
    func test_unbekannteKartenzahlungBehaeltDenRueckfall() {
        XCTAssertEqual(kategorie("Landesbank Hessen-Thuringen",
                                 zweck: "2026-11-11T17:54 Debitk.1 2028-12 Zahl.System DebitMastercard",
                                 betrag: -1.89,
                                 buchungstext: "KARTENZAHLUNG",
                                 merchant: "Kartenzahlung (Intermediaer)"), .essenAlltag)
    }

    /// Kino und Parkhaus, beide aus der Liste vom 19.11.2026. „Freizeit" war die dritte
    /// Kategorie ohne Regel; beim Parken verbietet sich das Wort „park" allein
    /// (Park Hotel, Europa-Park), deshalb stehen die Betreiber als Marken drin.
    func test_kinoUndParkhaus() {
        XCTAssertEqual(kategorie("CineStar Siegen Si", zweck: "CineStar Siegen", betrag: -36.21,
                                 buchungstext: "KARTENZAHLUNG"), .freizeit)
        XCTAssertEqual(kategorie("Q Park Operations Germ", zweck: "Q-Park Siegen", betrag: -15.20,
                                 buchungstext: "DIG. KARTE (APPLE PAY)"), .mobilitaet)
        XCTAssertEqual(kategorie("PARKSTER GER", zweck: "Parken Muenchen", betrag: -15.50), .mobilitaet)
    }

    /// „Park" als ganzes Wort darf nicht zünden.
    func test_parkHotelIstKeineMobilitaet() {
        XCTAssertNotEqual(kategorie("Park Hotel Siegen", zweck: "Uebernachtung", betrag: -89.00),
                          .mobilitaet)
    }

    // MARK: - 3. Kreditraten

    func test_darlehenUndAnnuitaetSindWohnenKredit() {
        XCTAssertEqual(kategorie("Sparkasse Siegen",
                                 zweck: "Rechnung Darl-Leist. 641886767 01.08.2026- 30.08.20 Saldo: 141.005,25",
                                 betrag: -687.42), .wohnenKredit)
        XCTAssertEqual(kategorie("SPARKASSE SIEGEN", zweck: "Darlehenskonto 641886767",
                                 betrag: -687.42, buchungstext: "EINZUG RATE/ANNUITAET"), .wohnenKredit)
        XCTAssertEqual(kategorie("Openbank", zweck: "FINANZIERUNGSNR.9910567023 BLZ.31010833",
                                 betrag: -269.57), .wohnenKredit)
        XCTAssertEqual(kategorie("Consors Finanz",
                                 zweck: "45681752209100260215 1 - Ihre Rate fuer Monat 01.2026 - Consors Finanz",
                                 betrag: -31.50), .wohnenKredit)
    }

    // MARK: - Die zwei Fallen, die „rate" als Schlüsselwort verbieten

    /// Ein Sparplan ist kein Kredit. „Sparrate" enthält „rate".
    func test_sparrateIstKeineKreditrate() {
        XCTAssertNotEqual(kategorie("Maik Klotz",
                                    zweck: "Sparrate quirion AG - Kontonummer 3 167951620",
                                    betrag: -25.00), .wohnenKredit)
    }

    /// „Hörgeräte" wird zu „horgerate" gefaltet und enthält damit ebenfalls „rate".
    func test_hoergeraeteSchutzIstKeineKreditrate() {
        XCTAssertNotEqual(kategorie("Alteos GmbH",
                                    zweck: "HorgerateSchutz/39RPMD/R0286750-2026/11/2026",
                                    betrag: -10.20), .wohnenKredit)
    }
}
