import XCTest
import RoutexClient
@testable import simplebanking

final class AvailableBalanceTests: XCTestCase {

    // MARK: - Helpers

    private func tx(_ amount: Double, status: String) -> TransactionsResponse.Transaction {
        let amt = TransactionsResponse.Amount(currency: "EUR", amount: String(format: "%.2f", amount))
        let party = TransactionsResponse.Party(name: "X", iban: nil, bic: nil)
        return TransactionsResponse.Transaction(
            bookingDate: "2026-06-01",
            valueDate: "2026-06-01",
            status: status,
            endToEndId: UUID().uuidString,
            amount: amt,
            creditor: amount < 0 ? party : nil,
            debtor: amount > 0 ? party : nil,
            remittanceInformation: ["X"],
            additionalInformation: "X",
            purposeCode: nil
        )
    }

    // MARK: - compute

    func test_noPending_equalsBooked() {
        XCTAssertEqual(AvailableBalance.compute(adjustedBooked: 1000, pendingTx: []), 1000, accuracy: 0.001)
    }

    func test_onlyPendingCredits_ignored_equalsBooked() {
        let pending = [tx(250, status: "pending"), tx(80, status: "pending")]
        XCTAssertEqual(AvailableBalance.compute(adjustedBooked: 1000, pendingTx: pending), 1000, accuracy: 0.001)
    }

    func test_pendingDebits_subtracted() {
        let pending = [tx(-30, status: "pending"), tx(-12.50, status: "pending")]
        XCTAssertEqual(AvailableBalance.compute(adjustedBooked: 1000, pendingTx: pending), 957.50, accuracy: 0.001)
    }

    func test_mixedPending_onlyDebitsCount() {
        let pending = [tx(-30, status: "pending"), tx(200, status: "pending"), tx(-5, status: "pending")]
        XCTAssertEqual(AvailableBalance.compute(adjustedBooked: 1000, pendingTx: pending), 965, accuracy: 0.001)
    }

    func test_bookedDebits_ignored() {
        // Only status == "pending" counts; booked debits are already in the booked balance.
        let txs = [tx(-30, status: "booked"), tx(-15, status: "pending")]
        XCTAssertEqual(AvailableBalance.compute(adjustedBooked: 1000, pendingTx: txs), 985, accuracy: 0.001)
    }

    func test_canGoNegative_whenPendingExceedsBooked() {
        let pending = [tx(-120, status: "pending")]
        XCTAssertEqual(AvailableBalance.compute(adjustedBooked: 100, pendingTx: pending), -20, accuracy: 0.001)
    }

    func test_dispoAdjustedInputUsedDirectly() {
        // Caller passes the already-Dispo-adjusted booked value; helper does not re-adjust.
        let adjusted = BalanceAdjustment.computeAdjustedBalance(raw: 1000, apiFlag: true, userOverride: false, dispoLimit: 500)
        let pending = [tx(-50, status: "pending")]
        XCTAssertEqual(AvailableBalance.compute(adjustedBooked: adjusted, pendingTx: pending), 450, accuracy: 0.001)
    }

    // MARK: - pendingDebitSum (drives "show sub-line?" decision)

    func test_pendingDebitSum_zeroWhenNoDebits() {
        XCTAssertEqual(AvailableBalance.pendingDebitSum([tx(200, status: "pending")]), 0, accuracy: 0.001)
        XCTAssertEqual(AvailableBalance.pendingDebitSum([]), 0, accuracy: 0.001)
    }

    func test_pendingDebitSum_negativeWhenDebits() {
        XCTAssertEqual(AvailableBalance.pendingDebitSum([tx(-30, status: "pending"), tx(-5, status: "pending")]), -35, accuracy: 0.001)
    }

    // MARK: - Terminüberweisung (wie auf dem iPhone)

