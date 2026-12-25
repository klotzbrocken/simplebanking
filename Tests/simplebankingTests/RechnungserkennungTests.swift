import AppKit
import CoreImage.CIFilterBuiltins
import XCTest
@testable import simplebanking

/// Lastenheft simplesend 12.4, dieselben Fälle wie `RechnungTests` der iPhone-App. Alle Rechnungen sind erfunden.
/// Die Fälle zum Formular (S11, S22) stehen nicht hier: Das Mac-Formular übernimmt anders.
@MainActor
final class RechnungserkennungTests: XCTestCase {
    private typealias Seite = Rechnungserkennung.Seite
    private typealias Rechnung = Rechnungserkennung.Rechnung
    private typealias Rechnungstext = Rechnungserkennung.Rechnungstext
    private typealias Vorschlag = Rechnungserkennung.Vorschlag
    private typealias Angabe = Rechnungserkennung.Angabe
    private typealias GiroCode = Rechnungserkennung.GiroCode
    private typealias Iban = Rechnungserkennung.Iban
    private typealias Textstueck = Rechnungserkennung.Textstueck
    private typealias Vorlage = Rechnungserkennung.Vorlage
    private typealias Zahlstatus = Rechnungserkennung.Zahlstatus
    private let eins = "DE12999999990000000101", zwei = "DE98999999990000000202"

    private func code(_ fassung: String = "002", bic: String = "", name: String = "Radwerk Beispiel", iban: String? = nil, betrag: String = "",
                      ref: String = "", zweck: String = "", ende: String = "\n") -> String {
        ["BCD", fassung, "1", "SCT", bic, name, iban ?? eins, betrag, "", ref, zweck].joined(separator: ende)
    }
    private func seite(_ text: String, _ codes: String...) -> Seite {
        var s = Seite(text: text)
        s.codes = codes.map { .init(text: $0) }
        return s
    }
    private func werte(_ v: Vorschlag?) -> [String?] { [v?.name?.wert, v?.iban?.wert, v?.betrag?.wert, v?.zweck?.wert] }

    func test_S01_nurGiroCode() {
        for ende in ["\n", "\r\n"] {
            for (f, b) in [("001", "TESTDEFFXXX"), ("002", "")] {
                let r = Rechnung([seite("", code(f, bic: b, name: "Müller Räder", betrag: "EUR129.9", zweck: "Rechnung 2418", ende: ende))])
                XCTAssertEqual(werte(r.vorschlaege.first), ["Müller Räder", eins, "129,90", "Rechnung 2418"])
                XCTAssertTrue(r.vorschlaege[0].angaben.allSatisfy { $0.quelle == .code })
                XCTAssertNil(r.frage)
            }
        }
    }

    func test_S02_betragAusDemText() {
        let c = code(zweck: "Rechnung 2418")
        let r = Rechnung([seite("IBAN: \(Iban.gruppen(eins))\nNoch zu zahlen: 129,90 €", c)])
        XCTAssertEqual(r.vorschlaege.count, 1)
        XCTAssertEqual(r.vorschlaege[0].betrag?.wert, "129,90")
        XCTAssertEqual(r.vorschlaege[0].betrag?.quelle, .text)
        XCTAssertNil(Rechnung([seite("", c)]).vorschlaege[0].betrag)
        XCTAssertNil(Rechnung([seite("Noch zu zahlen: 129,90 €", c)]).vorschlaege[0].betrag, "ohne gleiche IBAN gehört der Text nicht sicher dazu")
    }

    func test_S03_anzahlung() {
        let kopf = "Rechnungsnummer: 2418\nNettobetrag\t159,58 €\nMwSt. 19 %\t30,32 €\nGesamtbetrag\t189,90 €\nAnzahlung\t60,00 €\n"
        let fuss = "Kontoinhaber: Radwerk Beispiel\nIBAN \(Iban.gruppen(eins))"
        XCTAssertEqual(werte(Rechnung([seite(kopf + "Noch zu zahlen\t129,90 €\n" + fuss)]).vorschlaege.first), ["Radwerk Beispiel", eins, "129,90", "Rechnung 2418"])
        XCTAssertNil(Rechnung([seite(kopf + fuss)]).vorschlaege[0].betrag)
    }

