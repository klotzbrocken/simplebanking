import XCTest
import GRDB
@testable import simplebanking

// MARK: - TransactionsDatabase Regression Tests
//
// Diese Tests laufen gegen eine isolierte `bankId`, damit die Produktions-DB
// nie berührt wird und parallel laufende Tests sich nicht stören. tearDown
// räumt die DB-Datei + WAL/SHM wieder auf.

final class TransactionsDatabaseTests: XCTestCase {

    private var testBankId: String = ""

    override func setUpWithError() throws {
        testBankId = "test-\(UUID().uuidString.lowercased().prefix(12))"
    }

    override func tearDownWithError() throws {
        try? TransactionsDatabase.deleteDatabaseFileIfExists(bankId: testBankId)
    }

    // MARK: - markAllRead(slotIds:)

    /// Regression: `markAllRead(slotIds: [...])` darf nur Buchungen in den
    /// angegebenen Slots als gelesen markieren. Der „Alle gelesen"-Footer in
    /// der Single-Account-Ansicht darf keine Buchungen anderer Slots berühren.
    func test_regression_markAllRead_limitedToSlotIds_doesNotTouchOtherSlots() throws {
        let txA = makeTx(endToEndId: "ete-a", merchant: "MerchantA", amount: -10.0)
        let txB = makeTx(endToEndId: "ete-b", merchant: "MerchantB", amount: -20.0)
        let fpA = TransactionRecord.fingerprint(for: txA)
        let fpB = TransactionRecord.fingerprint(for: txB)

        TransactionsDatabase.activeSlotId = "slot-a"
        try TransactionsDatabase.upsert(transactions: [txA], bankId: testBankId)

        TransactionsDatabase.activeSlotId = "slot-b"
        try TransactionsDatabase.upsert(transactions: [txB], bankId: testBankId)

        // Sanity: beide Tx sind nach upsert als unread markiert.
        let before = try TransactionsDatabase.loadEnrichmentData(bankId: testBankId)
        XCTAssertEqual(before[TxEnrichmentKey.make(slotId: "slot-a", txID: fpA)]?.isUnread, true)
        XCTAssertEqual(before[TxEnrichmentKey.make(slotId: "slot-b", txID: fpB)]?.isUnread, true)

        // Akt: nur Slot A gelesen markieren.
        try TransactionsDatabase.markAllRead(bankId: testBankId, slotIds: ["slot-a"])

        let after = try TransactionsDatabase.loadEnrichmentData(bankId: testBankId)
        XCTAssertNil(after[TxEnrichmentKey.make(slotId: "slot-a", txID: fpA)],
            "Slot A muss nach markAllRead(slotIds: [slot-a]) aus Enrichment verschwinden (is_unread=0, keine Notes).")
        XCTAssertEqual(after[TxEnrichmentKey.make(slotId: "slot-b", txID: fpB)]?.isUnread, true,
            "Slot B darf vom Slot-A-Filter nicht beeinflusst werden.")
    }

    // MARK: - Gleiche Buchungen im selben Abruf (Audit 09/2026, Befund 3)

    /// Zwei identische Buchungen — gleicher Tag, Betrag, Text, ohne End-to-End-ID — haben
    /// denselben Fingerprint. Bis 2.0.3 fiel die zweite per ON CONFLICT auf die erste.
    /// Jetzt bleiben beide; die erste behält exakt ihre bisherige ID.
    func test_gleicheBuchungenImSelbenAbruf_bleibenGetrennt() throws {
        let kaffee1 = makeTx(endToEndId: "", merchant: "Kaffeeautomat", amount: -2.50)
        let kaffee2 = makeTx(endToEndId: "", merchant: "Kaffeeautomat", amount: -2.50)
        let fp = TransactionRecord.fingerprint(for: kaffee1)
        XCTAssertEqual(fp, TransactionRecord.fingerprint(for: kaffee2), "Vorbedingung: gleicher Fingerprint")

        TransactionsDatabase.activeSlotId = "slot-a"
        try TransactionsDatabase.upsert(transactions: [kaffee1, kaffee2], bankId: testBankId)

        let ids = try TransactionsDatabase.allTxIds(slotId: "slot-a", bankId: testBankId).sorted()
        XCTAssertEqual(ids, [fp, fp + "#2"].sorted())

        // Zweiter Abruf mit denselben Buchungen: keine dritte Zeile.
        try TransactionsDatabase.upsert(transactions: [kaffee1, kaffee2], bankId: testBankId)
        XCTAssertEqual(try TransactionsDatabase.allTxIds(slotId: "slot-a", bankId: testBankId).count, 2)
    }

