import XCTest
@testable import simplebanking

// MARK: - Der easybank-Fall
//
// Gemeldet am 01.08.2026: In JEDER Ausgabenzeile stand der Name des Kontoinhabers statt
// des Händlers.
//
// Ursache: easybank füllt bei Kartenzahlungen die Gegenseite mit dem Kontoinhaber UND der
// eigenen IBAN. Der Händler steht im Verwendungszweck:
//
//     Bezahlung Karte  MC/000012345|MUSTERMARKT 1234 D001 05.01. 10:00|MUSTERMARKT 123\\MUSTERSTADT\
//
// Der Resolver kannte das Vorzeichen der Buchung nicht und fiel deshalb auf den
// Debtor zurück — bei einer Ausgabe sind das wir selbst.
//
// Alles hier ist erfunden: Läden, Orte, Zeiten, Nummern, Namen und IBANs. Nachgebaut ist
// nur der Aufbau der Zeile.

final class EasybankKartenzahlungTests: XCTestCase {

    private let eigenerName = "Karl Mustermann"
    private let eigeneIban  = "AT381420012345678912"

    override func tearDown() async throws {
        OwnPartyRegistry.leeren()
        try await super.tearDown()
    }

    /// Baut eine Kartenzahlung so, wie easybank sie liefert: kein Creditor, Debtor =
    /// Kontoinhaber mit der eigenen IBAN.
    private func kartenzahlung(_ zweck: String, betrag: String = "-12,34") -> MerchantResolution {
        MerchantResolver.resolve(
            txID: nil,
            slotId: "test-slot",
            empfaenger: nil,
            absender: eigenerName,
            verwendungszweck: zweck,
            additionalInformation: nil,
            endToEndId: nil,
            direction: .from(amount: betrag),
            empfaengerIban: nil,
            absenderIban: eigeneIban
        )
    }

    /// Eine Zeile in der Schreibweise der Bank, ohne die Trenner der Bankseite. Karte und
    /// Uhrzeit sind immer dieselben.
    private func zeile(_ kasse: String, _ laden: String) -> String {
        "Bezahlung Karte MC/000012345\(kasse) 05.01. 10:00\(laden)"
    }

    // MARK: Der gemeldete Fall

    func test_kartenzahlung_zeigtNichtMehrDenKontoinhaber() {
        let ergebnis = kartenzahlung(zeile("MUSTERMARKT 1234 D001", "MUSTERMARKT 123\\\\MUSTERSTADT\\"))
        XCTAssertFalse(ergebnis.effectiveMerchant.localizedCaseInsensitiveContains("Mustermann"),
                       "der Kontoinhaber steht wieder in der Zeile")
        XCTAssertTrue(ergebnis.effectiveMerchant.localizedCaseInsensitiveContains("MUSTERMARKT"),
                      "erwartet MUSTERMARKT, bekommen: \(ergebnis.effectiveMerchant)")
    }