    func test_S05_ibansWeichenAb() {
        let r = Rechnung([seite("Bitte überweisen an IBAN \(Iban.gruppen(zwei))", code(betrag: "EUR10"))])
        XCTAssertEqual(r.abweichend.map(\.wert), [eins, zwei])
        XCTAssertTrue(r.vorschlaege.isEmpty)
    }

    func test_S06_nichtsVermischen() {
        let doppelt = Rechnung([seite("", code(betrag: "EUR10")), seite("", code(betrag: "EUR10"), code(name: "Andere", iban: zwei, betrag: "EUR20"))])
        XCTAssertEqual(doppelt.frage, .auftraege)
        XCTAssertEqual(doppelt.vorschlaege.map(werte), [["Radwerk Beispiel", eins, "10,00", nil], ["Andere", zwei, "20,00", nil]])
        func blatt(_ n: String, _ i: String, _ b: String) -> Seite { seite("Kontoinhaber: \(n)\nIBAN \(i)\nGesamtbetrag \(b) €") }
        let seiten = Rechnung([blatt("Radwerk Beispiel", eins, "10,00"), blatt("Muster Frischmarkt", zwei, "20,00")])
        XCTAssertEqual(seiten.vorschlaege.map(werte), [["Radwerk Beispiel", eins, "10,00", nil], ["Muster Frischmarkt", zwei, "20,00", nil]])
        let konten = Rechnung([seite("Gesamtbetrag: 10,00 €\nBank A \(eins)\nBank B \(zwei)")])
        XCTAssertEqual(konten.frage, .konten)
        XCTAssertEqual(konten.vorschlaege.map { $0.iban?.wert }, [eins, zwei])
    }

    func test_S07_widerspruch() {
        let c = code(betrag: "EUR189.90", zweck: "Rechnung 2418")
        for (text, feld) in [("Noch zu zahlen: 129,90 €", \Vorschlag.betrag), ("Kontoinhaber: Muster Frischmarkt", \.name), ("Verwendungszweck: Rechnung 99", \.zweck)] {
            let r = Rechnung([seite("IBAN \(eins)\n\(text)", c)])
            XCTAssertEqual(r.frage, .widerspruch, text)
            XCTAssertEqual(r.vorschlaege.map { $0[keyPath: feld]?.quelle }, [.code, .text], text)
        }
        let gleich = Rechnung([seite("IBAN \(eins)\nKontoinhaber: RADWERK BEISPIEL GmbH\nGesamtbetrag 189,90 €\nVerwendungszweck: 2418", c)])
        XCTAssertNil(gleich.frage)
    }

    func test_S08_ungueltigeCodes() {
        let falsch = [code(iban: "DE13999999990000000101"), code("001"), code(iban: "CH9300762011623852957"), code(betrag: "USD10"), code(betrag: "EUR0.0"),
                      code(betrag: "EUR1.999"), code(betrag: "EUR-5"), code(name: ""), code(zweck: String(repeating: "x", count: 141)), code("003"),
                      "BCD\n002\n1\nSCT", code(zweck: String(repeating: "ä", count: 139), ende: "\n") + String(repeating: "x", count: 60)]
        for c in falsch {
            XCTAssertNil(GiroCode(c), c)
            let r = Rechnung([seite("IBAN \(eins)\nGesamtbetrag 10,00 €", c)])
            XCTAssertEqual(r.vorschlaege.first?.betrag?.quelle, .text)
            XCTAssertEqual(r.hinweise.count, 1)
        }
        let link = Rechnung([seite("", "https://example.com/zahlen")])
        XCTAssertTrue(link.vorschlaege.isEmpty && link.hinweise.isEmpty)
        XCTAssertEqual(Rechnung([seite("", code(bic: "TESTCHZZ", iban: "CH9300762011623852957"))]).vorschlaege[0].bic, "TESTCHZZ")
    }

    func test_S09_referenz() {
        XCTAssertEqual(GiroCode(code(ref: "RF18539007547034"))?.referenz, "RF18539007547034")
        XCTAssertNil(GiroCode(code(ref: "RF19539007547034")))
        XCTAssertNil(GiroCode(code(ref: "RF18539007547034", zweck: "Rechnung 1")))
        let v = Rechnung([seite("", code(ref: "RF18539007547034"))]).vorschlaege[0]
        XCTAssertNil(v.zweck, "nie in den freien Text")
    }