    // MARK: - Vormerkungen (Audit 09/2026, Befund 4)

    /// Ein erfolgreicher Live-Abruf ohne Buchungen räumt Vormerkungen auf; ein Datei-Import
    /// lässt sie in Ruhe.
    func test_pendingBereinigung_liveLeerLoescht_importLaesstStehen() throws {
        var vormerkung = makeTx(endToEndId: "pend-1", merchant: "Tanke", amount: -40.0)
        vormerkung = TransactionsResponse.Transaction(
            bookingDate: vormerkung.bookingDate, valueDate: vormerkung.valueDate, status: "pending",
            endToEndId: vormerkung.endToEndId, amount: vormerkung.amount, creditor: vormerkung.creditor,
            debtor: vormerkung.debtor, remittanceInformation: vormerkung.remittanceInformation,
            additionalInformation: vormerkung.additionalInformation, purposeCode: nil)
        TransactionsDatabase.activeSlotId = "slot-a"
        try TransactionsDatabase.upsert(transactions: [vormerkung], bankId: testBankId)
        XCTAssertEqual(try TransactionsDatabase.allTxIds(slotId: "slot-a", bankId: testBankId).count, 1)

        // Datei-Import ohne die Vormerkung: bleibt stehen.
        let importiert = makeTx(endToEndId: "ofx-1", merchant: "Baecker", amount: -3.0)
        try TransactionsDatabase.upsert(transactions: [importiert], bankId: testBankId, purgeStalePending: false)
        XCTAssertEqual(try TransactionsDatabase.allTxIds(slotId: "slot-a", bankId: testBankId).count, 2)

        // Erfolgreicher Live-Abruf ohne eine einzige Buchung: Vormerkung weg, Rest bleibt.
        try TransactionsDatabase.purgeAllPending(slotId: "slot-a", bankId: testBankId)
        let rest = try TransactionsDatabase.allTxIds(slotId: "slot-a", bankId: testBankId)
        XCTAssertEqual(rest, [TransactionRecord.fingerprint(for: importiert)])
    }

    // MARK: - Abruf im Hintergrund (`sb refresh`)

