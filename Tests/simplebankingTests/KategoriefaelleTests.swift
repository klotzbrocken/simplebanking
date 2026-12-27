import XCTest
@testable import simplebanking

/// Beide Apps ordnen dieselben erfundenen Buchungen gleich ein. `Tests/Kategoriefaelle.json` liegt wortgleich im iPhone-Repo.
final class KategoriefaelleTests: XCTestCase {
    private struct Fall: Decodable {
        struct Erwartet: Decodable { let kategorie: String, beleg: Kategoriebeleg, art: Zahlungsart, vertragsart: String? }
        let name: String, betrag: Double, erwartet: Erwartet
        let partei, iban, zweck, text, code, zweckcode, glaeubiger, mandat: String?
    }
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    override func setUp() {
        OwnPartyRegistry.leeren()
        OwnPartyRegistry.ersetzen([(slotId: "a", iban: "DE87500105172198765432", inhaber: "Karl Mustermann")])
    }
    override func tearDown() { OwnPartyRegistry.leeren() }

    func test_gleicheKategorieWieAufDemIPhone() throws {
        let faelle = try JSONDecoder().decode([Fall].self, from: Data(contentsOf: repo.appendingPathComponent("Tests/Kategoriefaelle.json")))
        XCTAssertGreaterThan(faelle.count, 25)
        for f in faelle {
            let partei = TransactionsResponse.Party(name: f.partei, fullName: f.partei, iban: f.iban, bic: nil)
            var tx = TransactionsResponse.Transaction(
                bookingDate: "2026-11-16", valueDate: "2026-11-16", status: "booked", endToEndId: nil,
                amount: .init(currency: "EUR", amount: String(format: "%.2f", f.betrag).replacingOccurrences(of: ".", with: ",")),
                creditor: f.betrag < 0 ? partei : nil, debtor: f.betrag < 0 ? nil : partei,
                remittanceInformation: f.zweck.map { [$0] }, additionalInformation: f.text, purposeCode: f.zweckcode,
                mandateId: f.mandat, creditorId: f.glaeubiger)
            tx.bankTransactionCode = f.code
            let e = TransactionCategorizer.automatik(tx)
            XCTAssertEqual(e.kategorie, f.erwartet.kategorie, f.name)
            XCTAssertEqual(e.beleg, f.erwartet.beleg, f.name)
            XCTAssertEqual(tx.zahlungsart, f.erwartet.art, f.name)
            if let v = f.erwartet.vertragsart { XCTAssertEqual(TransactionCategorizer.vertragsart(tx.regelbuchung).rawValue, v, f.name) }
        }
    }

    /// Nur wo beide Repos nebeneinanderliegen: Was gemeinsam ist, muss wortgleich sein.
    func test_gemeinsameDateienSindGleich() throws {
        let iphone = repo.deletingLastPathComponent().appendingPathComponent("simplebanking-iphone")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: iphone.path), "Das iPhone-Repo liegt hier nicht.")
        let code = ["Zahlungsart", "Kategorieregeln", "Haendlerschluessel", "Erstattungen", "Faelligkeit", "MerchantNames", "Saldoauswahl", "Vorschau", "Eingaenge", "Hinweisregeln", "Fragerunde", "Verlauf"]
            .map { ("Sources/simplebanking/\($0).swift", "App/\($0).swift") }
        for (mac, dort) in code + [("Sources/simplebanking/Resources/categories_de.json", "App/kategorien.json"),
                                   ("Tests/Rechenfaelle.json", "Tests/Rechenfaelle.json"), ("Tests/Kategoriefaelle.json", "Tests/Kategoriefaelle.json")] {
            XCTAssertEqual(try Data(contentsOf: repo.appendingPathComponent(mac)), try Data(contentsOf: iphone.appendingPathComponent(dort)), mac)
        }
    }
}