    func test_S10_nichtsZuUeberweisen() {
        let konto = "\nIBAN \(eins)\nGesamtbetrag: 189,90 €"
        for t in ["Betrag bereits bezahlt, vielen Dank.", "Wir ziehen den Betrag ein.", "Der Betrag wird am 05.01. von Ihrem Konto abgebucht.", "Gutschrift Nr. 12",
                  "Offener Betrag: 0,00 €"] {
            for c in [[], [Seite.Code(text: code(betrag: "EUR189.90"))]] {
                var s = seite(t + konto)
                s.codes = c
                let r = Rechnung([s])
                XCTAssertNil(r.vorschlaege.first?.betrag, t)
                XCTAssertEqual(r.vorschlaege.first?.status?.eindeutig, true, t)
            }
        }
        XCTAssertEqual(Rechnung([seite("Falls Sie bereits bezahlt haben, ist dieses Schreiben hinfällig.\nZu zahlen: 189,90 €" + konto)]).vorschlaege[0].betrag?.wert, "189,90")
    }

    // MARK: - Lastenheft 1.4, Abschnitt 5.4 und Gegenproben 12.6

    func test_T01_T10_statusUndBetrag() {
        let faelle: [(String, Zahlstatus.Art?, String?)] = [
            ("Wir werden den Betrag per SEPA-Lastschrift einziehen.", .einzug, nil),
            ("Wir werden den Betrag per SEPA Lastschrift einziehen.", .einzug, nil),
            ("Bitte nicht bezahlen, der Rechnungsbetrag wurde bereits per PayPal beglichen.", .bezahlt, nil),
            ("Falls Sie bereits bezahlt haben, ignorieren Sie diese Nachricht.", nil, "57,20"),
            ("Zahlung erfolgt innerhalb von 14 Tagen per Überweisung.", nil, "57,20"),
            ("Sie können künftig per Lastschrift bezahlen.", nil, "57,20"),
            ("Sie können auch mit PayPal zahlen.", nil, "57,20"),
            ("Offener Betrag: 0,00 €", .nullrest, nil),
            ("Eine SEPA-Lastschrift wurde abgelehnt. Bitte überweisen Sie den Betrag.", .rueckfrage, nil),
            ("Die Rechnung ist bereits bezahlt.", .bezahlt, nil),
        ]
        for (i, f) in faelle.enumerated() {
            let v = Rechnung([seite("Rechnungsbetrag: 57,20 EUR\n\(f.0)\nIBAN \(eins)")]).vorschlaege.first
            XCTAssertEqual(v?.status?.art, f.1, "T\(i + 1)")
            XCTAssertEqual(v?.betrag?.wert, f.2, "T\(i + 1)")
        }
    }

    func test_T11_T13_kartenbeleg() {
        for (betrag, satz, art) in [("57,20", "Zahlung erfolgt", Zahlstatus.Art.bezahlt), ("27,20", "Zahlung erfolgt", .unklar), ("57,20", "Zahlung abgelehnt", nil)] {
            let v = Rechnung([seite("Terminal-ID 12345678\nBetrag EUR \(betrag)\n\(satz)\nRechnungsbetrag: 57,20 EUR\nIBAN \(eins)")]).vorschlaege[0]
            XCTAssertEqual(v.status?.art, art, "\(satz) \(betrag)")
            XCTAssertEqual(v.betrag?.wert, art == nil ? "57,20" : nil, "abgelehnte Karte allein sperrt nicht")
        }
    }

    func test_T14_T20_betrag() {
        let faelle: [(String, String?)] = [
            ("Rechnungsbetrag 71,25 EUR\nAnzahlung 20,00 EUR\nNoch zu zahlen 51,25 EUR", "51,25"),
            ("Rechnungsbetrag 71,25 EUR\nAnzahlung 20,00 EUR", nil),
            ("Einheitspreis\tEntgelt (Euro)\nRechnungsbetrag\t250", "250,00"),
            ("Rechnungsbetrag\t250", nil),
            ("Rechnungsbetrag\t25.12.2026", nil),
            ("Zu zahlender Betrag 9,84 EUR\nNoch offen 8,42 EUR", nil),
            ("Nettosumme 10,00 EUR\nMwSt. 1,90 EUR\nGesamt 11,90 EUR", "11,90"),
        ]
        for (i, f) in faelle.enumerated() {
            XCTAssertEqual(Rechnung([seite(f.0 + "\nIBAN \(eins)")]).vorschlaege.first?.betrag?.wert, f.1, "T\(i + 14)")
        }
        // „Gesamt“ ohne Summenblock ist eher ein Spaltentitel. Die Menge oder eine fremde Währung ist nie ein Eurobetrag (S29).
        XCTAssertNil(Rechnung([seite("Artikel\tGesamt 11,90 EUR\nIBAN \(eins)")]).vorschlaege[0].betrag)
        XCTAssertNil(Rechnung([seite("Menge\tPreis (USD)\nRechnungsbetrag\t250\nIBAN \(eins)")]).vorschlaege[0].betrag)
        XCTAssertNil(Rechnung([seite("Entgelt (Euro)\tMenge\nRechnungsbetrag\t250\nIBAN \(eins)")]).vorschlaege[0].betrag)
    }