    private func buchung(_ text: String, tag: String, status: String = "booked") -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: tag, valueDate: tag, status: status, endToEndId: nil,
            amount: .init(currency: "EUR", amount: "-12.00"),
            creditor: .init(name: text, iban: nil, bic: nil), debtor: nil,
            remittanceInformation: [text], additionalInformation: nil, purposeCode: nil)
    }

    /// Aus der Vormerkung wird eine Buchung mit neuem Schlüssel. Sie darf nicht doppelt
    /// dastehen, und eine Vormerkung von vor dem Zeitraum darf nicht verschwinden.
    func test_kurzerAbruf_raeumtVormerkungenNurImZeitraum() throws {
        let alt = buchung("Hotel", tag: "2026-03-01", status: "pending")
        let offen = buchung("Tanke", tag: "2026-04-01", status: "pending")
        try TransactionsDatabase.upsert(transactions: [alt, offen], slotId: "s", bankId: testBankId)

        let gebucht = buchung("Tanke", tag: "2026-04-02")
        try TransactionsDatabase.upsert(transactions: [gebucht], slotId: "s", bankId: testBankId,
                                        purgeStalePending: true, purgeAb: "2026-03-28")
        XCTAssertEqual(Set(try TransactionsDatabase.allTxIds(slotId: "s", bankId: testBankId)),
                       [TransactionRecord.fingerprint(for: alt), TransactionRecord.fingerprint(for: gebucht)])
    }

    func test_abrufBeginn_schliesstLuecken() throws {
        func beginn() throws -> String {
            try TransactionsDatabase.abrufBeginn(slotId: "s", vor7Tagen: "2026-04-23", fenster: "2026-03-01",
                                                 bankId: testBankId)
        }
        XCTAssertEqual(try beginn(), "2026-03-01", "leeres Konto: ganzer Zeitraum")
        try TransactionsDatabase.upsert(transactions: [buchung("A", tag: "2026-01-05")], slotId: "s", bankId: testBankId)
        XCTAssertEqual(try beginn(), "2026-03-01", "lange Pause: nicht weiter als die Umsatzliste")
        try TransactionsDatabase.upsert(transactions: [buchung("B", tag: "2026-04-10")], slotId: "s", bankId: testBankId)
        XCTAssertEqual(try beginn(), "2026-04-10", "kurze Pause: ab der letzten Buchung")
        try TransactionsDatabase.upsert(transactions: [buchung("T", tag: "2026-05-20", status: "pending")], slotId: "s", bankId: testBankId)
        XCTAssertEqual(try beginn(), "2026-04-10", "eine Vormerkung für später verkürzt den Abruf nicht")
        try TransactionsDatabase.upsert(transactions: [buchung("C", tag: "2026-04-29")], slotId: "s", bankId: testBankId)
        XCTAssertEqual(try beginn(), "2026-04-23", "aktueller Stand: sieben Tage")
    }

    // MARK: - Mehrere Programme, eine Datei

    /// Bis 2.5.2 gab die App sofort auf, wenn `sb`, MCP oder Widget gerade schrieben.
    func test_wartetAufEinenAnderenSchreiber() throws {
        try TransactionsDatabase.migrate(bankId: testBankId)
        let anderer = try DatabaseQueue(path: TransactionsDatabase.databaseURL(bankId: testBankId).path)
        let gesperrt = expectation(description: "Sperre steht")
        let fertig = expectation(description: "Sperre weg")
        DispatchQueue.global().async {
            try? anderer.writeWithoutTransaction { db in
                try db.execute(sql: "BEGIN IMMEDIATE")
                gesperrt.fulfill()
                Thread.sleep(forTimeInterval: 0.5)
                try db.execute(sql: "COMMIT")
            }
            fertig.fulfill()
        }
        wait(for: [gesperrt], timeout: 5)
        XCTAssertNoThrow(try TransactionsDatabase.upsert(transactions: [buchung("A", tag: "2026-04-01")],
                                                         slotId: "s", bankId: testBankId))
        wait(for: [fertig], timeout: 5)
        XCTAssertEqual(try TransactionsDatabase.allTxIds(slotId: "s", bankId: testBankId).count, 1)
    }

    // MARK: - Enrichment-Key (Composite (slot_id, tx_id))

    /// Regression: gleiche `tx_id` in verschiedenen Slots muss getrennte
    /// Enrichment-Keys ergeben. Vor Migration v19 hätte das slot-übergreifend
    /// gemischt — Reminder/Notes eines Kontos wären auf ein anderes Konto
    /// übergelaufen.
    func test_regression_loadEnrichmentData_sameTxIdDifferentSlots_keysSeparately() throws {
        // Identische Eingaben → identischer `fingerprint` → gleicher tx_id,
        // in zwei verschiedenen Slots eingetragen.
        let tx = makeTx(endToEndId: "ete-shared-42", merchant: "SharedMerchant", amount: -99.0)
        let sharedId = TransactionRecord.fingerprint(for: tx)

        TransactionsDatabase.activeSlotId = "slot-a"
        try TransactionsDatabase.upsert(transactions: [tx], bankId: testBankId)

        TransactionsDatabase.activeSlotId = "slot-b"
        try TransactionsDatabase.upsert(transactions: [tx], bankId: testBankId)

        // Unterschiedliche Enrichment-Profile pro Slot setzen:
        //  Slot A: Reminder gesetzt, als read markiert
        //  Slot B: kein Reminder, unread bleibt
        try TransactionsDatabase.setReminderId(
            txID: sharedId, slotId: "slot-a", bankId: testBankId, reminderId: "ek-reminder-A"
        )
        try TransactionsDatabase.setUnread(
            txID: sharedId, slotId: "slot-a", bankId: testBankId, value: false
        )

        let enrichment = try TransactionsDatabase.loadEnrichmentData(bankId: testBankId)

        let keyA = TxEnrichmentKey.make(slotId: "slot-a", txID: sharedId)
        let keyB = TxEnrichmentKey.make(slotId: "slot-b", txID: sharedId)

        XCTAssertNotEqual(keyA, keyB,
            "Enrichment-Keys müssen slot-disjunkt sein.")
        XCTAssertEqual(enrichment[keyA]?.reminderId, "ek-reminder-A",
            "Slot A muss den gesetzten Reminder behalten.")
        XCTAssertEqual(enrichment[keyA]?.isUnread, false,
            "Slot A wurde explizit auf read gesetzt.")
        XCTAssertEqual(enrichment[keyB]?.isUnread, true,
            "Slot B darf von der Slot-A-Manipulation unberührt bleiben.")
        XCTAssertNil(enrichment[keyB]?.reminderId,
            "Slot B darf den Reminder von Slot A NICHT bekommen — sonst würde Composite-PK-Semantik brechen.")
    }

    // MARK: - Migration v21: ON DELETE CASCADE für transaction_attachments

    /// Schützt P2.16-Fix: wenn eine transactions-Row gelöscht wird, müssen
    /// alle zugehörigen transaction_attachments-Rows automatisch mitgelöscht
    /// werden. Vor v21 blieben sie als Orphans liegen, weil keine FK constraint
    /// definiert war.
    func test_regression_attachments_cascadeOnTransactionDelete() throws {
        let tx = makeTx(endToEndId: "ete-cascade", merchant: "M", amount: -10.0)
        let txID = TransactionRecord.fingerprint(for: tx)
        let slotId = "slot-cascade"

        TransactionsDatabase.activeSlotId = slotId
        try TransactionsDatabase.upsert(transactions: [tx], bankId: testBankId)

        // Direkter DB-Zugriff (umgeht den public deleteTransactions, der eigene
        // attachment-cleanup macht und damit die Cascade maskieren würde).
        let dbURL = try TransactionsDatabase.databaseURL(bankId: testBankId)
        var config = Configuration()
        // PRAGMA foreign_keys = ON pro Connection — sonst ignoriert SQLite die FK.
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        let queue = try DatabaseQueue(path: dbURL.path, configuration: config)

        // Attachment direkt einfügen (kein File-Copy nötig — wir testen die DB).
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO transaction_attachments
                    (id, tx_id, slot_id, bank_id, filename, mime_type, file_size, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: ["att-1", txID, slotId, testBankId,
                                 "receipt.pdf", "application/pdf", 1024,
                                 ISO8601DateFormatter().string(from: Date())])
        }

        // Sanity: attachment ist da.
        let countBefore = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transaction_attachments WHERE id = 'att-1'") ?? -1
        }
        XCTAssertEqual(countBefore, 1, "Attachment muss nach INSERT existieren")

        // Tx direkt löschen (ohne den public-API-cleanup-Pfad).
        try queue.write { db in
            try db.execute(sql: "DELETE FROM transactions WHERE tx_id = ? AND slot_id = ?",
                           arguments: [txID, slotId])
        }

        // Cascade muss das Attachment automatisch entfernt haben.
        let countAfter = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transaction_attachments WHERE id = 'att-1'") ?? -1
        }
        XCTAssertEqual(countAfter, 0,
            "ON DELETE CASCADE muss das Attachment löschen wenn die referenzierte Tx weg ist (v21 fix).")
    }

    /// Schema-Validierung: die FK constraint existiert tatsächlich auf der
    /// Tabelle nach Migration v21. Schützt gegen Schema-Drift wenn jemand
    /// die Migration umschreibt und vergisst die FK.
    func test_regression_attachments_haveForeignKeyConstraint() throws {
        // Migration triggern via einer beliebigen public method.
        TransactionsDatabase.activeSlotId = "slot-fk"
        try TransactionsDatabase.upsert(transactions:
            [makeTx(endToEndId: "ete-fk", merchant: "M", amount: -1.0)],
            bankId: testBankId)

        let dbURL = try TransactionsDatabase.databaseURL(bankId: testBankId)
        let queue = try DatabaseQueue(path: dbURL.path)

        let fkInfo: [(table: String, onDelete: String)] = try queue.read { db in
            let rows = try Row.fetchAll(db, sql: "PRAGMA foreign_key_list(transaction_attachments)")
            return rows.map { ($0["table"], $0["on_delete"]) }
        }
        XCTAssertFalse(fkInfo.isEmpty,
            "transaction_attachments muss eine FK constraint haben (v21).")
        XCTAssertTrue(fkInfo.contains { $0.table == "transactions" && $0.onDelete == "CASCADE" },
            "Die FK muss auf transactions zeigen mit ON DELETE CASCADE.")
    }

    // MARK: - Helpers

    // MARK: - Slot-Löschung räumt Roundup-Tabellen (P2)

    func test_deleteTransactions_wipesRoundupTablesForSlot() throws {
        try TransactionsDatabase.migrate(bankId: testBankId)
        try RoundupStoreTests.lege(slot: "slot-a", bankId: testBankId)
        try RoundupStoreTests.lege(slot: "slot-b", bankId: testBankId)

        try TransactionsDatabase.deleteTransactions(forSlotId: "slot-a", bankId: testBankId)

        XCTAssertEqual(try RoundupStoreTests.zeilen(slot: "slot-a", bankId: testBankId), 0)
        XCTAssertEqual(try RoundupStoreTests.zeilen(slot: "slot-b", bankId: testBankId), 3)
    }


    /// Aus einem Audit, 29.09.2026: Der Suffix `#2` blieb beim Laden auf der Strecke, und
    /// damit waren die Anreicherungsspalten der zweiten Zeile unerreichbar — nicht
    /// schreibbar, nicht lesbar. Der Test darüber belegte nur, dass der Suffix beim
    /// Speichern entsteht. Dieser hier geht den ganzen Weg.
    func test_notizAnDerZweitenGleichenBuchung_bleibtDort() throws {
        let kaffee1 = makeTx(endToEndId: "", merchant: "Kaffeeautomat", amount: -2.50)
        let kaffee2 = makeTx(endToEndId: "", merchant: "Kaffeeautomat", amount: -2.50)
        let fp = TransactionRecord.fingerprint(for: kaffee1)

        TransactionsDatabase.activeSlotId = "slot-a"
        try TransactionsDatabase.upsert(transactions: [kaffee1, kaffee2], bankId: testBankId)

        // Laden — erst hier bekommen die Buchungen ihren Zeilenschlüssel.
        let geladen = try TransactionsDatabase.loadAllTransactions(bankId: testBankId)
            .filter { $0.slotId == "slot-a" }
            .compactMap { $0.toTransaction() }
        XCTAssertEqual(geladen.count, 2)
        let schluessel = geladen.map(\.anreicherungsSchluessel).sorted()
        XCTAssertEqual(schluessel, [fp, fp + "#2"].sorted(),
                       "beide Zeilen müssen ihren eigenen Schlüssel mitbringen")

        // Notiz an die zweite Zeile.
        let zweite = try XCTUnwrap(geladen.first { $0.anreicherungsSchluessel == fp + "#2" })
        try TransactionsDatabase.saveNote(txID: zweite.anreicherungsSchluessel, slotId: "slot-a",
                                          note: "zweiter Kaffee", bankId: testBankId)

        let anreicherung = try TransactionsDatabase.loadEnrichmentData(bankId: testBankId)
        XCTAssertEqual(anreicherung[TxEnrichmentKey.make(slotId: "slot-a", txID: fp + "#2")]?.note,
                       "zweiter Kaffee")
        XCTAssertNil(anreicherung[TxEnrichmentKey.make(slotId: "slot-a", txID: fp)]?.note,
                     "die erste Buchung darf die Notiz der zweiten nicht tragen")
    }

    private func makeTx(endToEndId: String, merchant: String, amount: Double)
        -> TransactionsResponse.Transaction
    {
        let amt = TransactionsResponse.Amount(
            currency: "EUR",
            amount: String(format: "%.2f", amount)
        )
        let party = TransactionsResponse.Party(name: merchant, iban: nil, bic: nil)
        return TransactionsResponse.Transaction(
            bookingDate: "2026-04-01",
            valueDate: "2026-04-01",
            status: "booked",
            endToEndId: endToEndId,
            amount: amt,
            creditor: amount < 0 ? party : nil,
            debtor:  amount > 0 ? party : nil,
            remittanceInformation: [merchant],
            additionalInformation: merchant,
            purposeCode: nil
        )
    }
}