    /// Die Schreibweisen, die vorkommen: Kasse mit Ladenname oder nur „POS", Ort mit und
    /// ohne Postleitzahl, abgeschnittener Ort. Jede Zeile muss einen brauchbaren Namen ergeben.
    func test_alleSchreibweisen() {
        let faelle: [(zweck: String, erwartet: String)] = [
            (zeile("MUSTERMARKT 1234 D001", "MUSTERMARKT 123\\\\MUSTERSTADT\\"), "MUSTERMARKT"),
            (zeile("BEISPIELKAUF 1234 D002", "BEISPIELKAUF DANKT 1234\\\\MUSTERST"), "BEISPIELKAUF"),
            (zeile("PAKET 1234 1234 D001", "PAKET 1234\\\\MUSTERSTADT\\1234"), "PAKET"),
            (zeile("DR-FIL. A01A 1234 K001", "DR-FIL. A01A\\\\MUSTERSTADT\\12"), "DR"),
            (zeile("POS 1234 D002", "BEISPIELKAUF DANKT 0001234\\\\MUSTERORT\\1234"), "BEISPIELKAUF"),
            (zeile("POS 1234 K002", "MUSTERBROT\\\\MUSTERORT\\1234 0"), "MUSTERBROT"),
            // MUELLER wird über die bestehende Alias-Tabelle zu „Müller" — genau so soll es sein.
            (zeile("POS 1234 D001", "MUELLER MUSTERORT 1-3 EKZ\\\\MUSTERORT\\123"), "Müller"),
            (zeile("BEISPIELBURGER123 1234 K002", "BEISPIELBURGER 123\\\\MUSTERORT\\1234"), "BEISPIELBURGER"),
            (zeile("RATHAUS 1234 D001", "KONDITOREI BEISPIEL\\\\MUSTERORT\\1234"), "KONDITOREI"),
            (zeile("POS 0123 D002", "XY AT0123\\\\MUSTERORT\\1234 0"), "XY"),
            (zeile("STUERMER 1234 1234 D002", "STURMER 1234 MUSTERZENTR\\\\MUSTERORT\\1"), "STURMER"),
        ]
        for fall in faelle {
            let ergebnis = kartenzahlung(fall.zweck)
            XCTAssertTrue(
                ergebnis.effectiveMerchant.localizedCaseInsensitiveContains(fall.erwartet),
                "erwartet \(fall.erwartet), bekommen \(ergebnis.effectiveMerchant)")
            XCTAssertFalse(ergebnis.effectiveMerchant.localizedCaseInsensitiveContains("Mustermann"))
        }
    }

    /// Filialnummern gehören nicht in den Namen: Sonst wäre jede Filiale ein eigener
    /// Händler — in der Liste unschön, in der Fixkosten-Gruppierung schädlich.
    func test_filialnummernWerdenAbgeschnitten() {
        let a = kartenzahlung(zeile("POS 1234 D002", "BEISPIELKAUF DANKT 0001234\\\\MUSTERORT\\1234"))
        let b = kartenzahlung(zeile("POS 1234 K002", "BEISPIELKAUF DANKT 0005678\\\\MUSTERORT\\5678"))
        XCTAssertEqual(a.effectiveMerchant, b.effectiveMerchant,
                       "zwei Filialen müssen derselbe Händler sein")
    }

    func test_filialnummerEntfernen_lässtEchteNamenStehen() {
        XCTAssertEqual(MerchantResolver.filialnummerEntfernen("BEISPIELKAUF DANKT 0001234"), "BEISPIELKAUF DANKT")
        XCTAssertEqual(MerchantResolver.filialnummerEntfernen("BEISPIELBURGER 123"), "BEISPIELBURGER")
        // Kein Buchstabe mehr übrig → nicht weiter kürzen, sonst bliebe nichts.
        XCTAssertEqual(MerchantResolver.filialnummerEntfernen("1234"), "1234")
        // Einstellige Zahlen bleiben — „Klub 2" ist ein Name, keine Terminalnummer.
        XCTAssertEqual(MerchantResolver.filialnummerEntfernen("KLUB 2"), "KLUB 2")
    }

    // MARK: Was unverändert bleiben muss

    /// Überweisungen haben eine korrekte Gegenseite. Der Fix darf funktionierende Fälle
    /// nicht anfassen.
    ///
    /// Verglichen wird ohne Rücksicht auf Groß-/Kleinschreibung: `cleanMerchantName`
    /// normalisiert Versalien seit jeher zu Kapitälchen („MUSTERKINO" → „Musterkino").
    /// Das ist Bestandsverhalten und nicht Gegenstand dieser Änderung.
    func test_ueberweisungen_bleibenUnveraendert() {
        let faelle = [
            ("MUSTERKINO Betriebs", "123456789123MUSTER FE/000012345AT621200023456789123 MUSTERKINO Betriebs GmbH"),
            ("Kim Mustermann", "Abbuchung Echtzeitüberweisung FE/000012345BKAUATWWXXX AT651200034567891234 Kim Mustermann Taschengeld"),
            ("Musterverein Beispielort", "1234-567891 FE/000012345TESTAT21XXX AT951904345678912345 Musterverein Beispielort"),
        ]
        for (empfaenger, zweck) in faelle {
            let ergebnis = MerchantResolver.resolve(
                txID: nil, slotId: "test-slot",
                empfaenger: empfaenger, absender: eigenerName,
                verwendungszweck: zweck, additionalInformation: nil, endToEndId: nil,
                direction: .from(amount: "-12,34"),
                empfaengerIban: "AT651200034567891234", absenderIban: eigeneIban
            )
            XCTAssertEqual(ergebnis.effectiveMerchant.lowercased(), empfaenger.lowercased())
        }
    }