    func test_S13_einzugMitMaskiertemKonto() {
        let r = Rechnung([seite("Gesamtbetrag 89,90 €\nWir buchen den Betrag am 05.01. von Ihrem Konto\nDE12 **** **** 0101 ab.\nUnsere Bankverbindung: \(Iban.gruppen(zwei))")])
        XCTAssertEqual(r.vorschlaege.map { $0.iban?.wert }, [zwei], "das belastete Konto ist nie das Ziel")
        XCTAssertEqual(r.vorschlaege[0].status?.art, .einzug)
        XCTAssertNil(r.vorschlaege[0].betrag)
    }

    func test_S31_abgelehnteLastschrift() {
        let text = "Rechnungsnummer: 2418\nRechnungsbetrag: 57,20 EUR\nIhre SEPA-Lastschrift wurde von Ihrer Bank\nabgelehnt. Bitte überweisen Sie den Betrag.\n"
            + "Kontoinhaber: Radwerk Beispiel\nIBAN \(Iban.gruppen(eins))"
        for c in [[], [code(betrag: "EUR57.2")]] {
            var s = seite(text)
            s.codes = c.map { .init(text: $0) }
            let r = Rechnung([s]), v = r.vorschlaege[0]
            XCTAssertEqual(v.status?.art, .rueckfrage)
            XCTAssertNil(v.betrag, "auch ein passender Code setzt vor der Klärung nichts ein")
            XCTAssertEqual(v.status?.stellen.count, 2, "Ablehnung und neue Aufforderung")
            XCTAssertFalse(v.status?.eindeutig ?? true, "kein „Nur Empfänger übernehmen“")
            // Nach „Ja, noch offen“: nie die alte Rechnungssumme aus dem Text.
            let g = Rechnung([s], geklaert: true).vorschlaege[0]
            XCTAssertNil(g.status)
            XCTAssertEqual(g.betrag?.wert, c.isEmpty ? nil : "57,20")
        }
        let neu = Rechnung([seite(text + "\nZu zahlen: 60,20 EUR")], geklaert: true).vorschlaege[0]
        XCTAssertEqual(neu.betrag?.wert, "60,20", "ausdrücklich verlangter aktueller Betrag")
        XCTAssertNil(Rechnung([seite(text + "\nZu zahlen: 60,20 EUR")]).vorschlaege[0].betrag)
        // Bedingt ist keine Ablehnung.
        let falls = Rechnung([seite("Rechnungsbetrag: 57,20 EUR\nFalls der Einzug fehlschlägt, überweisen Sie bitte.\nIBAN \(eins)")]).vorschlaege[0]
        XCTAssertNil(falls.status)
        // Andere Sperren gelten fort.
        let abweichend = Rechnung([seite(text, code(iban: zwei))], geklaert: true)
        XCTAssertEqual(abweichend.abweichend.count, 2)
        XCTAssertEqual(Rechnung([seite(text, code(iban: zwei))]).status?.art, .rueckfrage)
        // Ohne neue Aufforderung bleibt es unklar.
        XCTAssertEqual(Rechnung([seite("Rechnungsbetrag: 57,20 EUR\nDie Lastschrift wurde abgelehnt.\nIBAN \(eins)")]).vorschlaege[0].status?.art, .unklar)
    }


    func test_S19_S24_belegnummer() {
        let summen = "\nNettosumme 10,00 EUR\nMwSt. 1,90 EUR\nGesamt 11,90 EUR\nIBAN \(eins)"
        XCTAssertEqual(werte(Rechnung([seite("Belegnummer 0012-A\tKundennummer 4711\nLieferschein 99\tDatum 05.01.2026" + summen)]).vorschlaege[0]),
                       [nil, eins, "11,90", "Beleg 0012-A"])
        XCTAssertEqual(Rechnung([seite("Rechnung Nr. 0012-A\t05.01.2026" + summen)]).vorschlaege[0].zweck?.wert, "Rechnung 0012-A")
        XCTAssertNil(Rechnung([seite("Rechnung Nr. 0012-A?\t05.01.2026" + summen)]).vorschlaege[0].zweck, "unklares Ende")
    }

