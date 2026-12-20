import Foundation
import GRDB

// MARK: - Transaction Enrichment

/// Composite-Key `slotId|txID` für das Enrichment-Dictionary. Nach dem Composite-PK-
/// Upgrade (Migration v19) kann derselbe `tx_id`-Fingerprint in mehreren Slots
/// existieren; reines tx_id-Keying würde Notes/Reminder/etc. slot-übergreifend mischen.
enum TxEnrichmentKey {
    static func make(slotId: String, txID: String) -> String {
        "\(slotId)|\(txID)"
    }
}

struct TxEnrichment {
    var note: String?
    var attachmentCount: Int
    var isUnread: Bool
    var isFlagged: Bool
    var reminderId: String?

    init(note: String? = nil, attachmentCount: Int = 0, isUnread: Bool = false, isFlagged: Bool = false, reminderId: String? = nil) {
        self.note = note
        self.attachmentCount = attachmentCount
        self.isUnread = isUnread
        self.isFlagged = isFlagged
        self.reminderId = reminderId
    }
}

// MARK: - Attachment Info

struct AttachmentInfo: Identifiable {
    let id: String       // UUID string
    let txID: String
    let bankId: String
    let filename: String
    let mimeType: String
    let fileSize: Int64
    let createdAt: String
}

enum TransactionsDatabase {

    // MARK: - Active slot ID (set by BalanceBar when switching accounts)

    private static let _slotLock = NSLock()
    nonisolated(unsafe) private static var _activeSlotId: String = "legacy"
    static var activeSlotId: String {
        get { _slotLock.lock(); defer { _slotLock.unlock() }; return _activeSlotId }
        set { _slotLock.lock(); defer { _slotLock.unlock() }; _activeSlotId = newValue }
    }
    private static let isoDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_transactions") { db in
            try db.execute(sql: """
                CREATE TABLE transactions (
                    tx_id TEXT PRIMARY KEY,
                    end_to_end_id TEXT,
                    datum TEXT NOT NULL,
                    buchungsdatum TEXT NOT NULL,
                    betrag REAL NOT NULL,
                    waehrung TEXT NOT NULL DEFAULT 'EUR',
                    empfaenger TEXT,
                    absender TEXT,
                    iban TEXT,
                    verwendungszweck TEXT,
                    kategorie TEXT,
                    additional_information TEXT,
                    raw_json TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                )
                """)

