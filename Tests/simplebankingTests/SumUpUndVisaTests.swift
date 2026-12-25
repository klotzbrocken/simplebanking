import XCTest
@testable import simplebanking

/// Kartenzahlungen, deren Laden nur im ungekürzten Namen steht. Die Formen wie gemeldet, die Läden erfunden.
final class SumUpUndVisaTests: XCTestCase {
    private func haendler(_ name: String, voll: String, zweck: String) -> String {
        MerchantResolver.resolve(empfaenger: name, absender: nil, verwendungszweck: zweck,
                                 additionalInformation: "Lastschrifteinzug", direction: .outgoing,
                                 empfaengerVoll: voll, ohneNutzer: true).effectiveMerchant
    }

    func test_sumUpNimmtDenLadenHinterDemStern() {
        XCTAssertEqual(haendler("SumUp *Nordlicht", voll: "SumUp *Nordlicht - SkandBeispielstadt          ",
                                zweck: "SumUp *Nordlicht - SkandBeispielstadtDatum 05.01.2026 Zeit 10:00Kaufumsatz VISA Card"), "Nordlicht")
        XCTAssertEqual(haendler("SumUp  *Musterhof", voll: "SumUp  *Musterhof      Beispielort   ",
                                zweck: "SumUp  *Musterhof      BeispielortDatum 05.01.2026 Zeit 10:00Kaufumsatz VISA Card"), "Musterhof")
    }

    func test_sumUpMitPunktUndAdresse() {
        XCTAssertEqual(haendler("SumUp .Musterladen", voll: "SumUp .Musterladen KG/Beispielweg 12/Beispielort/DE/1 / Landesbank Hessen-Thueringen",
                                zweck: "Kartenzahlung"), "Musterladen KG")
    }

    func test_sumUpOhneLadenBleibtDerAbwickler() {
        XCTAssertEqual(haendler("SumUp", voll: "SumUp", zweck: "Kaufumsatz VISA Card"), "Kartenzahlung (Intermediaer)")
    }

    func test_visaBeschreibungMitMarke() {
        XCTAssertEqual(haendler("VISA HFB", voll: "VISA HFB ECO IKEA 123 BEISP                           ",
                                zweck: "NR XXXX 1234 BEISPIEL DE KAUFUMSATZ 05.01 Apple Pay"), "IKEA")
    }

    func test_visaOhneMarkeBleibtWieBisher() {
        XCTAssertEqual(haendler("VISA BEISPIEL", voll: "VISA BEISPIEL LADEN 12 ORT", zweck: "KAUFUMSATZ"),
                       haendler("VISA BEISPIEL", voll: "VISA BEISPIEL", zweck: "KAUFUMSATZ"))
    }
}
