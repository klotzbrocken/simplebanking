import GRDB
import XCTest
@testable import simplebanking

/// Fehler K1 bis K5 aus dem Lastenheft vom 25.12.2026: Was der Nutzer an Kategorien und Regeln
/// ändert, muss gelten, und nur das.
final class KategorieKorrekturTests: XCTestCase {

    private let slot = "test-korrektur-\(UUID().uuidString.lowercased().prefix(8))"
    private var regeln: Data?

    override func setUp() {
        regeln = UserDefaults.standard.data(forKey: AssignmentRules.storageKey)
        AssignmentRules.save([])
    }

    override func tearDown() {
        UserDefaults.standard.set(regeln, forKey: AssignmentRules.storageKey)
        try? TransactionsDatabase.deleteTransactions(forSlotId: slot)
    }

    private func rewe(_ e2e: String = "r1") -> TransactionsResponse.Transaction {
        let heute = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: .withFullDate)
        var tx = TransactionsResponse.Transaction(
            bookingDate: heute, valueDate: heute, status: "booked", endToEndId: e2e,
            amount: .init(currency: "EUR", amount: "-23.40"),
            creditor: .init(name: "REWE Markt", iban: nil, bic: nil), debtor: nil,
            remittanceInformation: ["Einkauf"], additionalInformation: "Kartenzahlung", purposeCode: nil)
        tx.slotId = slot
        return tx
    }

    private func regel(_ kategorie: TransactionCategory) -> AssignmentRule {
        AssignmentRules.make(conditions: [.init(field: .empfaenger, op: .contains, value: "rewe")],
                             setCategory: kategorie, recurring: nil)
    }

    private func gespeichert() throws -> [TransactionsResponse.Transaction] {
        try TransactionsDatabase.loadUnifiedTransactions(slots: [slot], days: 30)
    }

    // MARK: K1

    /// Zwei gleiche Buchungen liegen unter `fp` und `fp#2`. Gespeichert wurde unter dem zweiten, gelesen unter dem ersten.
    func test_korrekturDerZweitenGleichenBuchungGilt() throws {
        try TransactionsDatabase.upsert(transactions: [rewe(), rewe()], slotId: slot)
        let zwei = try gespeichert()
        let zweite = try XCTUnwrap(zwei.first { $0.anreicherungsSchluessel.hasSuffix("#2") })
        TransactionCategorizer.waehle(.freizeit, fuer: zweite, immer: false, vorher: nil)
        XCTAssertEqual(TransactionCategorizer.category(for: zweite), .freizeit)
        XCTAssertEqual(zwei.map { TransactionCategorizer.category(for: $0) }.filter { $0 == .freizeit }.count, 1, "die erste bleibt")
    }

    /// Dieselbe Wahl steht auch in der Spalte, die CLI und MCP lesen, je Buchung und Konto. Vom Abruf kommt kein Konto mit.
    func test_spalteTraegtDieWahlJederBuchung() throws {
        var vonDerBank = rewe()
        vonDerBank.slotId = nil
        try TransactionsDatabase.upsert(transactions: [vonDerBank, vonDerBank], slotId: slot)
        for tx in try gespeichert() {
            TransactionCategorizer.waehle(tx.anreicherungsSchluessel.hasSuffix("#2") ? .freizeit : .gesundheit, fuer: tx, immer: false, vorher: nil)
        }
        try TransactionsDatabase.upsert(transactions: [vonDerBank, vonDerBank], slotId: slot)
        let spalte = try TransactionsDatabase.makeQueue().read { [slot] in
            try String.fetchAll($0, sql: "SELECT kategorie FROM transactions WHERE slot_id = ? ORDER BY tx_id", arguments: [slot])
        }
        XCTAssertEqual(spalte, [TransactionCategory.gesundheit, .freizeit].map(\.displayName))
    }

    // MARK: K2

    /// Eine Regel sagt Freizeit, der Nutzer wählt für diese eine Buchung das, was die Automatik sagen würde.
    func test_wahlDerAutomatikGiltGegenEineRegel() {
        let tx = rewe()
        AssignmentRules.save([regel(.freizeit)])
        XCTAssertEqual(TransactionCategorizer.category(for: tx), .freizeit)
        TransactionCategorizer.waehle(.essenAlltag, fuer: tx, immer: false, vorher: nil)
        XCTAssertEqual(TransactionCategorizer.category(for: tx), .essenAlltag)
        // Zurück zu dem, was die Regel sagt: Dann braucht es keinen Einzelwert mehr.
        TransactionCategorizer.waehle(.freizeit, fuer: tx, immer: false, vorher: nil)
        XCTAssertFalse(TransactionCategorizer.hasOverride(txID: tx.anreicherungsSchluessel, slotId: slot))
    }

    // MARK: K3 und K4

    func test_regelAnwendenHinterlaesstKeineEinzelwerte() throws {
        try TransactionsDatabase.upsert(transactions: [rewe()], slotId: slot)
        let r = regel(.freizeit)
        AssignmentRules.save([r])
        let txs = try gespeichert()
        XCTAssertEqual(AssignmentRules.anwenden(r, auf: txs), 1)
        XCTAssertFalse(TransactionCategorizer.hasOverride(txID: txs[0].anreicherungsSchluessel, slotId: slot),
                       "ein Einzelwert überlebte jede spätere Änderung der Regel")
    }

    func test_geloeschteRegelNimmtIhreKategorieMit() async throws {
        let r = regel(.freizeit)
        AssignmentRules.save([r])
        try TransactionsDatabase.upsert(transactions: [rewe()], slotId: slot)
        XCTAssertEqual(try gespeichert().map(\.category), [TransactionCategory.freizeit.displayName])
        await AssignmentRules.aendern { AssignmentRules.remove(id: r.id) }.value
        let danach = try gespeichert()
        XCTAssertEqual(danach.map(\.category), [TransactionCategory.essenAlltag.displayName])
        XCTAssertEqual(TransactionCategorizer.category(for: danach[0]), .essenAlltag)
    }

    // MARK: K5

    /// „Override entfernen" steht an einer Buchung. Die Händlerregel gilt für alle.
    func test_overrideEntfernenLoeschtKeineRegel() throws {
        let quelle = Quelltext.ohneKommentare(try Quelltext.datei("TransactionDetailView.swift"))
        let rumpf = Quelltext.abschnitt(quelle, von: "private func removeSingleOverride()", bis: "private func saveNote()")
        XCTAssertTrue(rumpf.contains("removeOverride("))
        XCTAssertFalse(rumpf.contains("removeRule("))
    }
}
