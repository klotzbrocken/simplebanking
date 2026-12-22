import XCTest
@testable import simplebanking

/// Dieselben Fälle prüft die iPhone-App (`RechenfaelleTests` im Repo simplebanking-mobile, dort als Kopie). Beide müssen auf dieselben Zahlen kommen.
final class RechenfaelleTests: XCTestCase {
    private struct Fall: Decodable {
        struct Buchung: Decodable { let name: String, betrag: Double, datum: String, vorgemerkt: Bool? }
        struct Erwartet: Decodable { let offen: Double, termine: [String], gehaltAm: String, proTag: Double }
        let name, heute: String, gehaltstag: Int, saldo: Double, buchungen: [Buchung], letztesGehalt: String?, erwartet: Erwartet
    }

    func test_gleicheZahlenWieAufDemIPhone() throws {
        let datei = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Rechenfaelle.json")
        for fall in try JSONDecoder().decode([Fall].self, from: Data(contentsOf: datei)) {
            func tag(_ s: String) throws -> Date { try XCTUnwrap(AbosForecast.parseDate(s)) }
            let buchungen = fall.buchungen.map { b in
                TransactionsResponse.Transaction(
                    bookingDate: b.datum, valueDate: b.datum, status: b.vorgemerkt == true ? "pending" : "booked", endToEndId: nil,
                    amount: .init(currency: "EUR", amount: String(format: "%.2f", b.betrag).replacingOccurrences(of: ".", with: ",")),
                    creditor: .init(name: b.name, fullName: b.name, iban: nil, bic: nil), debtor: nil,
                    remittanceInformation: ["Beitrag"], additionalInformation: nil, purposeCode: nil)
            }
            // Die App rechnet mit „jetzt", nicht mit Mitternacht.
            let heute = try tag(fall.heute).addingTimeInterval(18.5 * 3600), zuordnung = RecurringAssignments.decode("")
            let gehaltAm = LeftToPayCalculator.cycleBounds(
                salaryDay: fall.gehaltstag, today: heute, actualSalaryArrival: try fall.letztesGehalt.map(tag)).end
            let offen = LeftToPayCalculator.offen(
                kandidaten: Verpflichtungen.liste(buchungen: buchungen, dauerauftraege: [], zuordnung: zuordnung, jetzt: heute),
                zuordnung: zuordnung, gehaltAm: gehaltAm, heute: heute)
            let m = BalanceSubMetrics.compute(balance: fall.saldo, leftToPay: offen.kosten + offen.sparen, salaryDay: fall.gehaltstag,
                                              toleranceBefore: 0, toleranceAfter: 0, today: heute, cycleEndOverride: gehaltAm)
            XCTAssertEqual(AbosForecast.dayKey(gehaltAm), fall.erwartet.gehaltAm, fall.name)
            XCTAssertEqual(offen.faellig.values.joined().sorted().map(AbosForecast.dayKey), fall.erwartet.termine, fall.name)
            XCTAssertEqual(offen.kosten, fall.erwartet.offen, accuracy: 0.001, fall.name)
            XCTAssertEqual(m.dailyBudget, fall.erwartet.proTag, accuracy: 0.001, fall.name)
        }
    }
}