    private func vormerkung(_ betrag: Double, am tag: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: "2026-12-01", valueDate: tag, status: "pending", endToEndId: UUID().uuidString,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: String(format: "%.2f", betrag)),
            creditor: TransactionsResponse.Party(name: "Beispiel Vermieter", iban: nil, bic: nil), debtor: nil,
            remittanceInformation: ["Miete"], additionalInformation: nil, purposeCode: nil)
    }

    private func datum(_ s: String) -> Date {
        var k = DateComponents(); let t = s.split(separator: "-").compactMap { Int($0) }
        (k.year, k.month, k.day, k.hour) = (t[0], t[1], t[2], 12)
        return Calendar.current.date(from: k) ?? Date()
    }

    func test_terminueberweisungZaehltErstZurFaelligkeit() {
        let tx = [vormerkung(-10, am: "2026-12-23"), vormerkung(-500, am: "2027-01-15")]
        // Dienstag: nächster Banktag Mittwoch, alles ab Donnerstag ist geplant.
        XCTAssertEqual(AvailableBalance.pendingDebitSum(tx, stand: datum("2026-12-22")), -10, accuracy: 0.001)
        XCTAssertEqual(AvailableBalance.pendingDebitSum(tx, stand: datum("2026-12-22"), bis: datum("2027-01-20")), -510, accuracy: 0.001)
        XCTAssertEqual(AvailableBalance.pendingDebitSum(tx, stand: datum("2027-01-14")), -510, accuracy: 0.001)
    }

    /// Für eine vorgemerkte Kartenzahlung nennt die ING einen Buchungstag 14 Tage nach dem Kauf.
    func test_kartenzahlungStehtAmKauftagUndZaehltSofort() throws {
        func tx(_ status: TransactionStatus, iban: String? = nil) throws -> TransactionsResponse.Transaction {
            try XCTUnwrap(YaxiService.makeTransactionsResponse([
                Transaction(bookingDate: ISODate("2026-11-24"), valueDate: ISODate("2026-11-10"), status: status,
                            amount: .init(amount: -12.50, currency: "EUR"), creditor: Party(name: "Beispielmarkt", iban: iban)),
            ], session: nil, connectionData: nil).transactions?.first)
        }
        let karte = try tx(.pending)
        XCTAssertEqual(karte.bookingDate, "2026-11-10")
        XCTAssertEqual(AvailableBalance.pendingDebitSum([karte], stand: datum("2026-11-12")), -12.50, accuracy: 0.001)
        XCTAssertEqual(try tx(.pending, iban: "DE02120300000000202051").bookingDate, "2026-11-24", "eine Terminüberweisung behält ihren Tag")
        XCTAssertEqual(try tx(.booked).bookingDate, "2026-11-24", "gebucht ist gebucht")
    }

    // MARK: - Verfügbarer Betrag: Vorgemerktes steckt schon drin

    /// Gebuchter minus verfügbarer Stand ist auf den Cent das Vorgemerkte: Dann hat die Bank es schon abgezogen.
    func test_enthaltenNurWennDieLueckePasst() {
        let tx = [vormerkung(-10, am: "2026-12-23"), vormerkung(-500, am: "2027-01-15")], stand = datum("2026-12-22")
        XCTAssertTrue(AvailableBalance.enthalten(tx, luecke: 1000, stand: stand))
        XCTAssertFalse(AvailableBalance.enthalten(tx, luecke: nil, stand: stand), "die Bank nennt nur einen Stand")
        XCTAssertFalse(AvailableBalance.enthalten(tx, luecke: 0, stand: stand), "beide Stände sind gleich")
        XCTAssertFalse(AvailableBalance.enthalten(tx, luecke: 4200, stand: stand), "etwas anderes fehlt, das beweist nichts")
        XCTAssertFalse(AvailableBalance.enthalten([], luecke: 0, stand: stand))
        // Manche Banken rechnen auch den vorgemerkten Eingang schon ein.
        XCTAssertTrue(AvailableBalance.enthalten(tx + [vormerkung(4, am: "2026-12-23")], luecke: 600, stand: stand))
        XCTAssertTrue(AvailableBalance.enthalten(tx + [vormerkung(4, am: "2027-01-15")], luecke: 600, stand: stand), "auch einen mit späterem Datum")
    }

    func test_enthaltenesWirdNichtNochmalAbgezogen() {
        let tx = [vormerkung(-10, am: "2026-12-23"), vormerkung(-500, am: "2027-01-15")], stand = datum("2026-12-22")
        XCTAssertEqual(AvailableBalance.pendingDebitSum(tx, stand: stand, enthalten: true), 0, accuracy: 0.001)
        XCTAssertEqual(AvailableBalance.pendingDebitSum(tx, stand: stand, bis: datum("2027-01-20"), enthalten: true), -500, accuracy: 0.001)
        XCTAssertEqual(AvailableBalance.compute(adjustedBooked: 990, pendingTx: [vormerkung(-10, am: "2026-12-01")], enthalten: true), 990, accuracy: 0.001)
    }

    func test_lueckeGiltNurFuerDenLetztenAbruf() {
        let konto = "test-luecke"
        defer { UserDefaults.standard.removeObject(forKey: "simplebanking.saldoLuecke.\(konto)") }
        func antwort(gebucht: String?) -> BalancesResponse {
            func stand(_ s: String) -> BalancesResponse.Balance { .init(amount: s, currency: "EUR", balanceType: "x", creditLimitIncluded: false) }
            return BalancesResponse(ok: true, booked: stand("470.00"), gebucht: gebucht.map(stand), expected: nil, session: nil, connectionData: nil,
                                    error: nil, userMessage: nil, scaRequired: nil)
        }
        AvailableBalance.merkeLuecke(antwort(gebucht: "499.95"), slotId: konto)
        XCTAssertEqual(AvailableBalance.luecke(slotId: konto), 2995)
        AvailableBalance.merkeLuecke(antwort(gebucht: nil), slotId: konto)
        XCTAssertNil(AvailableBalance.luecke(slotId: konto))
    }

    /// Nur ein verfügbarer Stand kann verschweigen, was in ihm steckt. Nennt die Bank auch den gebuchten, ist es geklärt.
    func test_unklarerStand() {
        let konto = "test-unklar", tx = [vormerkung(-10, am: "2026-12-23")], stand = datum("2026-12-22")
        defer { ["saldoLuecke", "saldoart"].forEach { UserDefaults.standard.removeObject(forKey: "simplebanking.\($0).\(konto)") } }
        func unklar(_ art: String, dispo: Bool?, gebucht: String? = nil, _ b: [TransactionsResponse.Transaction]) -> Bool {
            func s(_ betrag: String, _ art: String) -> BalancesResponse.Balance { .init(amount: betrag, currency: "EUR", balanceType: art, creditLimitIncluded: dispo) }
            AvailableBalance.merkeLuecke(BalancesResponse(ok: true, booked: s("470.00", art), gebucht: gebucht.map { s($0, "Booked") }, expected: nil, session: nil,
                                                          connectionData: nil, error: nil, userMessage: nil, scaRequired: nil), slotId: konto)
            return AvailableBalance.unklar(b, slotId: konto, stand: stand)
        }
        XCTAssertFalse(unklar("Booked", dispo: nil, tx))
        XCTAssertTrue(unklar("Available", dispo: false, tx), "ist die Vormerkung schon abgezogen?")
        XCTAssertFalse(unklar("Available", dispo: false, []))
        XCTAssertTrue(unklar("Available", dispo: nil, []), "steckt ein Dispo drin?")
        XCTAssertFalse(unklar("Available", dispo: nil, gebucht: "470.00", tx), "beide Stände sind gleich")
        XCTAssertFalse(unklar("Available", dispo: nil, gebucht: "480.00", tx), "die Lücke ist genau die Vormerkung")
    }

    /// Mit einem Dispo unbekannter Höhe weiß niemand, was auf dem Konto liegt.
    func test_dispoOffen() {
        let konto = "test-dispo", schluessel = "simplebanking.bankReportsCreditLimitIncluded.\(konto)"
        defer { UserDefaults.standard.removeObject(forKey: schluessel) }
        var cfg = BankSlotSettings()
        XCTAssertFalse(AvailableBalance.dispoOffen(cfg, slotId: konto))
        UserDefaults.standard.set(true, forKey: schluessel)
        XCTAssertTrue(AvailableBalance.dispoOffen(cfg, slotId: konto))
        cfg.dispoLimit = 500
        XCTAssertFalse(AvailableBalance.dispoOffen(cfg, slotId: konto), "eingetragen ist er schon abgezogen")
    }

    func test_banktagUeberspringtWochenendeUndFeiertage() {
        XCTAssertEqual(Calendar.current.component(.day, from: Calendar.current.banktag(nach: datum("2026-12-18"))), 21, "Freitag → Montag")
        XCTAssertEqual(Calendar.current.component(.day, from: Calendar.current.banktag(nach: datum("2026-12-24"))), 28, "Weihnachten und Wochenende")
        // Karfreitag bis Ostermontag, auch im frühesten und spätesten März und April.
        let k = Calendar.current
        for ostern in ["2008-03-23", "2024-03-31", "2025-04-20", "2026-04-05", "2027-03-28", "2038-04-25"].map(datum) {
            let tage = [-3, -2, 1, 2].compactMap { k.date(byAdding: .day, value: $0, to: ostern) }
            XCTAssertEqual(tage.map(k.istBanktag), [true, false, false, true], "\(ostern)")
        }
        // Eine Bank, die am Wochenende bucht, behält den Kalendertag.
        XCTAssertEqual(Faelligkeit.buchungstag(datum("2026-12-20"), amWochenende: true, k), datum("2026-12-20"))
        XCTAssertEqual(Faelligkeit.buchungstag(datum("2026-12-20"), amWochenende: false, k), k.startOfDay(for: datum("2026-12-21")))
    }
}
