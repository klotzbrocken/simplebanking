import XCTest
@testable import simplebanking

/// Dieselben Fälle prüft die iPhone-App (`RechenfaelleTests` im Repo simplebanking-mobile, dort als Kopie). Beide müssen auf dieselben Zahlen kommen.
final class RechenfaelleTests: XCTestCase {
    private struct Fall: Decodable {
        struct Buchung: Decodable { let name: String, betrag: Double, datum: String, vorgemerkt: Bool?, zweck: String? }
        /// Alltag: immer derselbe Betrag, alle paar Tage bis gestern.
        struct Reihe: Decodable { let name: String, betrag: Double, ab: String, alleTage: Int }
        /// „Reicht mein Geld?“, ohne `urteil` gibt es keins. `grenze`: So viel braucht der erwartete Verlauf.
        struct Vorhersage: Decodable { let urteil: String?, von: Double?, bis: Double?, grenze: Double? }
        /// `monat`: die nächsten 30 Tage.
        struct Erwartet: Decodable { let offen: Double, termine: [String], gehaltAm: String, proTag: Double, vorschau, monat: Vorhersage? }
        let name, heute: String, gehaltstag: Int, saldo: Double, puffer: Double?, reihen: [Reihe]?, buchungen: [Buchung], letztesGehalt: String?, erwartet: Erwartet
    }

    func test_gleicheZahlenWieAufDemIPhone() throws {
        let datei = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Rechenfaelle.json")
        for fall in try JSONDecoder().decode([Fall].self, from: Data(contentsOf: datei)) {
            func tag(_ s: String) throws -> Date { try XCTUnwrap(AbosForecast.parseDate(s)) }
            let alltag = try (fall.reihen ?? []).flatMap { r in
                let ab = try tag(r.ab)
                return stride(from: 0, to: Calendar.current.tage(von: ab, bis: try tag(fall.heute)), by: r.alleTage)
                    .compactMap { Calendar.current.date(byAdding: .day, value: $0, to: ab) }
                    .map { Fall.Buchung(name: r.name, betrag: r.betrag, datum: AbosForecast.dayKey($0), vorgemerkt: nil, zweck: nil) }
            }
            let buchungen = (fall.buchungen + alltag).map { b in
                let seite = TransactionsResponse.Party(name: b.name, fullName: b.name, iban: nil, bic: nil)
                return TransactionsResponse.Transaction(
                    bookingDate: b.datum, valueDate: b.datum, status: b.vorgemerkt == true ? "pending" : "booked", endToEndId: nil,
                    amount: .init(currency: "EUR", amount: String(format: "%.2f", b.betrag).replacingOccurrences(of: ".", with: ",")),
                    creditor: b.betrag < 0 ? seite : nil, debtor: b.betrag < 0 ? nil : seite,
                    remittanceInformation: [b.zweck ?? "Beitrag"], additionalInformation: nil, purposeCode: nil)
            }
            // Die App rechnet mit „jetzt", nicht mit Mitternacht.
            let heute = try tag(fall.heute).addingTimeInterval(18.5 * 3600), zuordnung = RecurringAssignments.decode("")
            let gehaltAm = LeftToPayCalculator.cycleBounds(
                salaryDay: fall.gehaltstag, today: heute, actualSalaryArrival: try fall.letztesGehalt.map(tag)).end
            let liste = Verpflichtungen.liste(buchungen: buchungen, dauerauftraege: [], zuordnung: zuordnung, jetzt: heute)
            let offen = LeftToPayCalculator.offen(kandidaten: liste, zuordnung: zuordnung, gehaltAm: gehaltAm, heute: heute)
            let m = BalanceSubMetrics.compute(balance: fall.saldo, leftToPay: offen.kosten + offen.sparen, salaryDay: fall.gehaltstag,
                                              toleranceBefore: 0, toleranceAfter: 0, puffer: fall.puffer ?? 0, today: heute, cycleEndOverride: gehaltAm)
            XCTAssertEqual(AbosForecast.dayKey(gehaltAm), fall.erwartet.gehaltAm, fall.name)
            XCTAssertEqual(offen.faellig.values.joined().sorted().map(AbosForecast.dayKey), fall.erwartet.termine, fall.name)
            XCTAssertEqual(offen.kosten, fall.erwartet.offen, accuracy: 0.001, fall.name)
            XCTAssertEqual(m.dailyBudget, fall.erwartet.proTag, accuracy: 0.001, fall.name)
            let konto = Reichweite.Konto(buchungen: buchungen, gebucht: buchungen.compactMap(Reichweite.Buchung.init), liste: liste, zuordnung: zuordnung,
                                         saldo: fall.saldo, pufferCent: Int((fall.puffer ?? 0) * 100), gehalt: (gehaltAm, fall.gehaltstag), heute: heute)
            for (soll, monat) in [(fall.erwartet.vorschau, false), (fall.erwartet.monat, true)] {
                guard let soll else { continue }
                let v = Reichweite.vorschau(konto, monat: monat)
                XCTAssertEqual(v?.urteil.rawValue, soll.urteil, fall.name)
                XCTAssertEqual(v.map { [$0.spanne.von, $0.spanne.bis].map { Double($0) / 100 } }, soll.von.flatMap { von in soll.bis.map { [von, $0] } }, fall.name)
                if let grenze = soll.grenze { XCTAssertEqual(v.map { Double($0.grenze) / 100 }, grenze, fall.name) }
            }
        }
    }
}
