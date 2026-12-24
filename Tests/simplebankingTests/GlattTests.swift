import XCTest
@testable import simplebanking

/// Aufrunden „glatt": Prüfsteine aus dem Konzept. IBANs sind synthetisch (Lehrbuch-IBAN
/// und zwei daraus abgeleitete mit gültiger Prüfziffer).
final class GlattTests: XCTestCase {

    private let spar = "DE89370400440532013000"
    private let gleicheBlz = "DE62370400440532013001"
    private let andereBlz = "DE54100000000000012345"

    private func tx(_ betrag: Double, an iban: String?, am tag: String = "2026-12-24",
                    status: String = "booked", zweck: String = "Aufrunden 24.12.") -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: tag, valueDate: tag, status: status, endToEndId: UUID().uuidString,
            amount: .init(currency: "EUR", amount: String(format: "%.2f", betrag)),
            creditor: .init(name: "Sparkonto", iban: iban, bic: nil), debtor: nil,
            remittanceInformation: [zweck], additionalInformation: nil, purposeCode: nil)
    }

    // MARK: Rundung

    func test_saldo_wirdAbgerundet_uebertragIstDerRest() {
        XCTAssertEqual(Glatt.saldo(3881.22, schrittCents: 500), 3880)
        XCTAssertEqual(Glatt.uebertragCents(3881.22, schrittCents: 500), 122)
        XCTAssertEqual(Glatt.saldo(3881.22, schrittCents: 1000), 3880)
        XCTAssertEqual(Glatt.saldo(3881.22, schrittCents: 100), 3881)
    }

    func test_glatterSaldo_bleibt_keinUebertrag() {
        XCTAssertEqual(Glatt.saldo(3880, schrittCents: 500), 3880)
        XCTAssertEqual(Glatt.angebot(saldo: 3880, schrittCents: 500, sparIban: spar), .gesperrt(.allesGlatt))
    }

    func test_imMinus_nachUntenGerundet_keinUebertrag() {
        XCTAssertEqual(Glatt.saldo(-123.40, schrittCents: 500), -125)
        XCTAssertEqual(Glatt.uebertragCents(-123.40, schrittCents: 500), 0)
        XCTAssertEqual(Glatt.angebot(saldo: -123.40, schrittCents: 500, sparIban: spar), .gesperrt(.imMinus))
    }

    func test_buchungen_kaufmaennischInGanzenEuro() {
        XCTAssertEqual(Glatt.buchung(-33.21), -33)
        XCTAssertEqual(Glatt.buchung(-33.50), -34)
        XCTAssertEqual(Glatt.buchung(2345.67), 2346)
        XCTAssertEqual(Glatt.text(-125), "-125 €")
        XCTAssertEqual(Glatt.text(3880), "3.880 €")
    }

    /// Summen aus exakten Werten runden, nie aus gerundeten Einzelwerten.
    func test_summe_ausExaktenWerten() {
        let summe = Array(repeating: -2.30, count: 10).reduce(0, +)
        XCTAssertEqual(Glatt.buchung(summe), -23)
    }

    // MARK: Angebot

    func test_angebot_reihenfolgeDerSperren() {
        XCTAssertEqual(Glatt.angebot(saldo: 3881.22, schrittCents: 500, sparIban: nil), .gesperrt(.keinSparkonto))
        XCTAssertEqual(Glatt.angebot(saldo: 3881.22, schrittCents: 500, sparIban: "DE00 kaputt"), .gesperrt(.keinSparkonto))
        XCTAssertEqual(Glatt.angebot(saldo: 3881.22, schrittCents: 500, sparIban: spar, unterwegs: true), .gesperrt(.unterwegs))
        XCTAssertEqual(Glatt.angebot(saldo: nil, schrittCents: 500, sparIban: spar), .gesperrt(.imMinus))
        XCTAssertEqual(Glatt.angebot(saldo: 3881.22, schrittCents: 500, sparIban: spar, bisGehalt: -10), .gesperrt(.knappBisGehalt))
        XCTAssertEqual(Glatt.angebot(saldo: 3881.22, schrittCents: 500, sparIban: spar, verfuegbar: 1), .gesperrt(.imMinus))
        XCTAssertEqual(Glatt.angebot(saldo: 3880.40, schrittCents: 500, sparIban: spar), .gesperrt(.zuKlein))
        XCTAssertEqual(Glatt.angebot(saldo: 3881.22, schrittCents: 500, sparIban: spar, verfuegbar: 3800, bisGehalt: 500),
                       .senden(cents: 122))
    }

    // MARK: Doppelsperre

    func test_unterwegs_erledigtErstMitGebuchterBuchung() {
        let start = ISO8601DateFormatter().date(from: "2026-12-24T09:00:00Z") ?? Date()
        let u = Glatt.Unterwegs(cents: 122, iban: spar, zeit: start)
        let gleich = start.addingTimeInterval(60)
        XCTAssertFalse(Glatt.istErledigt(u, buchungen: [], jetzt: gleich))
        XCTAssertFalse(Glatt.istErledigt(u, buchungen: [tx(-1.22, an: spar, status: "pending")], jetzt: gleich))
        XCTAssertFalse(Glatt.istErledigt(u, buchungen: [tx(-1.22, an: andereBlz)], jetzt: gleich))
        XCTAssertFalse(Glatt.istErledigt(u, buchungen: [tx(-1.22, an: spar, am: "2026-12-01")], jetzt: gleich))
        XCTAssertTrue(Glatt.istErledigt(u, buchungen: [tx(-1.22, an: spar)], jetzt: gleich))
        // Erscheint die Buchung nie, gibt die Sperre nach fünf Tagen nach.
        XCTAssertTrue(Glatt.istErledigt(u, buchungen: [], jetzt: start.addingTimeInterval(6 * 86_400)))
    }

    func test_unterwegs_speichernUndLoeschen() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "GlattTests-\(UUID().uuidString)"))
        let u = Glatt.Unterwegs(cents: 122, iban: spar, zeit: Date(timeIntervalSince1970: 0))
        Glatt.merke(u, slotId: "a", defaults: defaults)
        XCTAssertEqual(Glatt.unterwegs(slotId: "a", defaults: defaults), u)
        XCTAssertNil(Glatt.unterwegs(slotId: "b", defaults: defaults))
        Glatt.merke(nil, slotId: "a", defaults: defaults)
        XCTAssertNil(Glatt.unterwegs(slotId: "a", defaults: defaults))
    }

    // MARK: Einstellungen

    func test_gespart_zaehltNurAufrundenAnsSparkonto() {
        let buchungen = [
            tx(-1.22, an: spar, am: "2026-11-03"),
            tx(-2.50, an: spar, am: "2026-10-14"),
            tx(-100, an: spar, zweck: "Monatsrate"),
            tx(-3.00, an: andereBlz),
            tx(-4.00, an: spar, status: "pending"),
        ]
        let g = Glatt.gespart(buchungen: buchungen, sparIban: spar)
        XCTAssertEqual(g.cents, 372)
        XCTAssertEqual(g.seit, "2026-10-14")
    }

    func test_gleicheBank_anDerBankleitzahl() {
        XCTAssertTrue(Glatt.gleicheBank(spar, gleicheBlz))
        XCTAssertTrue(Glatt.gleicheBank("de89 3704 0044 0532 0130 00", gleicheBlz))
        XCTAssertFalse(Glatt.gleicheBank(spar, andereBlz))
        XCTAssertFalse(Glatt.gleicheBank(nil, spar))
    }

    func test_standardSchritt_fuerAlteEinstellungen() throws {
        // Gespeichert vor 2.6: nur der alte Schritt je Buchung, kein neuer Schlüssel.
        let alt = #"{"roundupEnabled": true, "roundupStepCents": 100}"#.data(using: .utf8) ?? Data()
        let s = try JSONDecoder().decode(BankSlotSettings.self, from: alt)
        XCTAssertTrue(s.roundupEnabled)
        XCTAssertEqual(s.glattSchrittCents, 500)
    }

    // MARK: Zahltag glätten

    private let kalender: Calendar = {
        var k = Calendar(identifier: .gregorian)
        k.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return k
    }()

    private func datum(_ t: String) -> Date {
        let f = DateFormatter()
        f.calendar = kalender
        f.timeZone = kalender.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: t) ?? Date()
    }

    func test_zahltag_glaettetAuf50Euro() {
        let z = Glatt.zahltag(saldo: 4127.63, schrittCents: 500, verfuegbar: 4127.63, bisGehalt: 2000,
                              gehaltEingang: datum("2026-12-01"), schonGeglaettet: nil,
                              heute: datum("2026-12-02"), kalender: kalender)
        XCTAssertEqual(z?.ziel, 4100)
        XCTAssertEqual(z?.cents, 2763)
    }

    func test_zahltag_nurKurzNachDemGehaltUndNurEinmal() {
        func z(_ heute: String, schon: String? = nil) -> Glatt.Zahltag? {
            Glatt.zahltag(saldo: 4127.63, schrittCents: 500, verfuegbar: nil, bisGehalt: nil,
                          gehaltEingang: datum("2026-12-01"), schonGeglaettet: schon,
                          heute: datum(heute), kalender: kalender)
        }
        XCTAssertNotNil(z("2026-12-03"))
        XCTAssertNil(z("2026-12-04"), "drei Tage danach ist kein Zahltag mehr")
        XCTAssertNil(z("2026-12-02", schon: "2026-12-01"), "pro Gehalt einmal")
        XCTAssertNil(Glatt.zahltag(saldo: 4127.63, schrittCents: 500, verfuegbar: nil, bisGehalt: nil,
                                   gehaltEingang: nil, schonGeglaettet: nil, heute: datum("2026-12-02")))
    }

    func test_zahltag_schutzregeln() {
        func z(_ saldo: Double, verfuegbar: Double? = nil, bisGehalt: Double? = nil) -> Glatt.Zahltag? {
            Glatt.zahltag(saldo: saldo, schrittCents: 500, verfuegbar: verfuegbar, bisGehalt: bisGehalt,
                          gehaltEingang: datum("2026-12-01"), schonGeglaettet: nil,
                          heute: datum("2026-12-01"), kalender: kalender)
        }
        XCTAssertNil(z(4101.22), "nicht mehr als der normale Übertrag")
        XCTAssertNil(z(-20), "im Minus")
        XCTAssertNil(z(4127.63, verfuegbar: 20), "Vormerkungen fressen den Betrag")
        XCTAssertNil(z(4127.63, bisGehalt: 10), "bis zum Gehalt reicht es dann nicht")
    }
}