    func test_S25_nameImBankblock() {
        let kopf = "Radwerk Beispiel · Testweg 1 · 99999 Musterstadt\nRechnung\nRechnungsnummer: 2418\nGesamtbetrag 10,00 €\n"
        let block = "Erika Kundin\tBankverbindung\nKundenweg 2\tRadwerk Beispiel\n99999 Musterstadt\t\(Iban.gruppen(eins))"
        let v = Rechnung([seite(kopf + block)]).vorschlaege[0]
        XCTAssertEqual(v.name?.wert, "Radwerk Beispiel")
        XCTAssertEqual(v.name?.unsicher, false)
        XCTAssertNil(Rechnung([seite(kopf.replacing("Radwerk", with: "Anderes") + block)]).vorschlaege[0].name, "nicht im Absender, nicht der Adressat")
    }

    func test_S26_persoenlicheAufforderung() {
        let brief = "Erika Beispiel\nMusterweg 3\n99999 Musterstadt\nHallo,\nich bitte um Überweisung auf folgendes Konto:\nIBAN \(Iban.gruppen(eins))\nMit freundlichen Grüßen\n"
        let v = Rechnung([seite(brief + "Erika Beispiel")]).vorschlaege[0]
        XCTAssertEqual(v.name?.wert, "Erika Beispiel")
        XCTAssertEqual(v.name?.unsicher, true, "Name prüfen")
        XCTAssertNil(Rechnung([seite(brief + "Max Muster")]).vorschlaege[0].name)
    }

    func test_S28_zweckImZahlungsblock() {
        let text = "Verwendungszweck: 4711\nRechnung\nPosition 1\nPosition 2\nPosition 3\nPosition 4\nPosition 5\nZahlungsempfänger: Radwerk Beispiel\nIBAN \(eins)\nVerwendungszweck: RE-2418"
        XCTAssertEqual(Rechnung([seite(text)]).vorschlaege[0].zweck?.wert, "RE-2418")
        XCTAssertNil(Rechnung([seite(text + "\nVerwendungszweck: RE-9999")]).vorschlaege[0].zweck, "zwei Vorgaben im Zahlungsblock")
    }

    func test_S30_nullrest() {
        let r = Rechnung([seite("Rechnungsbetrag 57,20 EUR\nOffener Betrag 0,00 €\nIBAN \(eins)", code(betrag: "EUR57.2"))])
        XCTAssertEqual(r.vorschlaege[0].status?.art, .nullrest)
        XCTAssertNil(r.vorschlaege[0].betrag)
        XCTAssertEqual(Rechnung([seite("Versand 0,00 €\nRechnungsbetrag 57,20 EUR\nIBAN \(eins)")]).vorschlaege[0].betrag?.wert, "57,20")
    }

    /// Eine Bezahlbestätigung gilt nur für ihren Auftrag.
    func test_S23_statusJeAuftrag() {
        let r = Rechnung([seite("Kontoinhaber: Radwerk Beispiel\nIBAN \(eins)\nRechnungsbetrag 10,00 €\nDie Rechnung ist bereits bezahlt."),
                          seite("Kontoinhaber: Muster Frischmarkt\nIBAN \(zwei)\nRechnungsbetrag 20,00 €")])
        XCTAssertEqual(r.frage, .auftraege)
        XCTAssertEqual(r.vorschlaege.map { $0.status?.art }, [.bezahlt, nil])
        XCTAssertEqual(r.vorschlaege.map { $0.betrag?.wert }, [nil, "20,00"])
    }