    /// Gegenprobe Einnahme: Beim Gehalt ist der Creditor die eigene Seite. Die
    /// Richtungslogik darf Eingänge nicht spiegelverkehrt kaputtmachen.
    func test_einnahme_nimmtDenAbsender() {
        let ergebnis = MerchantResolver.resolve(
            txID: nil, slotId: "test-slot",
            empfaenger: eigenerName, absender: "Musterfirma Oesterreich",
            verwendungszweck: "Lohn/Gehalt 00012345/202601", additionalInformation: nil, endToEndId: nil,
            direction: .from(amount: "2000,00"),
            empfaengerIban: eigeneIban, absenderIban: "AT421200056789123456"
        )
        XCTAssertEqual(ergebnis.effectiveMerchant.lowercased(), "musterfirma oesterreich")
    }

    /// Ohne Betrag, etwa bei „ABRECHNUNG", bleibt es beim Bestandsverhalten. Kein Absturz,
    /// keine stille Umdeutung.
    func test_ohneBetrag_bleibtBestandsverhalten() {
        XCTAssertEqual(MerchantResolver.TransactionDirection.from(amount: nil), .unknown)
        XCTAssertEqual(MerchantResolver.TransactionDirection.from(amount: ""), .unknown)
        XCTAssertEqual(MerchantResolver.TransactionDirection.from(amount: "0,00"), .unknown)
        XCTAssertEqual(MerchantResolver.TransactionDirection.from(amount: "-12,34"), .outgoing)
        XCTAssertEqual(MerchantResolver.TransactionDirection.from(amount: "12,34"), .incoming)

        let ergebnis = MerchantResolver.resolve(
            txID: nil, slotId: "test-slot",
            empfaenger: nil, absender: eigenerName,
            verwendungszweck: "ABRECHNUNG 2026/01", additionalInformation: nil, endToEndId: nil,
            direction: .unknown, empfaengerIban: nil, absenderIban: eigeneIban
        )
        XCTAssertEqual(ergebnis.effectiveMerchant, eigenerName,
                       "ohne Vorzeichen greift wie bisher der Absender")
    }

    // MARK: Eigenerkennung als Netz

    /// Leeres Register verändert nichts — das ist die Zusage, die den Einbau harmlos
    /// macht.
    func test_leeresRegister_unterdruecktNichts() {
        OwnPartyRegistry.leeren()
        XCTAssertFalse(OwnPartyRegistry.istEigeneSeite(name: eigenerName, iban: eigeneIban, slotId: "x"))
    }

    /// Mit registriertem Konto greift die IBAN — auch dann, wenn die Bank die eigene
    /// Seite fälschlich als Empfänger einträgt und das Vorzeichen sie nicht abfängt.
    func test_eigeneIban_wirdErkannt() {
        OwnPartyRegistry.registrieren(slotId: "test-slot", iban: eigeneIban, inhaber: eigenerName)
        XCTAssertTrue(OwnPartyRegistry.istEigeneSeite(name: "Wer auch immer", iban: eigeneIban, slotId: "test-slot"))
        XCTAssertTrue(OwnPartyRegistry.istEigeneSeite(name: eigenerName, iban: nil, slotId: "test-slot"))
        XCTAssertFalse(OwnPartyRegistry.istEigeneSeite(name: "MUSTERMARKT", iban: "AT111111111111111111", slotId: "test-slot"))
    }

    /// Namen kommen von YAXI auf zwei Wörter gekürzt an — der Vergleich muss das
    /// aushalten, sonst findet er nie etwas.
    func test_nameVergleich_haeltDieZweiWortKuerzungAus() {
        OwnPartyRegistry.registrieren(slotId: "s", iban: nil, inhaber: "Karl Mustermann Dr.")
        XCTAssertTrue(OwnPartyRegistry.istEigeneSeite(name: "karl mustermann", iban: nil, slotId: "s"))
    }
}
