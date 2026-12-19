import XCTest
@testable import simplebanking

/// Gemeldet am 19.12.2026: Eine Bäckerei umbenannt, und alle Kartenzahlungen hießen so.
/// Die Bank nennt dort als Empfänger nur den Abwickler, der Laden steht im `ultimate`.
final class UmbenennenTests: XCTestCase {

    private var angelegt: [UUID] = []

    override func tearDown() {
        angelegt.forEach { _ = MerchantResolver.removeRule(id: $0) }
        angelegt = []
        super.tearDown()
    }

    private func buchung(_ name: String, voll: String? = nil, ultimate: String? = nil, tag: String = "2026-12-18",
                         betrag: String = "-5.00", zweck: String = "2026-12-18T11:24 Debitk.1 2028-12",
                         id: String? = nil) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: tag, valueDate: tag, status: "booked", endToEndId: id,
            amount: TransactionsResponse.Amount(currency: "EUR", amount: betrag),
            creditor: TransactionsResponse.Party(name: name, fullName: voll, iban: nil, bic: nil, ultimate: ultimate),
            debtor: nil, remittanceInformation: [zweck], additionalInformation: nil, purposeCode: nil)
    }

    private func name(_ t: TransactionsResponse.Transaction) -> String {
        MerchantResolver.resolve(transaction: t).effectiveMerchant
    }

    private var baeckerei: [TransactionsResponse.Transaction] {
        [buchung("Landesbank Hessen-Thuringen", ultimate: "CRV.Testbaeckerei Sch/Burgermeeter 1/Amsterdam/NL/1"),
         buchung("CRV.Testbaeckerei Sch/Burgermeeter", voll: "CRV.Testbaeckerei Sch/Burgermeeter 1/Amsterdam/NL/1"),
         buchung("Testbaeckerei Sch/Musterstr.", voll: "Testbaeckerei Sch/Musterstr. 1/Musterstadt/DE/0"),
         buchung("CRV.Testbaeckerei Sch/De", voll: "CRV.Testbaeckerei Sch/De Teststraat 2 / Landesbank Hessen-Thuringen")]
    }
    private var andere: [TransactionsResponse.Transaction] {
        [buchung("Landesbank Hessen-Thuringen", ultimate: "CRV.Testmetzger/Burgermeeter 1/Amsterdam/NL/1"),
         buchung("Landesbank Hessen-Thuringen"),
         buchung("CRV.Testmetzger/De", voll: "CRV.Testmetzger/De Teststraat 2 / Landesbank Hessen-Thuringen")]
    }

    func test_umbenennenTrifftNurDiesenLaden() throws {
        for von in baeckerei {
            let vorschlag = MerchantResolver.regelVorschlag(fuer: von)
            let regel = try XCTUnwrap(MerchantResolver.saveRule(
                pattern: vorschlag.muster, merchant: "Testbaeckerei Schneider", scope: vorschlag.bereich))
            defer { _ = MerchantResolver.removeRule(id: regel.id) }
            for t in baeckerei { XCTAssertEqual(name(t), "Testbaeckerei Schneider", vorschlag.muster) }
            for t in andere { XCTAssertNotEqual(name(t), "Testbaeckerei Schneider", vorschlag.muster) }
        }
    }

    /// Wer die zu breite Regel schon gespeichert hat, wird ihre Wirkung los.
    func test_alteRegelAufDenAbwicklerTrifftDenLadenNicht() throws {
        let regel = try XCTUnwrap(MerchantResolver.saveRule(
            pattern: "Landesbank Hessen-Thuringen", merchant: "Testbaeckerei Schneider", scope: .empfaenger))
        angelegt.append(regel.id)
        XCTAssertEqual(name(andere[0]), "Testmetzger")
        XCTAssertEqual(name(andere[2]), "Testmetzger")
    }

    /// Kennt die Bank nur den Abwickler, gibt es nichts, worauf eine Regel passen dürfte.
    func test_nurAbwicklerGibtKeinMuster() {
        XCTAssertEqual(MerchantResolver.regelVorschlag(fuer: buchung("Landesbank Hessen-Thuringen")).muster, "")
    }

    func test_kategorieregelTrifftDenLaden() {
        func regel(_ wert: String) -> AssignmentRule {
            AssignmentRule(id: UUID(), enabled: true, priority: 0,
                           conditions: [RuleCondition(field: .empfaenger, op: .contains, value: wert)],
                           setCategory: .freizeit, recurring: nil, createdAt: Date(), updatedAt: Date())
        }
        for t in baeckerei { XCTAssertTrue(regel("Testbaeckerei Sch").matches(t)) }
        for t in andere { XCTAssertFalse(regel("Testbaeckerei Sch").matches(t)) }
        XCTAssertFalse(regel("Landesbank").matches(andere[0]))
    }

    /// „Änderung nur hier": Der Name bleibt, wie er geschrieben wurde.
    func test_eigenerNameWirdNichtVereinheitlicht() throws {
        let regel = try XCTUnwrap(MerchantResolver.saveRule(
            pattern: "Testfiliale 77", merchant: "Rewe Musterstadt", scope: .empfaenger))
        angelegt.append(regel.id)
        XCTAssertEqual(name(buchung("Testfiliale 77")), "Rewe Musterstadt")
    }

    func test_namen() {
        XCTAssertEqual(name(buchung("Vodafone GmbH", voll: "Vodafone GmbH otelo")), "Otelo")
        XCTAssertEqual(name(buchung("Vodafone GmbH", voll: "Vodafone GmbH")), "Vodafone")
        XCTAssertEqual(name(buchung("Cinestar via", voll: "Cinestar via Unzer Luxembourg S.A.",
                                    ultimate: "Greater Union First Cinema B.V. Co. KG")), "Cinestar")
        XCTAssertEqual(name(buchung("Cinestar via")), "Cinestar")
        XCTAssertEqual(name(buchung("Musterladen Nord", voll: "Musterladen Nord GmbH via Unzer E-Com GmbH")),
                       "Musterladen Nord GmbH")
        XCTAssertEqual(name(buchung("Unzer Luxembourg", ultimate: "Musterreisen//Berlin/DE")), "Musterreisen")
        XCTAssertEqual(name(buchung("CRV.Dornseifers Frisch/De", voll: "CRV.Dornseifers Frisch/De Teststraat 2")), "Dornseifer")
        XCTAssertEqual(name(buchung("Dornseifers Frischeb./Musterstr.")), "Dornseifer")
        XCTAssertEqual(name(buchung("Landesbank Hessen-Thuringen", ultimate: "VISA DORNSEIFERS FRISCHEB.")), "Dornseifer")
        // Wer so heißt, ist nicht der Markt.
        XCTAssertNotEqual(name(buchung("Anna Dornseifer")), "Dornseifer")
    }

    @MainActor func test_logos() {
        for (marke, domain) in [("otelo", "otelo.de"), ("dornseifer", "dornseifer.de"), ("cinestar", "cinestar.de")] {
            XCTAssertEqual(MerchantLogoService.domainWhitelist[marke], domain)
        }
    }

    /// Innerhalb eines Tages gilt die Reihenfolge der Bank, auch wenn später eine neue
    /// Buchung dazukommt oder eine alte als gelesen markiert wird.
    func test_reihenfolgeInnerhalbEinesTages() throws {
        let slot = "reihenfolge-\(UUID().uuidString)"
        let (a, b, c) = (buchung("Laden A", id: "A-\(slot)"), buchung("Laden B", id: "B-\(slot)"), buchung("Laden C", id: "C-\(slot)"))
        try TransactionsDatabase.upsert(transactions: [b, a], slotId: slot)
        try TransactionsDatabase.upsert(transactions: [c, b, a], slotId: slot)
        defer { try? TransactionsDatabase.deleteTransactions(forSlotId: slot) }
        let geladen = try TransactionsDatabase.loadUnifiedTransactions(slots: [slot], days: 3650)
        XCTAssertEqual(geladen.compactMap { $0.creditor?.name }, ["Laden C", "Laden B", "Laden A"])
    }
}
