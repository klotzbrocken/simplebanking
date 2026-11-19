import XCTest
@testable import simplebanking

// MARK: - Die Reihenfolge beim Start, die kein Typ erzwingt
//
// `backfillCategoryColumn` entscheidet über `OwnPartyRegistry`, ob eine Buchung eine
// Umbuchung ist. Gefüllt wird das Register von `MultibankingStore`, sobald die Slots
// geladen sind. Läuft die Migration davor, ist das Register leer und die Historie
// behält ihre alte Kategorie — ohne Fehler, ohne Meldung, einfach ohne Wirkung.
//
// Beides steht in `BalanceBar` in derselben Startsequenz, und heute in der richtigen
// Reihenfolge. Ein Typ kann das nicht festhalten, also hält es dieser Test fest.

final class UmbuchungsreihenfolgeTests: XCTestCase {

    func test_slotsWerdenVorDerMigrationGeladen() throws {
        let quelle = Quelltext.ohneKommentare(try Quelltext.datei("BalanceBar.swift"))

        let migration = try XCTUnwrap(
            quelle.range(of: "TransactionsDatabase.migrate("),
            "Der Aufruf der Migration steht nicht mehr in BalanceBar — dieser Test braucht einen neuen Anker.")
        let slots = try XCTUnwrap(
            quelle.range(of: "MultibankingStore.shared"),
            "MultibankingStore.shared steht nicht mehr in BalanceBar — dieser Test braucht einen neuen Anker.")

        XCTAssertTrue(slots.lowerBound < migration.lowerBound, """
            Die Datenbank-Migration läuft jetzt vor dem ersten Zugriff auf \
            MultibankingStore. Dann ist OwnPartyRegistry beim Neuberechnen der \
            Kategorien leer, und Umbuchungen bleiben in der Historie \
            „Einkommen" oder „Sonstiges".
            """)
    }
}
