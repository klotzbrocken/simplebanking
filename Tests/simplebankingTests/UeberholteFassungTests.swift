import XCTest
@testable import simplebanking

// MARK: - Gemeldet am 28.11.2026 (Volksbank)
//
// Die Kontoführungsgebühr stand zweimal da: gleiche Bankreferenz, gleicher Betrag, gleiche
// Daten, aber einer der beiden Datensätze trug einen verstümmelten Verwendungszweck. Alle
// Werte hier sind erfunden. Der Text steckt im Fingerprint, also zwei Zeilen; `upsert` löschte nie.

final class UeberholteFassungTests: XCTestCase {

    private var bankId = ""
    private let slot = "legacy"

    override func setUpWithError() throws {
        bankId = "test-fassung-\(UUID().uuidString.lowercased().prefix(12))"
    }

    override func tearDownWithError() throws {
        try? TransactionsDatabase.deleteDatabaseFileIfExists(bankId: bankId)
    }

    private func abschluss(_ zweck: String, ref: String? = "2026013100000000001",
                           betrag: String = "-5.00") -> TransactionsResponse.Transaction {
        var tx = TransactionsResponse.Transaction(
            bookingDate: "2026-01-30", valueDate: "2026-01-31", status: "booked",
            endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: betrag),
            creditor: nil,
            debtor: TransactionsResponse.Party(name: "Kontoinhaber", iban: nil, bic: nil),
            remittanceInformation: [zweck], additionalInformation: "Abschluss", purposeCode: nil)
        tx.accountServicerReference = ref
        return tx
    }

    private func zeilen() throws -> [TransactionsResponse.Transaction] {
        try TransactionsDatabase.loadUnifiedTransactions(slots: [slot], days: 3650, bankId: bankId)
    }

    private let kaputt = "Abschluss per 31.01.2020 Saldo Rechnungsabschluss per 20.20.3101"
    private let richtig = "Abschluss per 31.01.2026 Entgelte: - 5,00"

    func test_dieGeradeGelieferteFassungErsetztDieAlte() throws {
        try TransactionsDatabase.upsert(transactions: [abschluss(kaputt)], slotId: slot, bankId: bankId)
        try TransactionsDatabase.upsert(transactions: [abschluss(richtig)], slotId: slot, bankId: bankId)

        let alle = try zeilen()
        XCTAssertEqual(alle.count, 1)
        XCTAssertEqual(alle.first?.remittanceInformation, [richtig])
    }

    func test_zweiImSelbenAbrufBleibenBeide() throws {
        try TransactionsDatabase.upsert(transactions: [abschluss(kaputt), abschluss(richtig)],
                                        slotId: slot, bankId: bankId)
        XCTAssertEqual(try zeilen().count, 2, "Was die Bank jetzt liefert, ist nie überholt.")
    }

    func test_platzhalterReferenzVerbindetNichts() throws {
        try TransactionsDatabase.upsert(transactions: [abschluss(kaputt, ref: "NONREF")], slotId: slot, bankId: bankId)
        try TransactionsDatabase.upsert(transactions: [abschluss(richtig, ref: "NONREF")], slotId: slot, bankId: bankId)
        XCTAssertEqual(try zeilen().count, 2)
    }

    func test_andererBetragIstEineAndereBuchung() throws {
        try TransactionsDatabase.upsert(transactions: [abschluss(kaputt, betrag: "-9.90")], slotId: slot, bankId: bankId)
        try TransactionsDatabase.upsert(transactions: [abschluss(richtig)], slotId: slot, bankId: bankId)
        XCTAssertEqual(try zeilen().count, 2)
    }

    func test_eineNotizSchuetztDieZeile() throws {
        let alt = abschluss(kaputt)
        try TransactionsDatabase.upsert(transactions: [alt], slotId: slot, bankId: bankId)
        try TransactionsDatabase.saveNote(txID: TransactionRecord.fingerprint(for: alt), slotId: slot,
                                          note: "geprüft", bankId: bankId)
        try TransactionsDatabase.upsert(transactions: [abschluss(richtig)], slotId: slot, bankId: bankId)
        XCTAssertEqual(try zeilen().count, 2)
    }

    /// Fehler K6: Notiz und Beleg schützten die Zeile, die selbst gewählte Kategorie und der korrigierte Händler nicht.
    func test_eigeneKategorieUndEigenerHaendlerSchuetzenDieZeile() throws {
        let alt = abschluss(kaputt), id = TransactionRecord.fingerprint(for: alt)
        try TransactionsDatabase.upsert(transactions: [alt], slotId: slot, bankId: bankId)
        TransactionCategorizer.saveOverride(txID: id, slotId: slot, category: .freizeit)
        defer { TransactionCategorizer.removeOverride(txID: id, slotId: slot) }
        try TransactionsDatabase.upsert(transactions: [abschluss(richtig)], slotId: slot, bankId: bankId)
        XCTAssertEqual(try zeilen().count, 2)

        let zwei = abschluss(kaputt, betrag: "-5.50"), id2 = TransactionRecord.fingerprint(for: zwei)
        try TransactionsDatabase.upsert(transactions: [zwei], slotId: slot, bankId: bankId)
        MerchantResolver.saveOverride(txID: id2, slotId: slot, merchant: "Hausbank")
        defer { MerchantResolver.removeOverride(txID: id2, slotId: slot) }
        try TransactionsDatabase.upsert(transactions: [abschluss(richtig, betrag: "-5.50")], slotId: slot, bankId: bankId)
        XCTAssertEqual(try zeilen().count, 4)
    }
}
