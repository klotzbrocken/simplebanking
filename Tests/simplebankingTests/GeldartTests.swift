import XCTest
@testable import simplebanking

/// Ob eine Buchung für den Financial Health Score Ausgabe, Sparen, Einnahme oder Erstattung ist (`mmiKind`).
final class GeldartTests: XCTestCase {

    private func art(_ betrag: Double, bei name: String, zweck: String = "", buchungstext: String? = nil, code: String? = nil) -> MMITransactionKind {
        let partei = TransactionsResponse.Party(name: name, iban: nil, bic: nil)
        var tx = TransactionsResponse.Transaction(
            bookingDate: "2026-11-10", valueDate: "2026-11-10", status: "booked", endToEndId: nil,
            amount: .init(currency: "EUR", amount: String(format: "%.2f", betrag)),
            creditor: betrag < 0 ? partei : nil, debtor: betrag > 0 ? partei : nil,
            remittanceInformation: [zweck], additionalInformation: buchungstext, purposeCode: nil)
        tx.bankTransactionCode = code
        return tx.mmiKind
    }

    /// Gesucht wurde mitten im Wort: „etf“ steckt in Netflix, „invest“ in Investition, „riester“ in Priester.
    func test_sparwoerterMittenImWortZaehlenNicht() {
        XCTAssertEqual(art(-13.99, bei: "Netflix"), .expense)
        XCTAssertEqual(art(-200, bei: "Investitionsbank Muster", zweck: "Rate"), .expense)
        XCTAssertEqual(art(-35, bei: "Getränkedepot Muster"), .expense)
        XCTAssertEqual(art(-20, bei: "Priesterseminar Musterstadt", zweck: "Spende"), .expense)
    }

    func test_einkaufMitKarteIstKeinSparen() {
        XCTAssertEqual(art(-24.95, bei: "Depot", code: "ISO:PMNT/CCRD/POSD"), .expense, "das Einrichtungsgeschäft")
    }

    func test_sparenBleibtSparen() {
        XCTAssertEqual(art(-100, bei: "Musterbank", zweck: "Einzahlung Depot 4711"), .savings)
        XCTAssertEqual(art(-100, bei: "Musterbank", zweck: "ETF-Sparplan"), .savings)
        XCTAssertEqual(art(-100, bei: "Musterbank", zweck: "Aktiensparplan"), .savings)
        XCTAssertEqual(art(-100, bei: "Musterbank", zweck: "Investmentfonds"), .savings)
        XCTAssertEqual(art(-100, bei: "Musterversicherung", zweck: "Altersvorsorge"), .savings)
        XCTAssertEqual(art(-100, bei: "Musterversicherung", zweck: "Riesterrente"), .savings)
    }

    /// Der Buchungstext „GUTSCHRIFT“ steht bei vielen Banken an jedem Eingang, auch am Gehalt.
    func test_kleineUndAlsGutschriftGebuchteEingaengeSindEinnahmen() {
        XCTAssertEqual(art(3, bei: "Musterbank", zweck: "Zinsen"), .income)
        XCTAssertEqual(art(2500, bei: "Beispiel GmbH", zweck: "Verdienst November", buchungstext: "GUTSCHRIFT"), .income)
    }

    func test_erstattungBleibtErstattung() {
        XCTAssertEqual(art(3, bei: "Laden Muster", zweck: "Erstattung Bestellung 4711"), .refund)
        XCTAssertEqual(art(40, bei: "Laden Muster", zweck: "Gutschrift zur Rechnung 4711"), .refund)
    }
}
