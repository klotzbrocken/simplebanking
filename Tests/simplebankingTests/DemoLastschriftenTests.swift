import XCTest
@testable import simplebanking

/// Im Demo-Modus soll die Lastschriften-Ansicht zeigen, wofür sie da ist: Abos und
/// Verträge mit Gläubiger-ID, je Anbieter ein Eintrag. Einkäufe und Miete gehören nicht hinein.
@MainActor
final class DemoLastschriftenTests: XCTestCase {

    func testAbosSindLastschriftenEinkaeufeNicht() {
        var seed: UInt64 = 42
        let txs = FakeData.generateDemoTransactions(seed: &seed, days: 120, slotProfile: 0)
        let lastschriften = txs.filter(Lastschriftwaechter.istLastschrift)
        let namen = Set(lastschriften.compactMap { $0.creditor?.name })

        XCTAssertTrue(namen.contains("Netflix International B.V."))
        XCTAssertTrue(namen.contains("Vodafone GmbH"))
        XCTAssertFalse(namen.contains("Wohnungsbaugesellschaft Siegen"), "Miete ist ein Dauerauftrag")
        XCTAssertTrue(lastschriften.allSatisfy { $0.creditorId?.hasPrefix("DE") == true })
        // Netflix (auch die teurere Abbuchung) ist ein Gläubiger, nicht zwei.
        let netflix = Set(lastschriften.filter { $0.creditor?.name?.hasPrefix("Netflix") == true }
            .compactMap(Lastschriftwaechter.glaeubiger))
        XCTAssertEqual(netflix.count, 1)
        // Zufallseinkäufe (Supermärkte usw.) sind nie dabei.
        XCTAssertFalse(namen.contains { FakeData.merchants.contains($0) })
    }

    /// Demo-Konten tragen gültig aufgebaute IBANs, Konto 0 ist das bekannte Beispielkonto.
    func testDemoIBANsSindGueltig() {
        XCTAssertEqual(FakeData.demoIBAN(index: 0), "DE89370400440532013000")
        for i in 0..<10 { XCTAssertTrue(QuickSendFormatting.isValidIban(FakeData.demoIBAN(index: i))) }
    }

    /// Gegenkonten haben 22 Zeichen, nur Ziffern nach „DE". `%010d` las bei Kontonummern
    /// über 2³¹ nur 32 Bit und schrieb ein Minus in die IBAN.
    func testGegenkontoIBANsHabenKeinMinus() {
        var seed: UInt64 = 7
        let ibans = FakeData.generateDemoTransactions(seed: &seed, days: 120, slotProfile: 1)
            .compactMap { $0.creditor?.iban ?? $0.debtor?.iban }
        XCTAssertFalse(ibans.isEmpty)
        for iban in ibans {
            XCTAssertEqual(iban.count, 22, iban)
            XCTAssertTrue(iban.dropFirst(2).allSatisfy(\.isNumber), iban)
        }
    }
}
