import Foundation
import GRDB

/// Reste des ersten Aufrundens (Töpfe je Tag, bis 2.5). Seit dem Aufrunden „glatt" schreibt
/// niemand mehr in `roundup_*`; die Tabellen bleiben, weil Migrationen nur angehängt werden.
/// Übrig ist das Aufräumen beim Entfernen eines Kontos.
enum RoundupStore {

    /// v22/v23 haben bewusst keine FK zu `transactions`, also separat löschen.
    static func deleteForSlot(slotId: String, bankId: String = "primary") throws {
        let queue = try TransactionsDatabase.makeQueue(bankId: bankId)
        try queue.write { db in
            try db.execute(sql: "DELETE FROM roundup_entries WHERE slot_id = ?", arguments: [slotId])
            try db.execute(sql: "DELETE FROM roundup_pots WHERE slot_id = ?", arguments: [slotId])
            try db.execute(sql: "DELETE FROM roundup_payouts WHERE slot_id = ?", arguments: [slotId])
        }
    }
}