            try db.execute(sql: "CREATE INDEX idx_transactions_datum ON transactions(datum DESC)")
            try db.execute(sql: "CREATE INDEX idx_transactions_empfaenger ON transactions(empfaenger)")
            try db.execute(sql: "CREATE INDEX idx_transactions_end_to_end_id ON transactions(end_to_end_id)")
        }
        migrator.registerMigration("v2_effective_merchant") { db in
            try addColumnIfMissing(db, table: "transactions", column: "effective_merchant", definition: "TEXT NOT NULL DEFAULT ''")
            try addColumnIfMissing(db, table: "transactions", column: "normalized_merchant", definition: "TEXT NOT NULL DEFAULT ''")
            try addColumnIfMissing(db, table: "transactions", column: "merchant_source", definition: "TEXT NOT NULL DEFAULT 'unknown'")
            try addColumnIfMissing(db, table: "transactions", column: "merchant_confidence", definition: "REAL NOT NULL DEFAULT 0")
            try addColumnIfMissing(db, table: "transactions", column: "search_text", definition: "TEXT NOT NULL DEFAULT ''")

            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_transactions_effective_merchant ON transactions(effective_merchant)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_transactions_normalized_merchant ON transactions(normalized_merchant)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_transactions_search_text ON transactions(search_text)")

            try backfillMerchantColumns(db: db)
        }
        migrator.registerMigration("v3_effective_merchant_recompute") { db in
            try backfillMerchantColumns(db: db)
        }
        migrator.registerMigration("v4_category_labels") { db in
            try backfillCategoryColumn(db: db)
        }
        migrator.registerMigration("v5_enrichment") { db in
            try addColumnIfMissing(db, table: "transactions", column: "user_note", definition: "TEXT")
            try addColumnIfMissing(db, table: "transactions", column: "attachment_count", definition: "INTEGER NOT NULL DEFAULT 0")
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS transaction_attachments (
                    id TEXT PRIMARY KEY,
                    tx_id TEXT NOT NULL,
                    bank_id TEXT NOT NULL,
                    filename TEXT NOT NULL,
                    mime_type TEXT NOT NULL DEFAULT '',
                    file_size INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL
                )
                """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_attachments_tx_id ON transaction_attachments(tx_id)")
        }
        migrator.registerMigration("v6_slot_id") { db in
            try addColumnIfMissing(db, table: "transactions", column: "slot_id", definition: "TEXT NOT NULL DEFAULT 'legacy'")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_transactions_slot_id ON transactions(slot_id)")
        }
        migrator.registerMigration("v7_repair_slot_id") { db in
            // Repair: transactions accidentally stamped with a temporary UUID slot_id
            // (can happen if a refresh task was in-flight when the add-account wizard set activeSlotId).
            // All single-account installs should have slot_id = 'legacy'.
            try db.execute(sql: "UPDATE transactions SET slot_id = 'legacy' WHERE slot_id != 'legacy'")
        }
        migrator.registerMigration("v8_status") { db in
            // Store transaction status so we can distinguish pending from booked rows
            // and purge stale pending entries after each refresh.
            try addColumnIfMissing(db, table: "transactions", column: "status", definition: "TEXT NOT NULL DEFAULT 'booked'")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_transactions_status ON transactions(status)")
        }
        migrator.registerMigration("v9_dedup_fingerprint") { db in
            // Cleanup: a previous version temporarily removed bookingDate from the
            // fingerprint, causing every transaction to get a second DB row on the
            // next refresh.  Keep the row with the latest updated_at per slot and
            // de-duplicate on (slot_id, betrag, datum, buchungsdatum, empfaenger,
            // absender, verwendungszweck) — enough to identify the same real-world tx.
            try db.execute(sql: """
                DELETE FROM transactions
                WHERE rowid NOT IN (
                    SELECT MAX(rowid)
                    FROM transactions
                    GROUP BY slot_id, betrag, datum, buchungsdatum,
                             COALESCE(empfaenger, ''), COALESCE(absender, ''),
                             COALESCE(verwendungszweck, '')
                )
                """)
        }
        migrator.registerMigration("v10_reset_fingerprint") { db in
            // v9 kept the wrong-fingerprint rows (inserted after bookingDate was removed).
            // The reverted fingerprint now generates different tx_ids → doubles again on
            // every refresh.  Simplest fix: wipe all rows; next refresh re-populates
            // with the correct fingerprint.  User notes are lost but categories are
            // re-applied automatically by TransactionCategorizer.
            try db.execute(sql: "DELETE FROM transactions")
        }
        migrator.registerMigration("v11_recompute_merchant_aliases") { db in
            // Re-resolve all stored merchant names with the extended alias list.
            try backfillMerchantColumns(db: db)
        }
        migrator.registerMigration("v12_merchant_logos") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS merchant_logos (
                    key TEXT PRIMARY KEY NOT NULL,
                    data BLOB NOT NULL,
                    fetched_at TEXT NOT NULL DEFAULT (datetime('now'))
                )
            """)
        }
        migrator.registerMigration("v13_transaction_logos") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS transaction_logos (
                    tx_id TEXT PRIMARY KEY NOT NULL,
                    data BLOB NOT NULL,
                    created_at TEXT NOT NULL DEFAULT (datetime('now'))
                )
            """)
        }
        migrator.registerMigration("v14_merchant_custom_logos") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS merchant_custom_logos (
                    merchant_key TEXT PRIMARY KEY NOT NULL,
                    data BLOB NOT NULL,
                    created_at TEXT NOT NULL DEFAULT (datetime('now'))
                )
            """)
        }
        migrator.registerMigration("v15_swipe_flags") { db in
            try addColumnIfMissing(db, table: "transactions", column: "is_unread", definition: "INTEGER NOT NULL DEFAULT 0")
            try addColumnIfMissing(db, table: "transactions", column: "is_flagged", definition: "INTEGER NOT NULL DEFAULT 0")
        }
        migrator.registerMigration("v16_reminder_ek_id") { db in
            try addColumnIfMissing(db, table: "transactions", column: "reminder_ek_id", definition: "TEXT")
        }
        migrator.registerMigration("v17_date_fix_wipe") { db in
            // The 1.3.8 timezone fix changed how bookingDate strings are generated.
            // Since tx_id (fingerprint) includes bookingDate, every existing row
            // now has the wrong tx_id and new fetches create duplicates. Wipe all
            // transactions so the next refresh re-populates cleanly. Enrichment
            // on the transactions table (flagged, notes, reminders) is lost — but
            // users of 1.3.7 are mostly on a fresh setup, so the tradeoff is fine.
            try db.execute(sql: "DELETE FROM transactions")
        }
        migrator.registerMigration("v18_flagged_heal") { db in
            // is_flagged is no longer read or written by the app — reminder_ek_id
            // is the single source of truth for "has a reminder". One-time cleanup
            // so any ghost flag (reminder removed, but flag stayed true due to the
            // old asymmetric remove path) is cleared. The column itself stays for
            // schema stability; it can be dropped in a later version if needed.
            try db.execute(sql: "UPDATE transactions SET is_flagged = 0 WHERE reminder_ek_id IS NULL")
        }
        migrator.registerMigration("v19_composite_pk_slot_id") { db in
            // P1-Fix: `tx_id` war Single-Key PRIMARY KEY, aber die DB speichert mehrere
            // Slots gleichzeitig. Bei identischem Fingerprint auf verschiedenen Slots
            // (Geldtransfer zwischen eigenen Konten, identische Lastschriften in Familien-
            // Slots) kollidierten Records — der spätere Upsert überschrieb die Buchung
            // des anderen Slots. slot_id in die PRIMARY-Key-Constraint einzubeziehen
            // macht den Scope pro Slot eindeutig.
            //
            // SQLite erlaubt nicht `ALTER TABLE ... ADD PRIMARY KEY`, daher Tabelle neu
            // bauen + Daten kopieren. Abhängige Tabellen (transaction_attachments) nutzen
            // nur `tx_id` und brauchen keine Schema-Änderung.
            try db.execute(sql: """
                CREATE TABLE transactions_new (
                    tx_id TEXT NOT NULL,
                    end_to_end_id TEXT,
                    datum TEXT NOT NULL,
                    buchungsdatum TEXT NOT NULL,
                    betrag REAL NOT NULL,
                    waehrung TEXT NOT NULL DEFAULT 'EUR',
                    empfaenger TEXT,
                    absender TEXT,
                    iban TEXT,
                    verwendungszweck TEXT,
                    kategorie TEXT,
                    additional_information TEXT,
                    effective_merchant TEXT NOT NULL DEFAULT '',
                    normalized_merchant TEXT NOT NULL DEFAULT '',
                    merchant_source TEXT NOT NULL DEFAULT 'unknown',
                    merchant_confidence REAL NOT NULL DEFAULT 0,
                    search_text TEXT NOT NULL DEFAULT '',
                    raw_json TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    user_note TEXT,
                    attachment_count INTEGER NOT NULL DEFAULT 0,
                    slot_id TEXT NOT NULL DEFAULT 'legacy',
                    status TEXT NOT NULL DEFAULT 'booked',
                    is_unread INTEGER NOT NULL DEFAULT 0,
                    is_flagged INTEGER NOT NULL DEFAULT 0,
                    reminder_ek_id TEXT,
                    PRIMARY KEY (tx_id, slot_id)
                )
                """)
            // Kopieren: 1-zu-1 ohne dedup-Logik — die alte Tabelle hatte `tx_id` als
            // Single-PK, jede tx_id existiert dort garantiert nur einmal. Wenn früher
            // (vor v19) zwei Slots dieselbe tx_id hatten, wurde der spätere Insert vom
            // älteren überschrieben (silent merge). Diese historische Datenverlust-Wirkung
            // ist nicht reversibel — ab v19 koexistieren beide Versionen sauber, weil
            // (tx_id, slot_id) jetzt zusammen PK sind.
            try db.execute(sql: """
                INSERT INTO transactions_new
                SELECT
                    tx_id, end_to_end_id, datum, buchungsdatum, betrag, waehrung,
                    empfaenger, absender, iban, verwendungszweck, kategorie,
                    additional_information, effective_merchant, normalized_merchant,
                    merchant_source, merchant_confidence, search_text, raw_json,
                    updated_at, user_note, attachment_count, slot_id, status,
                    is_unread, is_flagged, reminder_ek_id
                FROM transactions
                """)
            try db.execute(sql: "DROP TABLE transactions")
            try db.execute(sql: "ALTER TABLE transactions_new RENAME TO transactions")
            // Indices neu erstellen (werden beim DROP nicht mitgenommen)
            try db.execute(sql: "CREATE INDEX idx_transactions_datum ON transactions(datum DESC)")
            try db.execute(sql: "CREATE INDEX idx_transactions_empfaenger ON transactions(empfaenger)")
            try db.execute(sql: "CREATE INDEX idx_transactions_end_to_end_id ON transactions(end_to_end_id)")
            try db.execute(sql: "CREATE INDEX idx_transactions_effective_merchant ON transactions(effective_merchant)")
            try db.execute(sql: "CREATE INDEX idx_transactions_normalized_merchant ON transactions(normalized_merchant)")
            try db.execute(sql: "CREATE INDEX idx_transactions_search_text ON transactions(search_text)")
            try db.execute(sql: "CREATE INDEX idx_transactions_slot_id ON transactions(slot_id)")
            try db.execute(sql: "CREATE INDEX idx_transactions_status ON transactions(status)")
        }
        migrator.registerMigration("v20_attachments_slot_id") { db in
            // P2-Fix: transaction_attachments hatte nur (tx_id, bank_id) — nach Migration v19
            // mit Composite-PK (tx_id, slot_id) können gleiche tx_id in verschiedenen Slots
            // existieren, ohne slot_id würden Attachments queryübergreifend gemischt.
            // Backfill via JOIN auf transactions.tx_id; bei Multi-Slot-Kollision wird ein
            // beliebiger Slot zugewiesen (historische Ambiguität ist nicht auflösbar).
            try addColumnIfMissing(db, table: "transaction_attachments",
                                   column: "slot_id", definition: "TEXT NOT NULL DEFAULT 'legacy'")
            try db.execute(sql: """
                UPDATE transaction_attachments
                SET slot_id = COALESCE(
                    (SELECT slot_id FROM transactions WHERE transactions.tx_id = transaction_attachments.tx_id LIMIT 1),
                    'legacy'
                )
                """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_attachments_tx_slot ON transaction_attachments(tx_id, slot_id)")
        }
        migrator.registerMigration("v21_attachments_fk_cascade") { db in
            // P2-Fix: transaction_attachments hatte keinen FK constraint auf transactions.
            // Bei DELETE FROM transactions (z.B. Slot-Removal, v17 date-fix-wipe, manuelle
            // Tx-Löschung) blieben orphaned attachment-Rows zurück + die files auf disk.
            //
            // SQLite erlaubt nicht `ALTER TABLE ... ADD CONSTRAINT`, daher Tabelle neu
            // bauen mit `FOREIGN KEY (tx_id, slot_id) REFERENCES transactions(tx_id, slot_id)
            // ON DELETE CASCADE`. PRAGMA foreign_keys=ON ist in makeQueue gesetzt.
            //
            // File-system cleanup ist NICHT Teil dieser Migration — bestehende deletion-
            // pfade (deleteTransactionsForSlot, etc.) räumen Files separat auf, neue
            // Cascades hinterlassen die files (separate orphan-sweep wäre P3).

            // 1. Sweep DB-Orphans VOR FK-Aktivierung (sonst würde der INSERT scheitern,
            //    weil die orphaned rows die neue FK constraint verletzen).
            try db.execute(sql: """
                DELETE FROM transaction_attachments
                WHERE NOT EXISTS (
                    SELECT 1 FROM transactions t
                    WHERE t.tx_id = transaction_attachments.tx_id
                      AND t.slot_id = transaction_attachments.slot_id
                )
                """)

            // 2. Tabelle neu mit FK + ON DELETE CASCADE
            try db.execute(sql: """
                CREATE TABLE transaction_attachments_new (
                    id TEXT PRIMARY KEY,
                    tx_id TEXT NOT NULL,
                    slot_id TEXT NOT NULL DEFAULT 'legacy',
                    bank_id TEXT NOT NULL,
                    filename TEXT NOT NULL,
                    mime_type TEXT NOT NULL DEFAULT '',
                    file_size INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL,
                    FOREIGN KEY (tx_id, slot_id)
                        REFERENCES transactions(tx_id, slot_id)
                        ON DELETE CASCADE
                )
                """)

            // 3. Daten kopieren (orphans wurden in Schritt 1 entfernt)
            try db.execute(sql: """
                INSERT INTO transaction_attachments_new
                    (id, tx_id, slot_id, bank_id, filename, mime_type, file_size, created_at)
                SELECT id, tx_id, slot_id, bank_id, filename, mime_type, file_size, created_at
                FROM transaction_attachments
                """)

            // 4. Swap
            try db.execute(sql: "DROP TABLE transaction_attachments")
            try db.execute(sql: "ALTER TABLE transaction_attachments_new RENAME TO transaction_attachments")

            // 5. Indices wiederherstellen (DROP entfernt sie)
            try db.execute(sql: "CREATE INDEX idx_attachments_tx_id ON transaction_attachments(tx_id)")
            try db.execute(sql: "CREATE INDEX idx_attachments_tx_slot ON transaction_attachments(tx_id, slot_id)")
        }
        migrator.registerMigration("v22_roundup_tables") { db in
            // 1.6 — "Aufrunden" / Spartopf-Feature. Pro TRX wird optional die Differenz
            // zum nächsten Vielfachen von stepCents in einen Tages-Pot gelegt. Append-only,
            // keine FK zu transactions (Re-Importe / Slot-Removes lassen den Pot intakt).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS roundup_entries (
                    slot_id      TEXT    NOT NULL,
                    tx_id        TEXT    NOT NULL,
                    pot_date     TEXT    NOT NULL,
                    amount_cents INTEGER NOT NULL,
                    step_cents   INTEGER NOT NULL,
                    created_at   TEXT    NOT NULL,
                    PRIMARY KEY (slot_id, tx_id)
                )
                """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_roundup_entries_pot ON roundup_entries(slot_id, pot_date)")
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS roundup_pots (
                    slot_id      TEXT    NOT NULL,
                    pot_date     TEXT    NOT NULL,
                    amount_cents INTEGER NOT NULL DEFAULT 0,
                    entry_count  INTEGER NOT NULL DEFAULT 0,
                    status       TEXT    NOT NULL DEFAULT 'open',
                    resolved_at  TEXT,
                    PRIMARY KEY (slot_id, pot_date)
                )
                """)
        }
        migrator.registerMigration("v23_roundup_payouts") { db in
            // Persistierte Auszahlungs-Zeiträume. Anders als `roundup_pots` (nur für
            // Buchungen NACH Sparmodus-Aktivierung) deckt das jeden ausgezahlten Range
            // ab — die Live-Anzeige blendet alle Tage darin aus (verhindert Doppel-
            // auszahlung auch für ältere Buchungen ohne Pot-Zeile).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS roundup_payouts (
                    slot_id      TEXT    NOT NULL,
                    from_date    TEXT    NOT NULL,
                    to_date      TEXT    NOT NULL,
                    amount_cents INTEGER NOT NULL,
                    executed_at  TEXT    NOT NULL
                )
                """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_roundup_payouts_slot ON roundup_payouts(slot_id)")
        }
        migrator.registerMigration("v24_rewe_receipts") { db in
            // 1.7 — REWE-eBon-Slot. Ein Bon je Zeile; Einzelposten als JSON in
            // items_json (nil/parsed=0 bis die PDF geparst wurde). Append-only,
            // keine FK zu transactions (eigener Slot-Typ, unabhängig vom Bank-Cache).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS rewe_receipts (
                    slot_id     TEXT    NOT NULL,
                    receipt_id  TEXT    NOT NULL,
                    timestamp   TEXT    NOT NULL,
                    total_cents INTEGER NOT NULL,
                    market_name TEXT,
                    market_city TEXT,
                    cancelled   INTEGER NOT NULL DEFAULT 0,
                    items_json  TEXT,
                    parsed      INTEGER NOT NULL DEFAULT 0,
                    fetched_at  TEXT    NOT NULL,
                    PRIMARY KEY (slot_id, receipt_id)
                )
                """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_rewe_receipts_slot ON rewe_receipts(slot_id, timestamp)")
        }
        migrator.registerMigration("v25_recompute_merchant_word_boundaries") { db in
            // Die Alias-Auflösung matchte bis zum 18.06.2026 per blankem `contains`:
            // „obi" traf in „J.P. Morgan Mobility Payments", „otto" in „Lotto24". Seitdem
            // prüft `MerchantResolver.canonicalMerchant` Wortgrenzen — aber `effective_merchant`
            // wird beim Import persistiert, und die letzte Recompute-Migration (v11) ist älter
            // als der Fix. Alle vorher importierten Buchungen tragen den falschen Namen bis heute.
            try backfillMerchantColumns(db: db)
        }
        migrator.registerMigration("v26_recompute_merchant_direction_aware") { db in
            // Der Resolver kannte das Vorzeichen einer Buchung nicht und fiel bei
            // Ausgaben auf den Debtor zurück — bei easybank ist das der Kontoinhaber,
            // in fast allen Zeilen. Seit 2.0.2 entscheidet die
            // Richtung, und bei Kartenzahlungen wird der Händler aus dem
            // Verwendungszweck geholt.
            //
            // Nötig, weil `effective_merchant` beim Import persistiert wird: Die
            // Umsatzliste rendert zwar aus `raw_json` und zeigt den Fix sofort, aber
            // CLI und MCP lesen die Spalte — dort stünde sonst weiter der Kundenname.
            try backfillMerchantColumns(db: db)
        }
        migrator.registerMigration("v27_haendler_und_kategorien_neu") { db in
            // Eine Migration für vier Befunde aus dem Datenvergleich vom 19.11.2026.
            // Zusammengefasst, weil keiner der vier je ausgeliefert wurde und jeder für
            // sich über alle Zeilen gelaufen wäre — viermal dieselbe Arbeit beim Start.
            //
            // 1. **Händler hinter dem Kartenabwickler.** `creditor.ultimate` wurde beim
            //    Mapping verworfen; jede Sparkassen-Kartenzahlung hieß „Landesbank
            //    Hessen-Thüringen". Der Wert steht jetzt in `raw_json`, also heilt der
            //    Backfill alles, was seit der Umstellung einmal abgerufen wurde.
            // 2. **Terminalnummer der Girocard** im Namen („… 1234 Gir 12345678")
            //    spaltete denselben Laden in zwei Händler.
            // 3. **Gesundheit, Gastronomie, Freizeit** gab es als Kategorie, aber keine
            //    Regel vergab sie; dazu die Schreibweisen der Banken für Kreditraten.
            // 4. **Umbuchungen** zwischen eigenen Konten galten als Einkommen
            //    beziehungsweise als Ausgabe und verschoben die Monatssumme deutlich.
            //
            // Reihenfolge zählt: Der Händler ist Teil des Heuhaufens der
            // Kategorisierung, also zuerst die Namen, dann die Kategorien.
            //
            // Punkt 4 hängt an `OwnPartyRegistry`, und die füllt `MultibankingStore`
            // beim Laden der Slots. In `BalanceBar` steht das vor dem `migrate()`;
            // `UmbuchungsreihenfolgeTests` hält das am Quelltext fest. Ist das Register
            // leer, bleibt es bei der bisherigen Zuordnung — falsch wird nichts.
            //
            // Overrides und Zuordnungsregeln des Nutzers gewinnen weiterhin: Beide
            // Backfills laufen durch die üblichen Einstiegspunkte, und die fragen sie
            // zuerst.
            try backfillMerchantColumns(db: db)
            try backfillCategoryColumn(db: db)
        }
        migrator.registerMigration("v28_lastschrift_und_inhaber") { db in
            // Zwei Nachtraege zu v27, gemeldet am 19.11.2026:
            //
            // 1. Der Kontoinhaber wird jetzt aus den Buchungen gelernt (`ownerName`
            //    fuellt sich erst bei einem Kontenabruf). Damit greift die Erkennung
            //    des eigenen Namens erstmals ueber die ganze Historie.
            // 2. Eine **Lastschrift ist nie eine Umbuchung**: Bei einem Darlehen traegt
            //    die Bank den Kontoinhaber als Glaeubiger ein, und ohne diese Regel
            //    verschwaende die monatliche Rate aus Kategorie und Fixkosten.
            //
            // Erst Haendler, dann Kategorien: Der Haendler ist Teil des Heuhaufens.
            try backfillMerchantColumns(db: db)
            try backfillCategoryColumn(db: db)
        }
        migrator.registerMigration("v29_filialnummer_und_stripe") { db in
            // Gemeldet am 27.11.2026: „01234 McDonalds//Musterstadt/DE" hieß je Filiale
            // anders, und hinter „Stripe" stand nie der eigentliche Händler. Beides löst
            // der Resolver jetzt auf; die gespeicherten Namen ziehen hier nach, weil CLI
            // und MCP die Spalte lesen. Erst Händler, dann Kategorien.
            try backfillMerchantColumns(db: db)
            try backfillCategoryColumn(db: db)
        }
        migrator.registerMigration("v30_eigenes_konto_ohne_iban") { db in
            // Gemeldet am 27.11.2026: ING liefert bei Eingängen vom eigenen Girokonto
            // keine IBAN, nur Name und BIC, und der Übertrag hieß „Unbekannt". Der
            // Backfill lernt die BICs der eigenen Konten in seinem ersten Durchlauf und
            // benennt solche Überträge dann nach dem Konto.
            try backfillMerchantColumns(db: db)
            try backfillCategoryColumn(db: db)
        }
        migrator.registerMigration("v31_mcdonalds_ein_name") { db in
            // „McDonalds" und „Mcdonalds" waren zwei Händler, „McD 01234" ein dritter.
            try backfillMerchantColumns(db: db)
            try backfillCategoryColumn(db: db)
        }
        migrator.registerMigration("v32_institut_aus_bic") { db in
            // Ein Übertrag an das eigene Konto bei Bank Norwegian hieß „Konto 1234":
            // Das Institut kommt jetzt auch aus der BIC (gemeldet am 28.11.2026).
            try backfillMerchantColumns(db: db)
            try backfillCategoryColumn(db: db)
        }
        migrator.registerMigration("v33_reihenfolge_der_bank") { db in
            // Innerhalb eines Tages galt `updated_at`, und das ändert schon ein „gelesen".
            // Jetzt gilt der Platz in der Antwort der Bank, wie auf dem iPhone.
            try db.execute(sql: "ALTER TABLE transactions ADD COLUMN bank_order INTEGER")
            // „Vodafone GmbH otelo", „XXX via Unzer" und „CRV.Laden/Adresse" neu benennen.
            try backfillMerchantColumns(db: db)
            try backfillCategoryColumn(db: db)
        }
        return migrator
    }

    static func migrate(bankId: String = "primary") throws {
        let queue = try makeQueue(bankId: bankId)
        // Vor einer NEUEN Migration eine Kopie beiseitelegen. Siehe
        // `sicherungVorMigration` — Migrationen gehen nur vorwärts.
        if bankId == "primary" {
            sicherungVorMigration(queue: queue, bankId: bankId)
        }
        try migrator.migrate(queue)
    }

    // MARK: - Sicherheitsnetz vor Migrationen

    /// Wie viele Stände aufbewahrt werden.
    static let migrationsSicherungen = 3

    /// Legt eine Kopie der Datenbank an, **bevor** eine neue Migration läuft.
    ///
    /// Migrationen sind append-only und laufen bei jedem Start durch; ein Zurück gibt es
    /// nicht. Baut eine neue Fassung eine Spalte um oder schreibt Daten neu — wie zuletzt
    /// bei den Händlernamen — und hat dabei einen Fehler, ist die Historie beschädigt, und
    /// gemerkt wird es erst danach. Genau dafür ist das hier: kein Ersatz für eine
    /// Nutzersicherung, sondern ein Netz für den Moment, in dem es gefährlich wird.
    ///
    /// Time Machine kann das nicht leisten — sie sichert nach der Uhr und trifft den
    /// Moment vor dem Update nur mit Glück. Die App weiß, wann er da ist.
    ///
    /// Fehler hier dürfen den Start **nicht** aufhalten: Eine fehlende Sicherung ist
    /// ärgerlich, eine App, die deswegen nicht startet, ist schlimmer.
    private static func sicherungVorMigration(queue: DatabaseQueue, bankId: String) {
        do {
            let offen = try queue.read { db in
                try migrator.hasCompletedMigrations(db) == false
            }
            guard offen else { return }

            let quelle = try databaseURL(bankId: bankId)
            let groesse = (try? FileManager.default.attributesOfItem(atPath: quelle.path)[.size] as? Int) ?? 0
            // Eine frisch angelegte, leere Datenbank ist nichts wert — beim Erststart
            // liefe das sonst jedes Mal.
            guard (groesse ?? 0) > 32_768 else { return }

            let ordner = quelle.deletingLastPathComponent()
                .appendingPathComponent("db-sicherungen", isDirectory: true)
            try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)

            let stempel = dateiStempel.string(from: Date())
            let ziel = ordner.appendingPathComponent("transactions-vor-migration-\(stempel).db")
            guard !FileManager.default.fileExists(atPath: ziel.path) else { return }

            // Ohne Transaktion — SQLite lehnt VACUUM darin ab.
            try queue.writeWithoutTransaction { db in
                try db.execute(sql: "VACUUM INTO ?", arguments: [ziel.path])
            }
            AppLogger.log("Migrations-Sicherung angelegt: \(ziel.lastPathComponent)", category: "DB")
            alteSicherungenAufraeumen(in: ordner)
        } catch {
            AppLogger.log("Migrations-Sicherung fehlgeschlagen (Start läuft weiter): \(error)",
                          category: "DB", level: "WARN")
        }
    }

    private static func alteSicherungenAufraeumen(in ordner: URL) {
        guard let dateien = try? FileManager.default.contentsOfDirectory(
            at: ordner, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sortiert = dateien
            .filter { $0.lastPathComponent.hasPrefix("transactions-vor-migration-") }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return da > db
            }
        for alt in sortiert.dropFirst(migrationsSicherungen) {
            try? FileManager.default.removeItem(at: alt)
            AppLogger.log("Alte Migrations-Sicherung entfernt: \(alt.lastPathComponent)", category: "DB")
        }
    }

    nonisolated(unsafe) private static let dateiStempel: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f
    }()

    // MARK: - Demo DB

    /// Schreibt Demo-Buchungen für die übergebenen Slots nach `transactions-demo.db`.
    ///
    /// Die App selbst braucht diese Datei nicht — sie erzeugt ihre Demo-Umsätze bei jedem
    /// Aufruf frisch aus `FakeData`. CLI, MCP und die Raycast-Erweiterung lesen dagegen
    /// ausschließlich die Datei. Fehlt der Aufruf, zeigt `sb balance` im Demo-Modus zwar
    /// Salden — die stehen in den Preferences —, `sb tx` aber nichts.
    ///
    /// `slotIds` müssen die injizierten Slots sein (`demo-slot-0…2`): Die CLI leitet ihre
    /// Kontenliste aus den `cachedBalance.demo-slot-N`-Schlüsseln ab und filtert Umsätze
    /// über `slot_id`. Die früher hier verwendeten Namen (`demo-main/daily/bills`) passten
    /// zu keinem davon — dieselbe Unstimmigkeit war im MCP schon einmal zu beheben.
    /// Wie weit die Demo-Historie zurückreicht. Auch das Lesefenster der Demo-Slots
    /// hängt daran (`Anzeigetiefe`), sonst zeigte die App weniger, als in der Datei
    /// steht.
    static let demoHistorieTage = 365

    static func writeDemoDB(seed: Int, slotIds: [String]) {
        guard !slotIds.isEmpty else { return }
        guard let queue = try? makeQueue(bankId: "demo") else { return }
        guard (try? migrator.migrate(queue)) != nil else { return }

        // Slots aus einem früheren Demo-Stil müssen weg, sonst listet `sb tx` Buchungen
        // von Konten, die `sb balance` gar nicht kennt.
        let platzhalter = slotIds.map { _ in "?" }.joined(separator: ",")
        try? queue.write { db in
            try db.execute(sql: "DELETE FROM transactions WHERE slot_id NOT IN (\(platzhalter))",
                           arguments: StatementArguments(slotIds))
        }

        let now = currentTimestamp()

        for (profile, slotId) in slotIds.enumerated() {
            var s = UInt64(bitPattern: Int64(truncatingIfNeeded: seed)) &+ UInt64(profile)
            let txs = FakeData.generateDemoTransactions(seed: &s, days: demoHistorieTage, slotId: slotId, slotProfile: profile)

            try? queue.write { db in
                try db.execute(sql: "DELETE FROM transactions WHERE slot_id = ?", arguments: [slotId])
                for tx in txs {
                    let record = try TransactionRecord(transaction: tx, updatedAt: now)
                    try db.execute(
                        sql: """
                            INSERT INTO transactions (
                                tx_id, end_to_end_id, datum, buchungsdatum, betrag, waehrung,
                                empfaenger, absender, iban, verwendungszweck, kategorie,
                                additional_information, effective_merchant, normalized_merchant,
                                merchant_source, merchant_confidence, search_text, raw_json,
                                updated_at, slot_id, status, is_unread
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)
                            """,
                        arguments: [
                            record.txID, record.endToEndID, record.datum, record.buchungsdatum,
                            record.betrag, record.waehrung, record.empfaenger, record.absender,
                            record.iban, record.verwendungszweck, record.kategorie,
                            record.additionalInformation, record.effectiveMerchant,
                            record.normalizedMerchant, record.merchantSource, record.merchantConfidence,
                            record.searchText, record.rawJSON, record.updatedAt,
                            slotId, record.status
                        ]
                    )
                }
            }
        }
    }

    /// `slotId`: der Slot, zu dem die Buchungen gehören. Ohne Angabe der gerade aktive —
    /// das ist nur richtig, wenn zwischen Abruf und Schreiben kein Kontowechsel liegt.
    /// Abrufe mit Wartezeit (PayPal) geben ihren Slot deshalb ausdrücklich mit.
    /// `purgeStalePending`: nach dem Schreiben Vormerkungen löschen, die dieser Abruf
    /// nicht mehr enthielt. Richtig für den Live-Abruf (die Bank meldet Vormerkungen,
    /// solange sie bestehen), falsch für Datei-Importe: OFX/CAMT/Deep-Sync enthalten nie
    /// Vormerkungen — bis 2.0.3 löschte jeder Import stillschweigend alle Vormerkungen
    /// des Slots.
    ///
    /// **Der Standard ist seit 2.2.1 `false`, also die harmlose Fassung.** Vorher war er
    /// `true`: Fünf Aufrufstellen mussten sich daran erinnern, ihn abzuschalten, und
    /// genau eine hatte es vergessen — das war der 2.0.3-Fehler. Löschen soll dastehen,
    /// wo gelöscht wird, und nicht aus dem Vergessen entstehen. Die beiden Live-Pfade in
    /// `BalanceBar` geben `true` ausdrücklich mit.
    /// `purgeAb`: Beginn des abgerufenen Zeitraums (yyyy-MM-dd). Ältere Vormerkungen
    /// bleiben stehen, denn über sie sagt ein kurzer Abruf nichts aus.
    ///
    /// Liefert die `tx_id`s in der Reihenfolge der übergebenen Buchungen.
    ///
    /// Gebraucht vom MoneyMoney-Import, der die Kategorie NACH dem Schreiben als
    /// Override setzt und dafür die endgültigen Schlüssel braucht — samt der `#n`
    /// für mehrfach gleiche Buchungen, die unten vergeben wird. Die Zählung hier
    /// nachzubauen hieße, sie zweimal zu pflegen und beim nächsten Umbau
    /// auseinanderlaufen zu lassen.
    @discardableResult
    static func upsert(transactions: [TransactionsResponse.Transaction], slotId explicitSlotId: String? = nil, bankId: String = "primary", purgeStalePending: Bool = false, purgeAb: String = "") throws -> [String] {
        guard !transactions.isEmpty else { return [] }

        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        let now = currentTimestamp()

        let slotId = explicitSlotId ?? activeSlotId

        // Records vorab bauen, damit der Roundup-Hook nach dem Write (status,
        // waehrung, betrag, txID, buchungsdatum) ohne zweiten Build-Pass auswerten kann.
        //
        // Gleiche Buchungen im selben Abruf — zweimal derselbe Kaffee am selben Automaten,
        // zwei gleiche Tickets — haben denselben Fingerprint und fielen bis 2.0.3 per
        // ON CONFLICT auf eine Zeile zusammen. Ab dem zweiten Vorkommen hängt jetzt ein
        // Zähler an der ID. Das erste Vorkommen behält exakt die bisherige ID, damit
        // Notizen, Anhänge und Flags zugeordnet bleiben; die Zählung ist bei jedem
        // Abruf dieselbe, weil die Bank die Reihenfolge nicht ändert.
        var gesehen: [String: Int] = [:]
        let records = try transactions.map { tx -> TransactionRecord in
            var record = try TransactionRecord(transaction: tx, updatedAt: now)
            let n = (gesehen[record.txID] ?? 0) + 1
            gesehen[record.txID] = n
            if n > 1 { record.txID += "#\(n)" }
            return record
        }

        // Pre-Query: welche tx_ids sind bereits *als booked* in diesem Slot bekannt?
        // Pending→Booked-Übergänge bleiben dadurch außerhalb dieser Menge und
        // triggern den Roundup-Hook unten genau einmal pro TRX.
        let alreadyBookedIds: Set<String> = try {
            let txIds = records.map(\.txID)
            guard !txIds.isEmpty else { return Set<String>() }
            let placeholders = txIds.map { _ in "?" }.joined(separator: ",")
            var args: [DatabaseValueConvertible] = [slotId]
            args.append(contentsOf: txIds)
            return try queue.read { db in
                let ids = try String.fetchAll(db, sql: """
                    SELECT tx_id FROM transactions
                     WHERE slot_id = ? AND tx_id IN (\(placeholders)) AND status = 'booked'
                    """, arguments: StatementArguments(args))
                return Set(ids)
            }
        }()

        try queue.write { db in
            for (platz, record) in records.enumerated() {
                try db.execute(
                    sql: """
                        INSERT INTO transactions (
                            tx_id, end_to_end_id, datum, buchungsdatum, betrag, waehrung,
                            empfaenger, absender, iban, verwendungszweck, kategorie,
                            additional_information, effective_merchant, normalized_merchant,
                            merchant_source, merchant_confidence, search_text, raw_json, updated_at,
                            slot_id, status, bank_order, is_unread
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)
                        ON CONFLICT(tx_id, slot_id) DO UPDATE SET
                            end_to_end_id = excluded.end_to_end_id,
                            datum = excluded.datum,
                            buchungsdatum = excluded.buchungsdatum,
                            betrag = excluded.betrag,
                            waehrung = excluded.waehrung,
                            empfaenger = excluded.empfaenger,
                            absender = excluded.absender,
                            iban = excluded.iban,
                            verwendungszweck = excluded.verwendungszweck,
                            kategorie = excluded.kategorie,
                            additional_information = excluded.additional_information,
                            effective_merchant = excluded.effective_merchant,
                            normalized_merchant = excluded.normalized_merchant,
                            merchant_source = excluded.merchant_source,
                            merchant_confidence = excluded.merchant_confidence,
                            search_text = excluded.search_text,
                            raw_json = excluded.raw_json,
                            updated_at = excluded.updated_at,
                            status = excluded.status,
                            bank_order = excluded.bank_order,
                            user_note = user_note,
                            attachment_count = attachment_count,
                            is_unread = is_unread,
                            is_flagged = is_flagged
                        """,
                    arguments: [
                        record.txID,
                        record.endToEndID,
                        record.datum,
                        record.buchungsdatum,
                        record.betrag,
                        record.waehrung,
                        record.empfaenger,
                        record.absender,
                        record.iban,
                        record.verwendungszweck,
                        record.kategorie,
                        record.additionalInformation,
                        record.effectiveMerchant,
                        record.normalizedMerchant,
                        record.merchantSource,
                        record.merchantConfidence,
                        record.searchText,
                        record.rawJSON,
                        record.updatedAt,
                        slotId,
                        record.status,
                        platz,
                    ]
                )
            }

            try Self.entferneUeberholteFassungen(db, slotId: slotId,
                                                 abruf: Array(zip(transactions, records)))

            // Purge pending transactions that were NOT returned in this refresh batch.
            // After a card payment is booked the bank stops returning the pending entry;
            // without cleanup it would linger in the DB forever.
            // We only remove rows that are still pending AND whose updated_at was NOT
            // touched by this batch (i.e., YAXI no longer includes them).
            if purgeStalePending {
                try Self.purgeStalePending(db, slotId: slotId, olderThan: now, ab: purgeAb)
            }
        }

        // Roundup-Hook: nach commit, separat geschrieben (RoundupStore öffnet eigene
        // queue.write — kein nested transaction). Nur newly-booked EUR-Ausgaben:
        //   - status == "booked" (Pending wird übersprungen)
        //   - waehrung == "EUR" (FX wird übersprungen)
        //   - betrag < 0 (Income wird übersprungen)
        //   - txId war nicht bereits als booked bekannt (verhindert Doppel-Buchungen
        //     auf Refresh-Loop; RoundupStore.record ist zusätzlich idempotent via PK).
        let settings = BankSlotSettingsStore.load(slotId: slotId)
        if settings.roundupEnabled, settings.roundupStepCents > 0 {
            let stepCents = settings.roundupStepCents
            let normalizedSavings = (settings.savingsAccountIban ?? "").uppercased().filter { !$0.isWhitespace }
            for record in records where
                !alreadyBookedIds.contains(record.txID) &&
                record.status == "booked" &&
                record.waehrung == "EUR" &&
                record.betrag < 0
            {
                // Überweisung an die Spar-IBAN nicht aufrunden — sonst erzeugt die
                // Sparüberweisung selbst einen neuen Spartopf.
                if !normalizedSavings.isEmpty,
                   let recIban = record.iban?.uppercased().filter({ !$0.isWhitespace }),
                   recIban == normalizedSavings { continue }
                let cents = RoundupCalculator.roundupCents(
                    amount: Decimal(record.betrag),
                    stepCents: stepCents
                )
                guard cents > 0 else { continue }
                do {
                    try RoundupStore.record(
                        slotId: slotId,
                        txId: record.txID,
                        potDate: record.buchungsdatum,
                        amountCents: cents,
                        stepCents: stepCents,
                        bankId: bankId
                    )
                } catch {
                    AppLogger.log(
                        "Roundup record failed for tx=\(record.txID): \(error.localizedDescription)",
                        category: "Roundup", level: "ERROR"
                    )
                }
            }
        }
        return records.map(\.txID)
    }

    /// Das Buchungsdatum der ältesten Buchung eines Slots, oder `nil` bei leerem Slot.
    ///
    /// Das ist die **Naht** des MoneyMoney-Imports: Übernommen wird nur, was älter
    /// ist. Ein Datum, kein Fingerprint — derselbe Umsatz aus MoneyMoney und aus dem
    /// Bankabruf trifft denselben Fingerprint nur bei zeichengenau gleichem Text, und
    /// ein Leerzeichen im Verwendungszweck genügt, damit er es nicht tut.
    static func aeltesteBuchung(slotId: String, bankId: String = "primary") throws -> String? {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        return try queue.read { db in
            try String.fetchOne(db, sql: """
                SELECT min(buchungsdatum) FROM transactions
                 WHERE slot_id = ? AND buchungsdatum IS NOT NULL AND buchungsdatum <> ''
                """, arguments: [slotId])
        }
    }

    /// Ab wann der Abruf im Hintergrund holt: ab der jüngsten gespeicherten Buchung,
    /// mindestens ab `vor7Tagen`, höchstens ab `fenster` (dem Zeitraum der Umsatzliste).
    ///
    /// Feste sieben Tage ließen nach einer Pause eine Lücke. Bei einem leeren Konto lägen
    /// dann nur sieben Tage vor, und die Naht des MoneyMoney-Imports (`aeltesteBuchung`)
    /// stünde falsch. Alle Daten als yyyy-MM-dd, der Textvergleich ist der Datumsvergleich.
    static func abrufBeginn(slotId: String, vor7Tagen: String, fenster: String,
                            bankId: String = "primary") throws -> String {
        try migrate(bankId: bankId)
        let juengste = try makeQueue(bankId: bankId).read { db in
            try String.fetchOne(db, sql: "SELECT max(buchungsdatum) FROM transactions WHERE slot_id = ?",
                                arguments: [slotId])
        }
        return max(fenster, min(vor7Tagen, juengste ?? ""))
    }

    /// Tag und Betrag jeder Buchung ab einem Datum — der Schlüssel, über den die
    /// MoneyMoney-Kategorie eine Buchung wiederfindet, die die **Bank** geliefert hat.
    ///
    /// Nur diese drei Spalten: Für die Zuordnung braucht es nicht mehr, und ein
    /// ganzer `TransactionRecord` je Zeile wäre bei einem Umsteiger mit Zehntausenden
    /// Buchungen reine Last.
    static func buchungsschluessel(slotId: String, ab datum: String,
                                   bankId: String = "primary") throws
        -> [(txID: String, tag: String, betrag: Double)] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        return try queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT tx_id, buchungsdatum, betrag FROM transactions
                 WHERE slot_id = ? AND buchungsdatum >= ? AND betrag IS NOT NULL
                """, arguments: [slotId, datum]).compactMap { row in
                guard let txID: String = row["tx_id"],
                      let tag: String = row["buchungsdatum"],
                      let betrag: Double = row["betrag"] else { return nil }
                return (txID: txID, tag: tag, betrag: betrag)
            }
        }
    }

    static func loadTransactions(days: Int, bankId: String = "primary") throws -> [TransactionsResponse.Transaction] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)

        let normalizedDays = max(1, days)
        let cutoffDate = Calendar(identifier: .gregorian).date(byAdding: .day, value: -(normalizedDays - 1), to: Date()) ?? Date()
        let cutoff = isoDateFormatter.string(from: cutoffDate)
        let slotId = activeSlotId

        return try queue.read { db in
            let records = try TransactionRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM transactions
                    WHERE slot_id = ? AND (datum >= ? OR buchungsdatum >= ?)
                    ORDER BY buchungsdatum DESC, bank_order IS NULL, bank_order, rowid
                    """,
                arguments: [slotId, cutoff, cutoff]
            )
            return records.compactMap { $0.toTransaction() }
        }
    }

    /// Load transactions from one or more slots (unified inbox).
    /// - `slots: nil` — all slots (no filter)
    /// - `slots: []` — guard: returns [] immediately to avoid `WHERE slot_id IN ()` SQLite error
    /// - `slots: [String]` — exactly those slot IDs
    /// Bound: last `days` days. Cap: 999 slot IDs max (realistic users have 2-5).
    static func loadUnifiedTransactions(slots: [String]?, days: Int, bankId: String = "primary") throws -> [TransactionsResponse.Transaction] {
        if let slots, slots.isEmpty { return [] }
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        let normalizedDays = max(1, days)
        let cutoffDate = Calendar(identifier: .gregorian).date(byAdding: .day, value: -(normalizedDays - 1), to: Date()) ?? Date()
        let cutoff = isoDateFormatter.string(from: cutoffDate)

        return try queue.read { db in
            let records: [TransactionRecord]
            if let slots {
                // Bind at most 999 slot IDs (SQLite limit; realistic users have 2-5)
                let safeSlots = Array(slots.prefix(999))
                let placeholders = safeSlots.map { _ in "?" }.joined(separator: ", ")
                var args: [DatabaseValueConvertible] = safeSlots.map { $0 as DatabaseValueConvertible }
                args.append(cutoff)
                args.append(cutoff)
                records = try TransactionRecord.fetchAll(db, sql: """
                    SELECT * FROM transactions
                    WHERE slot_id IN (\(placeholders))
                      AND (datum >= ? OR buchungsdatum >= ?)
                    ORDER BY buchungsdatum DESC, bank_order IS NULL, bank_order, rowid
                    """, arguments: StatementArguments(args))
            } else {
                records = try TransactionRecord.fetchAll(db, sql: """
                    SELECT * FROM transactions
                    WHERE (datum >= ? OR buchungsdatum >= ?)
                    ORDER BY buchungsdatum DESC, bank_order IS NULL, bank_order, rowid
                    """, arguments: [cutoff, cutoff])
            }
            return records.compactMap { $0.toTransaction() }
        }
    }

    static func loadAllTransactions(limit: Int? = nil, bankId: String = "primary") throws -> [TransactionRecord] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        let slotId = activeSlotId

        return try queue.read { db in
            if let limit, limit > 0 {
                return try TransactionRecord.fetchAll(
                    db,
                    sql: """
                        SELECT * FROM transactions
                        WHERE slot_id = ?
                        ORDER BY buchungsdatum DESC, bank_order IS NULL, bank_order, rowid
                        LIMIT ?
                        """,
                    arguments: [slotId, limit]
                )
            }

            return try TransactionRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM transactions
                    WHERE slot_id = ?
                    ORDER BY buchungsdatum DESC, bank_order IS NULL, bank_order, rowid
                    """,
                arguments: [slotId]
            )
        }
    }

    /// Aggregiert ausgehende Transaktionen (`betrag < 0`) eines Slots zu
    /// `TransferRecipientCandidate`s. Name kommt aus `empfaenger` ODER
    /// `absender` — manche Bank-Backends (insb. FinTS-SEPA-Aufträge) legen
    /// den Counterparty im `debtor`-Feld ab. IBAN kann fehlen (manuelle
    /// Aufträge ohne IBAN-Rückgabe von der Bank); solche Kandidaten
    /// erscheinen trotzdem in der Liste — die UI fragt dann den User nach
    /// der IBAN, bevor gesendet wird. Gruppierung: nach `(iban, name)` —
    /// gleiche IBAN = ein Empfänger; wenn IBAN fehlt, nach Name getrennt.
    /// Sortierung: `frequency DESC, last_date DESC`; Recency-Boost-Re-Sort
    /// findet im `TransferRecipientStore` statt.
    static func loadOutgoingRecipientCandidates(
        slotId: String,
        limit: Int = 1000,
        bankId: String = "primary"
    ) throws -> [TransferRecipientCandidate] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)

        let aggSql = """
            SELECT IFNULL(iban, '') AS iban_key,
                   COALESCE(NULLIF(empfaenger, ''), NULLIF(absender, '')) AS name_key,
                   COUNT(*) AS freq,
                   MAX(buchungsdatum) AS last_date
            FROM transactions
            WHERE slot_id = ? AND betrag < 0
            GROUP BY iban_key, name_key
            HAVING name_key IS NOT NULL
            ORDER BY freq DESC, last_date DESC
            LIMIT ?
            """

        return try queue.read { db in
            let aggRows = try Row.fetchAll(db, sql: aggSql, arguments: [slotId, limit])
            var candidates: [TransferRecipientCandidate] = []
            candidates.reserveCapacity(aggRows.count)
            for row in aggRows {
                let name: String = row["name_key"] ?? ""
                let iban: String = row["iban_key"] ?? ""
                let freq: Int = row["freq"] ?? 0
                let lastDate: String = row["last_date"] ?? ""

                // Most-frequent absolute Betrag — Mode statt Mean, damit Miete
                // (immer 1200 €) trotz einer Sonderzahlung (300 €) als Default-
                // Wert erscheint. Bei Ties: kleinster Betrag (defensiv).
                // Match auf das gleiche (iban, name)-Paar wie die Aggregation —
                // sonst würden bei mehreren IBAN-losen Empfängern die Beträge
                // gemischt.
                let amountSql = """
                    SELECT abs(betrag) AS amt, COUNT(*) AS cnt
                    FROM transactions
                    WHERE slot_id = ? AND betrag < 0
                          AND IFNULL(iban, '') = ?
                          AND COALESCE(NULLIF(empfaenger, ''), NULLIF(absender, '')) = ?
                    GROUP BY abs(betrag)
                    ORDER BY cnt DESC, amt ASC
                    LIMIT 1
                    """
                let amountRow = try Row.fetchOne(db, sql: amountSql, arguments: [slotId, iban, name])
                let mostFrequentAmount: Decimal? = amountRow.flatMap {
                    if let d: Double = $0["amt"] {
                        return Decimal(d)
                    }
                    return nil
                }

                // Letzter Verwendungszweck — egal ob leer oder gefüllt; UI-Code
                // entscheidet ob er als Default eingesetzt wird.
                let remSql = """
                    SELECT verwendungszweck
                    FROM transactions
                    WHERE slot_id = ? AND betrag < 0
                          AND IFNULL(iban, '') = ?
                          AND COALESCE(NULLIF(empfaenger, ''), NULLIF(absender, '')) = ?
                    ORDER BY buchungsdatum DESC
                    LIMIT 1
                    """
                let remRow = try Row.fetchOne(db, sql: remSql, arguments: [slotId, iban, name])
                let lastRemittance: String? = remRow?["verwendungszweck"]

                candidates.append(TransferRecipientCandidate(
                    creditorName: name,
                    creditorIban: iban,
                    mostFrequentAmount: mostFrequentAmount,
                    lastRemittance: lastRemittance,
                    frequency: freq,
                    lastBookingDate: lastDate
                ))
            }
            return candidates
        }
    }

    /// - Parameter arguments: gebundene Werte für die `?`-Platzhalter im SQL.
    ///   Der lokale KI-Pfad bindet hier den Slot; stimmt die Anzahl nicht mit den
    ///   Platzhaltern überein, wirft GRDB — genau erwünscht, denn ein Plan ohne
    ///   Slot-Filter würde sonst still über alle Konten summieren.
    static func executeReadOnlyQuery(sql: String, arguments: [String] = [],
                                     bankId: String = "primary") throws -> [[String: String]] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)

        return try queue.read { db in
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            return rows.map { row in
                var map: [String: String] = [:]
                for columnName in row.columnNames {
                    let value: DatabaseValue = row[columnName]
                    map[columnName] = stringValue(for: value)
                }
                return map
            }
        }
    }

    // MARK: - LLM-Query (minimiert + slot-gefiltert)

    /// Spalten, die dem LLM-generierten SQL über die Sicht `llm_tx` überhaupt
    /// zugänglich sind. Bewusst OHNE `iban`, `raw_json`, `absender`.
    static let llmAllowlistColumns = [
        "tx_id", "datum", "buchungsdatum", "betrag", "waehrung",
        "empfaenger", "verwendungszweck", "kategorie",
        "effective_merchant", "normalized_merchant", "search_text"
    ]
    /// Backstop: diese Keys werden aus JEDER Ergebniszeile entfernt, bevor sie den
    /// Rechner Richtung KI-Anbieter verlassen — auch falls sie je auftauchen sollten.
    static let llmRedactColumns: Set<String> = ["iban", "raw_json", "absender"]

    /// Führt LLM-generiertes SQL in einer **isolierten In-Memory-Datenbank** aus, die
    /// ausschließlich die Tabelle `llm_tx` enthält — slot-gefiltert und auf
    /// `llmAllowlistColumns` reduziert.
    ///
    /// **Warum eine Sandbox und keine TEMP VIEW auf der echten DB:** vorher lief das
    /// SQL gegen die Produktions-Connection, auf der neben `llm_tx` alle übrigen
    /// Tabellen erreichbar blieben (`rewe_receipts`, `roundup_*`, `sqlite_master` …).
    /// `SQLGuard` prüft per Textmuster nur, dass `llm_tx` *vorkommt* — nicht, dass es
    /// die einzige Quelle ist. Ein `JOIN`, eine CTE oder eine Unterabfrage auf eine
    /// Fremdtabelle passierte die Prüfung und hätte Daten an den KI-Anbieter geschickt,
    /// die dort nichts zu suchen haben (z.B. Einkaufsbons).
    ///
    /// In der Sandbox gibt es diese Tabellen nicht: jeder solche Versuch scheitert mit
    /// „no such table". Die Grenze ergibt sich aus der **Konstruktion**, nicht aus einer
    /// Mustererkennung, die man umschreiben kann. `SQLGuard` bleibt als erste Schicht
    /// (Read-only-Form, LIMIT, verbotene Bezeichner), die Redaktion der Ergebniszeilen
    /// als dritte.
    /// Zeitbudget für Aufbau **und** Ausführung der Sandbox. Das SQL stammt von einem
    /// Sprachmodell; ein kartesisches Produkt oder eine rekursive CTE kostet auch in
    /// einer kleinen Tabelle beliebig viel Rechenzeit, und `LIMIT` deckelt nur die
    /// Ergebniszeilen, nicht den Aufwand.
    static let llmQueryBudget: TimeInterval = 5.0

    static func executeLLMQuery(sql: String, slotId: String, bankId: String = "primary",
                                budget: TimeInterval = llmQueryBudget) throws -> [[String: String]] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        let cols = llmAllowlistColumns

        // Sandbox: frische In-Memory-DB, die NUR llm_tx kennt. Spalten ohne Typangabe —
        // SQLite ist dynamisch typisiert, und die DatabaseValues werden 1:1 übernommen,
        // damit Zahlenvergleiche (`betrag < 0`) und Datums-Strings weiter funktionieren.
        let sandbox = try DatabaseQueue()

        // Wachhund. `DatabaseQueue.interrupt()` ist von GRDB ausdrücklich für den Aufruf
        // von einem fremden Thread gedacht. `cancel()` verhindert die Ausführung, solange
        // sie nicht begonnen hat; das verbleibende Rennen ist folgenlos, weil der Work
        // Item `sandbox` stark hält und ein `sqlite3_interrupt` ohne laufendes Statement
        // ein No-op ist. Das Budget startet VOR dem Kopieren — ein Riesen-Import darf
        // hier genausowenig ungebremst rennen wie die Abfrage.
        let watchdog = DispatchWorkItem { sandbox.interrupt() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + budget, execute: watchdog)
        defer { watchdog.cancel() }

        do {
            // 1) Befüllen READ-ONLY aus der echten DB — gebundener Slot-Parameter, nur
            //    erlaubte Spalten. Das LLM-SQL läuft hier nirgends.
            //
            //    Cursor statt `fetchAll` und ein vorbereitetes Statement statt eines
            //    `execute` pro Zeile: vorher lag die komplette Kontohistorie zweimal im
            //    Speicher (Array + Sandbox) und jede Zeile kostete ein eigenes
            //    `sqlite3_prepare`. Die verschachtelte Nutzung zweier `DatabaseQueue`s
            //    ist von GRDB unterstützt (`SchedulingWatchdog.inheritingAllowedDatabases`).
            try queue.read { db in
                let cursor = try Row.fetchCursor(db, sql: """
                    SELECT \(cols.map { "\"\($0)\"" }.joined(separator: ", "))
                    FROM transactions WHERE slot_id = ?
                    """, arguments: [slotId])

                try sandbox.write { sdb in
                    let quoted = cols.map { "\"\($0)\"" }.joined(separator: ", ")
                    let placeholders = Array(repeating: "?", count: cols.count).joined(separator: ", ")
                    try sdb.execute(sql: "CREATE TABLE llm_tx (\(quoted))")
                    let insert = try sdb.makeStatement(
                        sql: "INSERT INTO llm_tx VALUES (\(placeholders))")
                    while let row = try cursor.next() {
                        let values: [(any DatabaseValueConvertible)?] = cols.map { name in
                            let v: DatabaseValue = row[name]
                            return v
                        }
                        try insert.execute(arguments: StatementArguments(values))
                    }
                }
            }

            // Zweite Grenze: selbst wenn SQLGuard je ein schreibendes Statement durchließe,
            // lehnt SQLite es hier ab (die Sandbox ist ohnehin ein Wegwerf-Objekt).
            try sandbox.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA query_only = ON")
            }

            // 2) LLM-SQL ausführen — gegen die Sandbox, nicht gegen die echte DB.
            return try sandbox.read { db in
                let rows = try Row.fetchAll(db, sql: sql)
                return rows.map { row in
                    var map: [String: String] = [:]
                    for columnName in row.columnNames where !llmRedactColumns.contains(columnName.lowercased()) {
                        map[columnName] = stringValue(for: row[columnName])
                    }
                    return map
                }
            }
        } catch let error as DatabaseError where error.isInterruptionError {
            throw LLMQueryError.budgetExceeded(seconds: budget)
        }
    }

    enum LLMQueryError: LocalizedError {
        case budgetExceeded(seconds: TimeInterval)

        var errorDescription: String? {
            switch self {
            case .budgetExceeded(let seconds):
                return "Die Abfrage hat länger als \(Int(seconds)) Sekunden gebraucht und wurde abgebrochen. Bitte die Frage enger fassen."
            }
        }
    }

    static func refreshEffectiveMerchantData(bankId: String = "primary") throws {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        try queue.write { db in
            try backfillMerchantColumns(db: db)
            try backfillCategoryColumn(db: db)
        }
    }

    static func refreshTransactionCategories(bankId: String = "primary") throws {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        try queue.write { db in
            try backfillCategoryColumn(db: db)
        }
    }

    // MARK: - Notes

    static func saveNote(txID: String, slotId: String, note: String?, bankId: String = "primary") throws {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        let now = currentTimestamp()
        try queue.write { db in
            try db.execute(
                sql: "UPDATE transactions SET user_note = ?, updated_at = ? WHERE tx_id = ? AND slot_id = ?",
                arguments: [note, now, txID, slotId]
            )
        }
    }

    /// Maximaler `updated_at`-Timestamp über alle Tx eines oder mehrerer Slots.
    /// Nützlich als Cache-Key für abgeleitete Berechnungen (z.B. Attention-Inbox):
    /// jede Tx-Mutation (Insert/Update via upsert) bumpt `updated_at` auf `now()`,
    /// und auch Enrichment-Writes (Notes, Flags, Reminder-Verknüpfung) gehen in denselben
    /// Row → ein einziger MAX-Wert erfasst alle fachlich relevanten Änderungen.
    /// Läuft auf indexed `updated_at` nicht, aber auf so kleiner Tabelle trivial schnell.
    static func maxUpdatedAt(slots: [String]?, bankId: String = "primary") throws -> String? {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        return try queue.read { db in
            if let slots, !slots.isEmpty {
                let placeholders = slots.map { _ in "?" }.joined(separator: ",")
                let sql = "SELECT MAX(updated_at) FROM transactions WHERE slot_id IN (\(placeholders))"
                return try String.fetchOne(db, sql: sql, arguments: StatementArguments(slots))
            }
            return try String.fetchOne(db, sql: "SELECT MAX(updated_at) FROM transactions")
        }
    }

    /// Rückgabe ist gekeyed auf `TxEnrichmentKey.make(slotId:txID:)` — zwei Rows mit
    /// identischem `tx_id` aber unterschiedlichen `slot_id` werden als getrennte Einträge
    /// geführt.
    static func loadEnrichmentData(bankId: String = "primary") throws -> [String: TxEnrichment] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        return try queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT tx_id, slot_id, user_note, attachment_count, is_unread, is_flagged, reminder_ek_id
                FROM transactions
                WHERE is_unread = 1 OR is_flagged = 1 OR user_note IS NOT NULL OR attachment_count > 0 OR reminder_ek_id IS NOT NULL
                """)
            var result: [String: TxEnrichment] = [:]
            for row in rows {
                let txID: String = row["tx_id"]
                let slotId: String = row["slot_id"] ?? "legacy"
                let note: String? = row["user_note"]
                let count: Int = row["attachment_count"] ?? 0
                let unread: Bool = (row["is_unread"] as Int?) == 1
                let flagged: Bool = (row["is_flagged"] as Int?) == 1
                let reminderId: String? = row["reminder_ek_id"]
                if note != nil || count > 0 || unread || flagged || reminderId != nil {
                    let key = TxEnrichmentKey.make(slotId: slotId, txID: txID)
                    result[key] = TxEnrichment(note: note, attachmentCount: count, isUnread: unread, isFlagged: flagged, reminderId: reminderId)
                }
            }
            return result
        }
    }

    // MARK: - Swipe Flags

    static func setUnread(txID: String, slotId: String, bankId: String = "primary", value: Bool) throws {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        let now = currentTimestamp()
        try queue.write { db in
            try db.execute(
                sql: "UPDATE transactions SET is_unread = ?, updated_at = ? WHERE tx_id = ? AND slot_id = ?",
                arguments: [value ? 1 : 0, now, txID, slotId]
            )
        }
    }

    /// Markiert alle Transaktionen in der Bank-DB als gelesen.
    /// Optional auf eine Teilmenge von Slots beschränkbar — der „Alle gelesen"-Footer
    /// in der Single-Account-Ansicht darf nicht Buchungen anderer Slots mitmarkieren.
    /// Leere/`nil`-Slots → kompletter Bank-Scope (Unified-Ansicht).
    static func markAllRead(bankId: String = "primary", slotIds: [String]? = nil) throws {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        let now = currentTimestamp()
        try queue.write { db in
            if let slotIds, !slotIds.isEmpty {
                let placeholders = slotIds.map { _ in "?" }.joined(separator: ",")
                try db.execute(
                    sql: "UPDATE transactions SET is_unread = 0, updated_at = ? WHERE is_unread = 1 AND slot_id IN (\(placeholders))",
                    arguments: StatementArguments([now] + slotIds as [DatabaseValueConvertible])
                )
            } else {
                try db.execute(sql: "UPDATE transactions SET is_unread = 0, updated_at = ? WHERE is_unread = 1",
                               arguments: [now])
            }
        }
    }

    static func setReminderId(txID: String, slotId: String, bankId: String = "primary", reminderId: String?) throws {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        let now = currentTimestamp()
        try queue.write { db in
            try db.execute(
                sql: "UPDATE transactions SET reminder_ek_id = ?, updated_at = ? WHERE tx_id = ? AND slot_id = ?",
                arguments: [reminderId, now, txID, slotId]
            )
        }
    }

    /// Returns all (txID, slotId, bankId, reminderId) tuples where reminder_ek_id IS NOT NULL.
    /// Pass all known bankIds (from MultibankingStore.shared.slots) to scan across accounts.
    static func allReminders(bankIds: [String]) -> [(txID: String, slotId: String, bankId: String, reminderId: String)] {
        var result: [(String, String, String, String)] = []
        for bankId in bankIds {
            guard (try? migrate(bankId: bankId)) != nil,
                  let queue = try? makeQueue(bankId: bankId) else { continue }
            let rows = (try? queue.read { db in
                try Row.fetchAll(db, sql: "SELECT tx_id, slot_id, reminder_ek_id FROM transactions WHERE reminder_ek_id IS NOT NULL")
            }) ?? []
            for row in rows {
                let txID: String = row["tx_id"]
                let slotId: String = row["slot_id"] ?? "legacy"
                let remId: String = row["reminder_ek_id"]
                result.append((txID, slotId, bankId, remId))
            }
        }
        return result
    }

    // MARK: - Attachments

    /// Neuer Pfad (ab Migration v20): `attachments/<bankId>/<slotId>/<txID>/`. Bei identischem
    /// `txID` in zwei Slots (selbe Buchung auf Partner-Konto o.ä.) werden Files nicht mehr
    /// vermischt. Für *bestehende* Attachments ohne Slot-Scoping wird über `legacyAttachmentsDirectory`
    /// zurückgefallen.
    static func attachmentsDirectory(txID: String, slotId: String, bankId: String = "primary") throws -> URL {
        let credentialsURL = try CredentialsStore.defaultURL()
        let appDirectory = credentialsURL.deletingLastPathComponent()
        return appDirectory
            .appendingPathComponent("attachments")
            .appendingPathComponent(bankId)
            .appendingPathComponent(slotId)
            .appendingPathComponent(txID)
    }

    /// Legacy-Pfad vor v20 (`attachments/<bankId>/<txID>/`). Wird beim Lesen/Löschen
    /// als Fallback probiert, falls die neue Slot-Struktur das File nicht enthält.
    private static func legacyAttachmentsDirectory(txID: String, bankId: String) throws -> URL {
        let credentialsURL = try CredentialsStore.defaultURL()
        let appDirectory = credentialsURL.deletingLastPathComponent()
        return appDirectory
            .appendingPathComponent("attachments")
            .appendingPathComponent(bankId)
            .appendingPathComponent(txID)
    }

    /// Resolved die URL eines bestehenden Attachments: erst neuer Slot-Pfad, dann Legacy.
    /// Wirft nur, wenn beide Varianten fehlen.
    static func resolveAttachmentURL(txID: String, slotId: String, bankId: String = "primary", filename: String) throws -> URL {
        let newURL = try attachmentsDirectory(txID: txID, slotId: slotId, bankId: bankId).appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: newURL.path) { return newURL }
        let legacyURL = try legacyAttachmentsDirectory(txID: txID, bankId: bankId).appendingPathComponent(filename)
        return legacyURL
    }

    static func addAttachment(txID: String, slotId: String, bankId: String = "primary", sourceURL: URL) throws -> AttachmentInfo {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)

        // Validate size (max 3 MB)
        let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let fileSize = (attrs[.size] as? Int64) ?? 0
        guard fileSize <= 3 * 1024 * 1024 else {
            throw NSError(domain: "TransactionsDatabase", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Datei ist größer als 3 MB."
            ])
        }

        // Check current count (max 3)
        let currentCount = try queue.read { db -> Int in
            let row = try Row.fetchOne(db, sql: "SELECT attachment_count FROM transactions WHERE tx_id = ? AND slot_id = ?",
                                       arguments: [txID, slotId])
            return row?["attachment_count"] ?? 0
        }
        guard currentCount < 3 else {
            throw NSError(domain: "TransactionsDatabase", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Maximal 3 Anhänge pro Buchung erlaubt."
            ])
        }

        // Copy file to storage directory (slot-scoped)
        let dir = try attachmentsDirectory(txID: txID, slotId: slotId, bankId: bankId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let attachmentID = UUID().uuidString
        let ext = sourceURL.pathExtension.lowercased()
        let filename = attachmentID + (ext.isEmpty ? "" : ".\(ext)")
        let destURL = dir.appendingPathComponent(filename)
        try FileManager.default.copyItem(at: sourceURL, to: destURL)

        let mimeType = mimeTypeFor(extension: ext)
        let now = ISO8601DateFormatter().string(from: Date())
        let info = AttachmentInfo(id: attachmentID, txID: txID, bankId: bankId, filename: filename, mimeType: mimeType, fileSize: fileSize, createdAt: now)

        try queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO transaction_attachments (id, tx_id, slot_id, bank_id, filename, mime_type, file_size, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [info.id, txID, slotId, bankId, filename, mimeType, fileSize, now]
            )
            try db.execute(
                sql: "UPDATE transactions SET attachment_count = attachment_count + 1, updated_at = ? WHERE tx_id = ? AND slot_id = ?",
                arguments: [now, txID, slotId]
            )
        }
        return info
    }

    static func loadAttachments(txID: String, slotId: String, bankId: String = "primary") throws -> [AttachmentInfo] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        return try queue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT id, tx_id, bank_id, filename, mime_type, file_size, created_at FROM transaction_attachments WHERE tx_id = ? AND slot_id = ? ORDER BY created_at",
                arguments: [txID, slotId]
            )
            return rows.map { row in
                AttachmentInfo(
                    id: row["id"],
                    txID: row["tx_id"],
                    bankId: row["bank_id"],
                    filename: row["filename"],
                    mimeType: row["mime_type"],
                    fileSize: row["file_size"] ?? 0,
                    createdAt: row["created_at"]
                )
            }
        }
    }

    static func deleteAttachment(id: String, txID: String, slotId: String, bankId: String = "primary") throws {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)

        // Find the attachment to get filename
        let filename: String? = try queue.read { db in
            let row = try Row.fetchOne(db, sql: "SELECT filename FROM transaction_attachments WHERE id = ?", arguments: [id])
            return row?["filename"]
        }

        // Delete file from disk — try new slot-scoped path, fall back to legacy.
        if let filename {
            let newURL = try attachmentsDirectory(txID: txID, slotId: slotId, bankId: bankId).appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: newURL.path) {
                try? FileManager.default.removeItem(at: newURL)
            } else {
                let legacyURL = try legacyAttachmentsDirectory(txID: txID, bankId: bankId).appendingPathComponent(filename)
                try? FileManager.default.removeItem(at: legacyURL)
            }
        }

        // Remove from DB and decrement count
        let now = currentTimestamp()
        try queue.write { db in
            try db.execute(sql: "DELETE FROM transaction_attachments WHERE id = ?", arguments: [id])
            if db.changesCount > 0 {
                try db.execute(
                    sql: "UPDATE transactions SET attachment_count = MAX(0, attachment_count - 1), updated_at = ? WHERE tx_id = ? AND slot_id = ?",
                    arguments: [now, txID, slotId]
                )
            }
        }
    }

    private static func mimeTypeFor(extension ext: String) -> String {
        switch ext {
        case "pdf": return "application/pdf"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        default: return "application/octet-stream"
        }
    }

    static func deleteTransactions(forSlotId slotId: String, bankId: String = "primary") throws {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        var txIds: [String] = []
        try queue.write { db in
            // Collect tx_ids before deleting so we can clean up attachments
            txIds = try String.fetchAll(db, sql:
                "SELECT tx_id FROM transactions WHERE slot_id = ?", arguments: [slotId])
            // Delete attachment metadata for all transactions in this slot
            if !txIds.isEmpty {
                try db.execute(
                    sql: "DELETE FROM transaction_attachments WHERE slot_id = ?",
                    arguments: [slotId])
            }
            try db.execute(sql: "DELETE FROM transactions WHERE slot_id = ?", arguments: [slotId])
        }
        // v22 Roundup-Tabellen haben bewusst keine FK zu `transactions` — sie müssen
        // beim Entfernen eines Kontos separat bereinigt werden, sonst bleiben
        // Aufrundungsbeträge + Slot-ID im lokalen Cache zurück.
        try? RoundupStore.deleteForSlot(slotId: slotId, bankId: bankId)
        // Delete attachment files on disk (new slot-scoped path).
        for txId in txIds {
            if let dir = try? attachmentsDirectory(txID: txId, slotId: slotId, bankId: bankId),
               FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.removeItem(at: dir)
            }
            // Legacy-Fallback: Attachments aus Pre-v20-Zeiten lagen unter bankId/txID/.
            if let legacyDir = try? legacyAttachmentsDirectory(txID: txId, bankId: bankId),
               FileManager.default.fileExists(atPath: legacyDir.path) {
                try? FileManager.default.removeItem(at: legacyDir)
            }
        }
    }

    /// WAL-Checkpoint mit TRUNCATE: schreibt alle ausstehenden WAL-Pages in die
    /// Haupt-DB-Datei und löscht das WAL-File. Wird beim App-Terminate gerufen,
    /// damit Time-Machine + Backups nur die main-DB sehen, nicht die separaten
    /// `db-wal` und `db-shm` Sidecar-Files (~3× Speicherplatz sonst).
    /// Idempotent + best-effort — Fehler werden geloggt aber nicht propagiert.
    static func checkpointWAL(bankId: String = "primary") {
        guard let queue = try? makeQueue(bankId: bankId) else {
            AppLogger.log("WAL checkpoint skipped – DB queue unavailable", category: "DB", level: "WARN")
            return
        }
        do {
            try queue.write { db in
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
            }
            AppLogger.log("WAL checkpoint completed (TRUNCATE)", category: "DB")
        } catch {
            AppLogger.log("WAL checkpoint failed: \(error.localizedDescription)", category: "DB", level: "WARN")
        }
    }

    static func deleteDatabaseFileIfExists(bankId: String = "primary") throws {
        let fileManager = FileManager.default
        let url = try databaseURL(bankId: bankId)
        let sidecars = [
            url,
            URL(fileURLWithPath: "\(url.path)-wal"),
            URL(fileURLWithPath: "\(url.path)-shm"),
        ]

        for fileURL in sidecars where fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
    }

    // MARK: - Helpers

    static func makeQueue(bankId: String = "primary") throws -> DatabaseQueue {
        let path = try databaseURL(bankId: bankId).path
        var configuration = Configuration()
        // App, `sb`, MCP und Widget teilen sich die Datei. Ohne Wartezeit scheitert jeder
        // Zugriff, der auf einen anderen trifft, sofort mit „database is locked".
        // `.immediate`: Liest eine Schreibtransaktion erst und schreibt dann, hilft die
        // Wartezeit sonst nicht. Lesen bleibt davon unberührt.
        configuration.busyMode = .timeout(5)
        configuration.defaultTransactionKind = .immediate
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA journal_mode = WAL")
        }
        return try DatabaseQueue(path: path, configuration: configuration)
    }

    /// Internal — Tests brauchen direkten DB-Zugriff, um Cascade-Verhalten und
    /// andere Schema-Garantien zu verifizieren, ohne durch die public API gehen
    /// zu müssen (die teilweise eigene cleanup-Steps macht und dadurch Cascade
    /// maskiert).
    static func databaseURL(bankId: String = "primary") throws -> URL {
        let credentialsURL = try CredentialsStore.defaultURL()
        let appDirectory = credentialsURL.deletingLastPathComponent()
        if bankId == "primary" {
            return appDirectory.appendingPathComponent("transactions.db")
        }
        return appDirectory.appendingPathComponent("transactions-\(bankId).db")
    }

    private static func stringValue(for value: DatabaseValue) -> String {
        if value.isNull {
            return "NULL"
        }
        if let text = String.fromDatabaseValue(value) {
            return text
        }
        if let int = Int64.fromDatabaseValue(value) {
            return String(int)
        }
        if let double = Double.fromDatabaseValue(value) {
            return String(double)
        }
        if let bool = Bool.fromDatabaseValue(value) {
            return bool ? "true" : "false"
        }
        return String(describing: value)
    }

    /// Alle `tx_id`s eines Slots — für Tests und Diagnose.
    static func allTxIds(slotId: String, bankId: String = "primary") throws -> [String] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        return try queue.read { db in
            try String.fetchAll(db, sql: "SELECT tx_id FROM transactions WHERE slot_id = ? ORDER BY tx_id", arguments: [slotId])
        }
    }

    /// Löscht Vormerkungen des Slots, die seit `olderThan` nicht mehr bestätigt wurden.
    /// Gemeldet am 28.11.2026 (Volksbank): Die Bank lieferte eine Abschlussbuchung einmal
    /// mit verstümmeltem Verwendungszweck. Der Text steckt im Fingerprint, also entstand
    /// eine zweite Zeile, und `upsert` löscht nie: Die Gebühr stand doppelt da und zählte
    /// doppelt in jeder Auswertung.
    ///
    /// Gleiche echte Bankreferenz, gleicher Betrag, gleiches Buchungs- und Valutadatum
    /// heißt: dieselbe Buchung. Die Fassung, die die Bank gerade liefert, bleibt. Die
    /// andere geht, außer sie trägt Notiz, Beleg oder Markierung. Zwei Buchungen aus
    /// **demselben** Abruf bleiben beide, egal wie ähnlich: Was die Bank jetzt liefert,
    /// ist nie überholt.
    ///
    /// Nicht im Fingerprint (siehe `BankingModels`): Viele HBCI-Banken liefern nur
    /// „NONREF", und eine neue Formel verwaiste alle Notizen und Belege.
    private static func entferneUeberholteFassungen(
        _ db: Database, slotId: String,
        abruf: [(TransactionsResponse.Transaction, TransactionRecord)]
    ) throws {
        let imAbruf = Set(abruf.map(\.1.txID))
        for (tx, record) in abruf where record.status == "booked" {
            guard let ref = echteBankreferenz(tx.accountServicerReference) else { continue }
            let kandidaten = try String.fetchAll(db, sql: """
                SELECT tx_id FROM transactions
                 WHERE datum = ? AND slot_id = ? AND status = 'booked'
                   AND buchungsdatum = ? AND betrag = ?
                   AND json_extract(raw_json, '$.accountServicerReference') = ?
                   AND COALESCE(user_note, '') = '' AND COALESCE(attachment_count, 0) = 0
                   AND COALESCE(is_flagged, 0) = 0
                """, arguments: [record.datum, slotId, record.buchungsdatum, record.betrag, ref])
            for txID in kandidaten where !imAbruf.contains(txID) {
                try db.execute(sql: "DELETE FROM transactions WHERE slot_id = ? AND tx_id = ?",
                               arguments: [slotId, txID])
                AppLogger.log("Überholte Fassung einer Buchung entfernt (gleiche Bankreferenz)",
                              category: "Database")
            }
        }
    }

    /// Eine Bankreferenz, die eine Buchung wirklich kennzeichnet. „NONREF" und
    /// „NOTPROVIDED" sind Platzhalter, sehr kurze Werte eher Zähler als Kennungen.
    static func echteBankreferenz(_ wert: String?) -> String? {
        guard let ref = wert?.trimmingCharacters(in: .whitespacesAndNewlines), ref.count >= 8,
              !["NONREF", "NOTPROVIDED"].contains(ref.uppercased()) else { return nil }
        return ref
    }

    private static func purgeStalePending(_ db: Database, slotId: String, olderThan: String, ab: String) throws {
        try db.execute(
            sql: """
                DELETE FROM transactions
                WHERE slot_id = ? AND status = 'pending' AND updated_at < ?
                  AND datum >= ? AND buchungsdatum >= ?
                """,
            arguments: [slotId, olderThan, ab, ab]
        )
    }

    /// Für einen erfolgreichen Live-Abruf ohne eine einzige Buchung: `upsert([])` kehrt
    /// sofort um, die Bereinigung liefe sonst nie — eine weggefallene Vormerkung bliebe
    /// stehen. Löscht alle noch offenen Vormerkungen des Slots (ab `ab`).
    static func purgeAllPending(slotId explicitSlotId: String? = nil, bankId: String = "primary", ab: String = "") throws {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        let slotId = explicitSlotId ?? activeSlotId
        try queue.write { db in
            try purgeStalePending(db, slotId: slotId, olderThan: currentTimestamp(), ab: ab)
        }
    }

    private static func currentTimestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }

    private static func addColumnIfMissing(
        _ db: Database,
        table: String,
        column: String,
        definition: String
    ) throws {
        let rows = try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
        let hasColumn = rows.contains { row in
            let name: String = row["name"]
            return name == column
        }
        guard !hasColumn else { return }
        try db.execute(sql: "ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }

    static func backfillMerchantColumns(db: Database) throws {
        // Slot-scoped Migration: seit v6 existiert die `slot_id`-Spalte und ab
        // v19 ist (tx_id, slot_id) Composite-PK. Frühe Migrationen (v2/v3)
        // rufen diesen Backfill noch ohne slot_id-Spalte auf — wir branchen.
        let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(transactions)")
        let hasSlotId = columns.contains { ($0["name"] as String?) == "slot_id" }

        // `betrag` MUSS mit: Ohne ihn kennt der Resolver die Richtung der Buchung nicht
        // und fällt bei Ausgaben auf die eigene Seite zurück — dann schriebe der
        // Backfill genau den Fehler zurück, den er beheben soll.
        // `raw_json` MUSS mit, seit der Händler hinter einem Kartenabwickler aus
        // `creditor.ultimate` kommt: Die Spalten der Tabelle führen das Feld nicht, und
        // ein Backfill ohne es schriebe jede aufgelöste Kartenzahlung wieder auf
        // „Kartenzahlung (Intermediaer)" zurück — lautlos, und erst beim nächsten
        // Hinsehen bemerkt.
        let selectSQL: String = hasSlotId
            ? """
                SELECT tx_id, slot_id, betrag, empfaenger, absender, verwendungszweck,
                       additional_information, iban, raw_json
                FROM transactions
                """
            : """
                SELECT tx_id, betrag, empfaenger, absender, verwendungszweck,
                       additional_information, iban, raw_json
                FROM transactions
                """
        OwnPartyRegistry.sicherstellenGefuellt()
        let rows = try Row.fetchAll(db, sql: selectSQL)

        // Erst den Kontoinhaber lernen, dann aufloesen.
        //
        // `lerneInhaber` haengt sonst am naechsten Bankabruf: Der Backfill laeuft durch
        // `MerchantResolver` statt durch `TransactionRecord`, und dort lernt niemand.
        // Die Folge waere eine Migration, die erst beim uebernaechsten Start wirkt —
        // und bis dahin traegt eine Darlehensbuchung den Kontoinhaber als Haendler.
        for row in rows {
            guard let roh: String = row["raw_json"], let daten = roh.data(using: .utf8),
                  let objekt = try? JSONSerialization.jsonObject(with: daten) as? [String: Any],
                  let debtor = objekt["debtor"] as? [String: Any]
            else { continue }
            OwnPartyRegistry.lerneInhaber(
                ausAusgabe: (row["betrag"] as Double?) ?? 0,
                debtorName: (debtor["fullName"] as? String) ?? (debtor["name"] as? String),
                debtorIban: debtor["iban"] as? String,
                debtorBic: debtor["bic"] as? String)
        }

        for row in rows {
            let txID: String = row["tx_id"]
            let slotId: String? = hasSlotId ? row["slot_id"] : nil
            let empfaenger: String? = row["empfaenger"]
            let absender: String? = row["absender"]
            let verwendungszweck: String? = row["verwendungszweck"]
            let additionalInformation: String? = row["additional_information"]
            let iban: String? = row["iban"]
            let betrag: Double? = row["betrag"]
            let objekt: [String: Any]? = {
                guard let roh: String = row["raw_json"], let daten = roh.data(using: .utf8) else { return nil }
                return try? JSONSerialization.jsonObject(with: daten) as? [String: Any]
            }()
            let creditor = objekt?["creditor"] as? [String: Any]
            let debtor = objekt?["debtor"] as? [String: Any]
            let ultimate = creditor?["ultimate"] as? String

            let resolverSlotId = slotId ?? TransactionsDatabase.activeSlotId
            // Beide IBANs aus dem Rohdatensatz. Die Tabelle führt nur EINE Spalte
            // (`creditor?.iban ?? debtor?.iban`), und die für beide Seiten durchzureichen
            // war falsch: Bei einem Eingang ist der Creditor man selbst, die Spalte trägt
            // also die eigene IBAN, und jeder Absender galt als eigenes Konto. Gemessen
            // am 27.11.2026: Überweisungen von Privatpersonen und Kunden hießen in der
            // Spalte „Sparkasse Siegen". Die Umsatzliste rechnet aus `raw_json` und zeigte
            // es richtig, CLI und MCP lesen die Spalte. Ohne Rohdatensatz wie bisher.
            let empfaengerIban = (creditor?["iban"] as? String) ?? (objekt == nil ? iban : nil)
            let absenderIban = (debtor?["iban"] as? String) ?? (objekt == nil ? iban : nil)
            let resolution = MerchantResolver.resolve(
                txID: txID,
                slotId: resolverSlotId,
                empfaenger: empfaenger,
                absender: absender,
                verwendungszweck: verwendungszweck,
                additionalInformation: additionalInformation,
                direction: betrag.map { $0 < 0 ? .outgoing : ($0 > 0 ? .incoming : .unknown) } ?? .unknown,
                empfaengerIban: empfaengerIban,
                absenderIban: absenderIban,
                empfaengerUltimate: ultimate,
                empfaengerBic: creditor?["bic"] as? String,
                absenderBic: debtor?["bic"] as? String,
                empfaengerVoll: creditor?["fullName"] as? String,
                absenderVoll: debtor?["fullName"] as? String
            )
            if let slotId {
                try db.execute(
                    sql: """
                        UPDATE transactions
                        SET effective_merchant = ?,
                            normalized_merchant = ?,
                            merchant_source = ?,
                            merchant_confidence = ?
                        WHERE tx_id = ? AND slot_id = ?
                        """,
                    arguments: [
                        resolution.effectiveMerchant,
                        resolution.normalizedMerchant,
                        resolution.source,
                        resolution.confidence,
                        txID,
                        slotId,
                    ]
                )
            } else {
                try db.execute(
                    sql: """
                        UPDATE transactions
                        SET effective_merchant = ?,
                            normalized_merchant = ?,
                            merchant_source = ?,
                            merchant_confidence = ?
                        WHERE tx_id = ?
                        """,
                    arguments: [
                        resolution.effectiveMerchant,
                        resolution.normalizedMerchant,
                        resolution.source,
                        resolution.confidence,
                        txID,
                    ]
                )
            }
        }
    }

    /// Load transactions without a category (or with the fallback "Sonstiges") for AI categorization.
    /// Scoped to a single slot to prevent cross-account data leakage to AI providers.
    static func loadRecordsForCategorization(slotId: String) throws -> [TransactionRecord] {
        let queue = try makeQueue()
        return try queue.read { db in
            try TransactionRecord.fetchAll(db, sql: """
                SELECT * FROM transactions
                WHERE slot_id = ?
                  AND (kategorie IS NULL OR kategorie = '' OR kategorie = 'Sonstiges')
                ORDER BY buchungsdatum DESC LIMIT 200
                """, arguments: [slotId])
        }
    }

    /// Update the category label for a single transaction by (tx_id, slot_id).
    static func updateKategorie(txID: String, slotId: String, kategorie: String) throws {
        let queue = try makeQueue()
        let now = currentTimestamp()
        try queue.write { db in
            try db.execute(sql: "UPDATE transactions SET kategorie = ?, updated_at = ? WHERE tx_id = ? AND slot_id = ?",
                           arguments: [kategorie, now, txID, slotId])
        }
    }

    /// Zieht eine Kategorie-Bezeichnung auf einen neuen Namen um.
    ///
    /// Gebraucht, wenn der Nutzer eine **eigene** Kategorie umbenennt: Dort ist der
    /// Name die Identität, und er steht genau so in dieser Spalte. Ohne den Umzug
    /// trügen die Buchungen weiter einen Namen, den es nicht mehr gibt, und fielen
    /// still auf die automatische Kategorie zurück. Läuft über alle Konten — eine
    /// Kategorie gilt kontenübergreifend.
    static func kategorieUmbenennen(von alt: String, nach neu: String) throws {
        guard alt != neu else { return }
        let queue = try makeQueue()
        let now = currentTimestamp()
        try queue.write { db in
            try db.execute(sql: "UPDATE transactions SET kategorie = ?, updated_at = ? WHERE kategorie = ?",
                           arguments: [neu, now, alt])
        }
    }

    private static func backfillCategoryColumn(db: Database) throws {
        // slot_id wurde erst in Migration v6 hinzugefügt — v4-Backfill läuft
        // VOR v6 und sieht die Spalte nicht. Wir checken Schema dynamisch und
        // nutzen "legacy" als Fallback wenn die Spalte fehlt.
        let hasSlotId: Bool = {
            let info = (try? Row.fetchAll(db, sql: "PRAGMA table_info(transactions)")) ?? []
            return info.contains { ($0["name"] as String?) == "slot_id" }
        }()
        // `raw_json` für die IBAN der **Gegenseite**: Die Tabelle führt nur eine
        // IBAN-Spalte, und die ist bei fehlendem Creditor die eigene. Sie blind zu
        // nehmen hieße, jede solche Ausgabe zur Umbuchung zu erklären.
        let selectSQL = hasSlotId
            ? """
              SELECT tx_id, slot_id, betrag, empfaenger, absender, verwendungszweck,
                     additional_information, effective_merchant, raw_json
              FROM transactions
              """
            : """
              SELECT tx_id, 'legacy' AS slot_id, betrag, empfaenger, absender, verwendungszweck,
                     additional_information, effective_merchant, raw_json
              FROM transactions
              """
        OwnPartyRegistry.sicherstellenGefuellt()
        let rows = try Row.fetchAll(db, sql: selectSQL)

        for row in rows {
            let txID: String = row["tx_id"]
            // slot_id muss mitgenommen werden — sonst leakt slot-spezifischer
            // Override über alle Slots hinweg (Composite-PK seit v19).
            let slotId: String = row["slot_id"] ?? "legacy"
            let amount: Double = row["betrag"]
            let empfaenger: String? = row["empfaenger"]
            let absender: String? = row["absender"]
            let verwendungszweck: String? = row["verwendungszweck"]
            let additionalInformation: String? = row["additional_information"]
            let effectiveMerchant: String? = row["effective_merchant"]
            let objekt: [String: Any]? = {
                guard let roh: String = row["raw_json"], let daten = roh.data(using: .utf8) else { return nil }
                return try? JSONSerialization.jsonObject(with: daten) as? [String: Any]
            }()
            let creditor = objekt?["creditor"] as? [String: Any]
            let debtor = objekt?["debtor"] as? [String: Any]
            let gegenseiteIban = (amount < 0 ? creditor : debtor)?["iban"] as? String
            let lastschrift = TransactionCategorizer.istLastschrift(
                bankTransactionCode: objekt?["bankTransactionCode"] as? String,
                additionalInformation: additionalInformation)

            let category = TransactionCategorizer.category(
                txID: txID,
                slotId: slotId,
                amount: amount,
                empfaenger: empfaenger,
                absender: absender,
                verwendungszweck: verwendungszweck,
                additionalInformation: additionalInformation,
                effectiveMerchant: effectiveMerchant,
                gegenseiteIban: gegenseiteIban,
                istLastschrift: lastschrift,
                empfaengerNamen: MerchantResolver.gegenseitenNamen(
                    empfaenger: empfaenger, absender: absender, direction: amount < 0 ? .outgoing : .incoming,
                    empfaengerUltimate: creditor?["ultimate"] as? String,
                    empfaengerVoll: creditor?["fullName"] as? String, absenderVoll: debtor?["fullName"] as? String)
            )

            // UPDATE muss ebenfalls slot-scoped sein wenn slot_id existiert —
            // sonst überschreibt es die Kategorie in allen Slots mit derselben
            // tx_id. In v4 (vor Migration v6) gibt's noch keine slot_id, dann
            // tx_id als alleiniges Kriterium (es gibt eh nur einen logischen Slot).
            if hasSlotId {
                try db.execute(
                    sql: "UPDATE transactions SET kategorie = ? WHERE tx_id = ? AND slot_id = ?",
                    arguments: [category.displayName, txID, slotId]
                )
            } else {
                try db.execute(
                    sql: "UPDATE transactions SET kategorie = ? WHERE tx_id = ?",
                    arguments: [category.displayName, txID]
                )
            }
        }
    }

    // MARK: - Logo Cache

    /// `maxAgeDays`: nur Logos, die jünger sind — ältere fallen weg und werden beim
    /// nächsten Anzeigen neu geholt. `nil` = alle, egal wie alt.
    static func loadCachedLogoData(maxAgeDays: Int? = nil, bankId: String = "primary") throws -> [String: Data] {
        try migrate(bankId: bankId)
        let queue = try makeQueue(bankId: bankId)
        return try queue.read { db in
            var result: [String: Data] = [:]
            let rows: [Row]
            if let tage = maxAgeDays {
                rows = try Row.fetchAll(db,
                    sql: "SELECT key, data FROM merchant_logos WHERE fetched_at >= datetime('now', ?)",
                    arguments: ["-\(tage) days"])
            } else {
                rows = try Row.fetchAll(db, sql: "SELECT key, data FROM merchant_logos")
            }
            for row in rows {
                if let key = row["key"] as String?,
                   let data = row["data"] as Data? {
                    result[key] = data
                }
            }
            return result
        }
    }

    static func saveLogo(key: String, data: Data, bankId: String = "primary") {
        // Ohne Migration gibt es die Tabelle womöglich noch nicht und das INSERT liefe
        // still ins Leere — bisher rettete nur die Reihenfolge (erst laden, dann holen).
        try? migrate(bankId: bankId)
        guard let queue = try? makeQueue(bankId: bankId) else { return }
        try? queue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO merchant_logos (key, data, fetched_at) VALUES (?, ?, datetime('now'))",
                arguments: [key, data]
            )
        }
    }

    static func clearLogoCache() {
        guard let queue = try? makeQueue() else { return }
        try? queue.write { db in
            try db.execute(sql: "DELETE FROM merchant_logos")
        }
    }

    /// Entfernt einzelne Logos aus dem Cache. Gebraucht für Bilder, die zu klein sind,
    /// um in der Umsatzliste sauber auszusehen — sie sollen nicht bis zum Ablauf der
    /// 30 Tage weiterbenutzt werden, sondern beim nächsten Budget neu geholt.
    static func deleteLogos(keys: [String], bankId: String = "primary") {
        guard !keys.isEmpty else { return }
        try? migrate(bankId: bankId)
        guard let queue = try? makeQueue(bankId: bankId) else { return }
        try? queue.write { db in
            let platzhalter = Array(repeating: "?", count: keys.count).joined(separator: ",")
            try db.execute(sql: "DELETE FROM merchant_logos WHERE key IN (\(platzhalter))",
                           arguments: StatementArguments(keys))
        }
    }

    // MARK: - Merchant Custom Logos (per normalizedMerchant key, affects all matching transactions)

    static func loadAllMerchantCustomLogos() -> [String: Data] {
        guard let queue = try? makeQueue() else { return [:] }
        return (try? queue.read { db in
            var result: [String: Data] = [:]
            let rows = try Row.fetchAll(db, sql: "SELECT merchant_key, data FROM merchant_custom_logos")
            for row in rows {
                if let key = row["merchant_key"] as String?,
                   let data = row["data"] as Data? {
                    result[key] = data
                }
            }
            return result
        }) ?? [:]
    }

    static func saveMerchantCustomLogo(merchantKey: String, data: Data) {
        guard let queue = try? makeQueue() else { return }
        try? queue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO merchant_custom_logos (merchant_key, data, created_at) VALUES (?, ?, datetime('now'))",
                arguments: [merchantKey, data]
            )
        }
    }

    static func deleteMerchantCustomLogo(merchantKey: String) {
        guard let queue = try? makeQueue() else { return }
        try? queue.write { db in
            try db.execute(sql: "DELETE FROM merchant_custom_logos WHERE merchant_key = ?", arguments: [merchantKey])
        }
    }

    // MARK: - Custom Transaction Logos

    static func loadCustomLogo(txId: String) -> Data? {
        guard let queue = try? makeQueue() else { return nil }
        return try? queue.read { db in
            let row = try Row.fetchOne(db, sql: "SELECT data FROM transaction_logos WHERE tx_id = ?", arguments: [txId])
            return row?["data"] as Data?
        }
    }

    static func saveCustomLogo(txId: String, data: Data) {
        guard let queue = try? makeQueue() else { return }
        try? queue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO transaction_logos (tx_id, data, created_at) VALUES (?, ?, datetime('now'))",
                arguments: [txId, data]
            )
        }
    }

    static func deleteCustomLogo(txId: String) {
        guard let queue = try? makeQueue() else { return }
        try? queue.write { db in
            try db.execute(sql: "DELETE FROM transaction_logos WHERE tx_id = ?", arguments: [txId])
        }
    }
}