    /// Die Fehler aus dem Kurztest am Mac.
    func test_kurztest() {
        XCTAssertNil(Rechnung([seite("Versandkosten 3,95 EUR\nIBAN \(eins)\nEndbetrag 42,95 EUR")]).vorschlaege[0].name)
        let v = Rechnung([seite("Muster Werkstatt GmbH | Testweg 1 | 99999 Musterstadt\nBeispielbank eG\nIBAN \(eins)\nSumme 14.95 EUR\nzahlbar mit 2 % Skonto 14,65 EUR")]).vorschlaege[0]
        XCTAssertEqual(werte(v), ["Muster Werkstatt GmbH", eins, "14,95", nil])
        XCTAssertEqual(v.name?.unsicher, true)
        // Netto, Steuer und Summe ohne klare Zuordnung: lieber leer.
        XCTAssertNil(Rechnung([seite("IBAN \(eins)\nGesamtbetrag\t159,58\t30,32\t189,90")]).vorschlaege[0].betrag)
        XCTAssertEqual(Rechnung([seite("IBAN \(eins)\nNetto\tMwSt.\tGesamtbetrag\n159,58 €\t30,32 €\t189,90 €")]).vorschlaege[0].betrag?.wert, "189,90")
        XCTAssertEqual(Rechnungstext.geld("1.234,50 EUR 1,234.50 1.030 € 05.01.2026 19 % 12345 -5,00 2.000"), [1234_50, 1234_50, 1030_00])
    }

    func test_A09_einfuegen() {
        let r = Rechnung([Seite(text: "Empfänger: Muster Frischmarkt\nIBAN: DE12 9999 9999 0000 0001 01 BIC TESTDEFFXXX\nBetrag: 1.234,50 EUR\nVerwendungszweck: Rechnung 7")])
        XCTAssertEqual(werte(r.vorschlaege.first), ["Muster Frischmarkt", eins, "1.234,50", "Rechnung 7"])
        XCTAssertTrue(Rechnung([Seite(text: "DE13 9999 9999 0000 0001 01")]).vorschlaege.isEmpty)
    }


    func test_zeilenAufSchiefemFoto() {
        // Zwei Zeilen, die rechts um eine ganze Zeilenhöhe absinken.
        let s: [Textstueck] = [("Gesamtbetrag", 0.1, 0.50), ("189,90 €", 0.8, 0.549), ("Noch zu zahlen", 0.1, 0.54), ("129,90 €", 0.8, 0.589)].map {
            Textstueck(text: $0.0, kasten: CGRect(x: $0.1, y: $0.2, width: 0.2, height: 0.034), neigung: 0.07)
        }
        XCTAssertEqual(Textstueck.zeilen(s).map(\.teile), [["Gesamtbetrag", "189,90 €"], ["Noch zu zahlen", "129,90 €"]])
    }


    // MARK: - Echte Bilder

    private func png(_ zeilen: [(String, String)], code: String?) throws -> Data {
        let (b, h) = (1240, 1754)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: b, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: b, height: h).fill()
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black]
        // AppKit zählt von unten.
        for (i, z) in zeilen.enumerated() {
            z.0.draw(at: NSPoint(x: 120, y: h - 230 - i * 60), withAttributes: a)
            z.1.draw(at: NSPoint(x: 820, y: h - 230 - i * 60), withAttributes: a)
        }
        if let code {
            let f = CIFilter.qrCodeGenerator()
            f.message = Data(code.utf8)
            let q = try XCTUnwrap(f.outputImage).transformed(by: .init(scaleX: 8, y: 8))
            let cg = try XCTUnwrap(CIContext().createCGImage(q, from: q.extent))
            NSGraphicsContext.current?.cgContext.interpolationQuality = .none
            NSGraphicsContext.current?.cgContext.draw(cg, in: CGRect(x: 120, y: 134, width: 320, height: 320))
        }
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private let rechnung = [("Rechnungsnummer: 2418", ""), ("Gesamtbetrag", "189,90 €"), ("Anzahlung", "60,00 €"), ("Noch zu zahlen", "129,90 €"),
                            ("Kontoinhaber: Radwerk Beispiel", ""), ("IBAN: DE12 9999 9999 0000 0001 01", "")]

    func test_fotoMitTextUndCode() async throws {
        let s = try await Vorlage(png(rechnung, code: code(name: "Müller Räder", zweck: "Grüße"))).lies { _ in }
        XCTAssertEqual(GiroCode(try XCTUnwrap(s[0].codes.first?.text))?.name, "Müller Räder")
        let t = try await Vorlage(png(rechnung, code: nil)).lies { _ in }
        XCTAssertEqual(werte(Rechnung(t).vorschlaege.first), ["Radwerk Beispiel", eins, "129,90", "Rechnung 2418"])
    }

    func test_S12_unlesbareDatei() {
        XCTAssertThrowsError(try Vorlage(Data("kein Bild".utf8)))
    }
}
