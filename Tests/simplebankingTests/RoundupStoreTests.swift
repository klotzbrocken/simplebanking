import XCTest
import GRDB
@testable import simplebanking

// Seit Aufrunden „glatt" schreibt niemand mehr in `roundup_*`. Bestandsdaten müssen beim
// Entfernen eines Kontos trotzdem weg, die Tabellen haben bewusst keine FK.
final class RoundupStoreTests: XCTestCase {

    private var testBankId: String = ""

    override func setUpWithError() throws {
        testBankId = "test-roundup-\(UUID().uuidString.lowercased().prefix(12))"
        try TransactionsDatabase.migrate(bankId: testBankId)
    }

    override func tearDownWithError() throws {
        try? TransactionsDatabase.deleteDatabaseFileIfExists(bankId: testBankId)
    }

    static func lege(slot: String, bankId: String) throws {
        try TransactionsDatabase.makeQueue(bankId: bankId).write { db in
            try db.execute(sql: """
                INSERT INTO roundup_entries VALUES (?, 'tx', '2026-05-25', 50, 100, '2026-05-25T00:00:00Z')
                """, arguments: [slot])
            try db.execute(sql: "INSERT INTO roundup_pots (slot_id, pot_date, amount_cents) VALUES (?, '2026-05-25', 50)",
                           arguments: [slot])
            try db.execute(sql: """
                INSERT INTO roundup_payouts VALUES (?, '2026-05-01', '2026-05-25', 50, '2026-05-25T00:00:00Z')
                """, arguments: [slot])
        }
    }

    static func zeilen(slot: String, bankId: String) throws -> Int {
        try TransactionsDatabase.makeQueue(bankId: bankId).read { db in
            try ["roundup_entries", "roundup_pots", "roundup_payouts"].reduce(0) { summe, tabelle in
                summe + (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(tabelle) WHERE slot_id = ?",
                                          arguments: [slot]) ?? 0)
            }
        }
    }

    func test_deleteForSlot_raeumtNurDiesesKonto() throws {
        try Self.lege(slot: "a", bankId: testBankId)
        try Self.lege(slot: "b", bankId: testBankId)

        try RoundupStore.deleteForSlot(slotId: "a", bankId: testBankId)

        XCTAssertEqual(try Self.zeilen(slot: "a", bankId: testBankId), 0)
        XCTAssertEqual(try Self.zeilen(slot: "b", bankId: testBankId), 3)
    }
}
