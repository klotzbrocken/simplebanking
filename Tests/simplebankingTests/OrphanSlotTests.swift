import XCTest
@testable import simplebanking

// MARK: - Verwaiste Konten aus abgebrochener Einrichtung
//
// Gemeldet am 29.07.: Ein Kunde brach den REWE-Login ab. Der Slot war da trotzdem
// angelegt — und weil er das einzige Konto war, ließ er sich weder entfernen noch durch
// ein vollständiges Zurücksetzen loswerden. Drei getrennte Ursachen, hier einzeln
// festgehalten.

@MainActor
final class OrphanSlotTests: XCTestCase {

    private var store: MultibankingStore { MultibankingStore.shared }
    private var gesicherteSlots: [BankSlot] = []

    override func setUp() async throws {
        try await super.setUp()
        gesicherteSlots = store.slots
    }

    override func tearDown() async throws {
        // Ausgangszustand wiederherstellen — die Tests arbeiten am echten Singleton.
        store.replaceAllSlotsForTesting(gesicherteSlots)
        try await super.tearDown()
    }

    // MARK: Zurücksetzen

    /// `performSecurityReset` löscht die UserDefaults-Domain, die Liste lebt aber
    /// zusätzlich im Speicher und schrieb sich beim nächsten `save()` zurück.
    func test_removeAllSlots_leertDieListe() {
        store.replaceAllSlotsForTesting([
            BankSlot.makeNew(iban: "DE02120300000000202051", displayName: "Testbank", logoId: nil),
            BankSlot.makeREWE(),
        ])
        XCTAssertEqual(store.slots.count, 2)

        store.removeAllSlots()

        XCTAssertTrue(store.slots.isEmpty)
        XCTAssertEqual(store.activeIndex, 0)
    }

    /// Nach dem Leeren darf nichts mehr zurückkommen — auch nicht über den
    /// nachgelagerten `save()`/`load()`-Weg, der den Fehler überhaupt erst erzeugte.
    func test_removeAllSlots_ueberlebtEinenNeuenLadevorgang() {
        store.replaceAllSlotsForTesting([BankSlot.makeREWE()])
        store.removeAllSlots()
        store.reloadFromDiskForTesting()
        XCTAssertTrue(store.slots.isEmpty, "Slot kam nach dem Zurücksetzen zurück")
    }

    // MARK: Demo-Modus

    /// Bis 2.5.2 schrieb ein `save()` im Demo-Modus die Demo-Konten auf die Platte, und die
    /// echten waren weg. „Demo aus" fand danach nichts mehr zum Zurückholen.
    func test_demoKonten_kommenNieAufDiePlatte() {
        let echt = BankSlot.makeNew(iban: "DE02120300000000202051", displayName: "Testbank", logoId: nil)
        store.replaceAllSlotsForTesting([echt])
        store.injectDemoSlots([BankSlot(id: "demo-slot-0", iban: "", displayName: "Demo", logoId: nil)])
        store.updateNickname("Privat", forSlotId: "demo-slot-0")
        store.reloadFromDiskForTesting()
        XCTAssertEqual(store.slots.map(\.id), [echt.id])
    }

    func test_kontenAusEinzelschluesseln() {
        let konten = MultibankingStore.konten(aus: [
            "simplebanking.iban.B-2": "DE02120300000000202051",
            "simplebanking.yaxi.connectionName.B-2": "Meine Bank",
            "simplebanking.iban.A-1": "NL91ABNA0417164300",
            "simplebanking.iban.demo-slot-0": "DE02120300000000202051",
            "simplebanking.iban": "DE02120300000000202051",
            "simplebanking.iban.leer": "",
            "simplebanking.iban.ohne-zugang": "DE02120300000000202051",
            "simplebanking.iban.C-3": "DE99999999990000000000",
        ], namen: ["C-3": "C24 Bank"]) { $0 != "ohne-zugang" }
        XCTAssertEqual(konten.map(\.id), ["A-1", "B-2", "C-3"], "ohne Demo, Altschlüssel, leere und solche ohne Zugangsdaten")
        XCTAssertEqual(konten[1].displayName, "Meine Bank")
        XCTAssertEqual(konten.last?.displayName, "C24 Bank", "Name aus der Auswertung")
        XCTAssertEqual(konten.last?.logoId, "c24", "Logo über den Namen, die BLZ kennt es nicht")
    }

    // MARK: Letztes Konto entfernen

    /// Der Entfernen-Knopf war bei genau einem Konto gesperrt. Wer nur eines hatte —
    /// etwa den verwaisten REWE-Slot — saß darauf fest. Der Store muss das können.
    func test_letztesKonto_laesstSichEntfernen() {
        let einziger = BankSlot.makeREWE()
        store.replaceAllSlotsForTesting([einziger])

        store.removeSlot(id: einziger.id)

        XCTAssertTrue(store.slots.isEmpty)
    }

    /// Ohne Konten muss die App im selben Zustand stehen wie vor der ersten
    /// Einrichtung — kein Zugriff ins Leere.
    func test_ohneKonten_gibtEsKeinAktivesKonto() {
        store.replaceAllSlotsForTesting([])
        XCTAssertNil(store.activeSlot)
        XCTAssertEqual(store.realSlotCount, 0)
    }
}
