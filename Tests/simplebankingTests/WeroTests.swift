import XCTest
@testable import simplebanking

/// Dieselben Fälle wie `WeroTests` der iPhone-App.
final class WeroTests: XCTestCase {
    private func t(zweck: String = "", zusatz: String? = nil, e2e: String? = nil, an: String? = nil,
                   code: String? = nil) -> TransactionsResponse.Transaction {
        var tx = TransactionsResponse.Transaction(
            bookingDate: "2026-12-01", valueDate: "2026-12-01", status: "booked", endToEndId: e2e,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: "-20,00"),
            creditor: an.map { TransactionsResponse.Party(name: $0, fullName: $0, iban: nil, bic: nil) },
            debtor: nil, remittanceInformation: zweck.isEmpty ? [] : [zweck], additionalInformation: zusatz, purposeCode: nil)
        tx.bankTransactionCode = code
        return tx
    }

    func testFundstelleJeFeld() {
        XCTAssertEqual(Wero.fundstelle(t(zusatz: "ECHTZEIT-UEBERWEISUNG WERO")), .buchungstext)
        XCTAssertEqual(Wero.fundstelle(t(zweck: "Wero: Pizza Freitag")), .verwendungszweck)
        XCTAssertEqual(Wero.fundstelle(t(e2e: "WERO-8f3a2c")), .endToEnd)
        XCTAssertEqual(Wero.fundstelle(t(e2e: "wero1234")), .endToEnd)
        XCTAssertEqual(Wero.fundstelle(t(an: "EPI Wero Shop")), .gegenseite)
        XCTAssertEqual(Wero.fundstelle(t(code: "WERO")), .buchungsschluessel)
        XCTAssertEqual(Wero.fundstelle(t(zusatz: "Wero", e2e: "WERO-1")), .buchungstext, "Das wahrscheinlichste Feld zuerst")
    }

    func testKeinWero() {
        XCTAssertNil(Wero.fundstelle(t(zweck: "Rechnung 4711", zusatz: "ECHTZEIT-UEBERWEISUNG", e2e: "NOTPROVIDED", an: "Bowerok GmbH")))
        XCTAssertNil(Wero.fundstelle(t(zweck: "Schwerorientierung")))
    }
}
