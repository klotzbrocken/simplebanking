import RoutexClient
import XCTest
@testable import simplebanking

// MARK: - Kein fremder Saldo unter dem eigenen Kontonamen
//
// Audit-Befund vom 05.09.2026: Fand die Bank die angefragte IBAN nicht, zeigte der Slot
// den Saldo des erstbesten angebotenen Kontos — die gespeicherte IBAN blieb dabei
// unverändert. Konto A konnte so den Kontostand von Konto B anzeigen.
//
// Geprüft wird das Modell: Ein Slot ohne passendes Konto liefert keinen Saldo, sondern
// die Kennzeichnung. Der Weg dorthin liegt in `makeBalancesResponse`.

final class KontoZuordnungTests: XCTestCase {

    func test_kennzeichnungBedeutetKeinSaldo() {
        let antwort = BalancesResponse(
            ok: false, booked: nil, expected: nil, session: nil, connectionData: nil,
            error: nil, userMessage: nil, scaRequired: nil, kontoNichtInZustimmung: true)

        XCTAssertNil(antwort.booked, "es darf kein Betrag mitkommen")
        XCTAssertFalse(antwort.ok)
        XCTAssertEqual(antwort.kontoNichtInZustimmung, true)
    }

    /// Die Kennzeichnung darf nicht mit „Freigabe nötig" verwechselt werden — sonst
    /// pausierte der Auto-Refresh eine Stunde, obwohl gar keine Freigabe hilft.
    func test_istKeineFreigabeanforderung() {
        let antwort = BalancesResponse(
            ok: false, booked: nil, expected: nil, session: nil, connectionData: nil,
            error: nil, userMessage: nil, scaRequired: nil, kontoNichtInZustimmung: true)
        XCTAssertNil(antwort.scaRequired)
    }

    /// Gegenprobe: Der gewöhnliche Erfolgsfall trägt die Kennzeichnung nicht, sonst
    /// stünde der Hinweis dauerhaft im Fenster.
    func test_normaleAntwortTraegtDieKennzeichnungNicht() {
        let antwort = BalancesResponse(
            ok: true,
            booked: .init(amount: "1234,56", currency: "EUR", balanceType: "booked",
                          creditLimitIncluded: false),
            expected: nil, session: nil, connectionData: nil,
            error: nil, userMessage: nil, scaRequired: nil)
        XCTAssertNil(antwort.kontoNichtInZustimmung)
        XCTAssertNotNil(antwort.booked)
    }

    // MARK: - Der Weg dorthin

    private func antwort(auf iban: String, von konten: [String]) throws -> BalancesResponse {
        let saldo = Balance(amount: 12.34, currency: "EUR", balanceType: .booked)
        return try YaxiService.makeBalancesResponse(
            Balances(balances: konten.map {
                AccountBalances(account: AccountReference(id: .iban($0), currency: "EUR"), balances: [saldo])
            }),
            session: nil, connectionData: nil, requestedIban: iban)
    }

    func test_dasEigeneKontoLiefertSeinenSaldo() throws {
        let a = try antwort(auf: "de02 1203 0000 0000 2020 51", von: ["DE89370400440532013000", "DE02120300000000202051"])
        XCTAssertTrue(a.ok)
        XCTAssertNil(a.kontoNichtInZustimmung)
    }

    func test_nurFremdeKontenGebenKeinenSaldo() throws {
        let a = try antwort(auf: "DE02120300000000202051", von: ["DE89370400440532013000"])
        XCTAssertNil(a.booked)
        XCTAssertEqual(a.kontoNichtInZustimmung, true)
    }

    /// Bis SDK 0.6 stand das Konto dann in `missingAccounts`, seit 0.7 bleibt nur die leere Liste.
    func test_leereListeHeisstKontoNichtInDerZustimmung() throws {
        XCTAssertEqual(try antwort(auf: "DE02120300000000202051", von: []).kontoNichtInZustimmung, true)
    }

    /// Zeigt die App den verfügbaren Stand, bleibt der gebuchte daneben erhalten. Aus der Lücke folgt, ob Vorgemerktes schon abgezogen ist.
    func test_gebuchterStandNebenDemVerfuegbaren() throws {
        let iban = "DE02120300000000202051"
        func antwort(_ salden: [Balance]) throws -> BalancesResponse {
            try YaxiService.makeBalancesResponse(
                Balances(balances: [AccountBalances(account: AccountReference(id: .iban(iban), currency: "EUR"), balances: salden)]),
                session: nil, connectionData: nil, requestedIban: iban)
        }
        let gestern = Balance(amount: 500, currency: "EUR", balanceType: .booked, creditLimitIncluded: false, dateTime: Date(timeIntervalSinceNow: -86_400))
        let jetzt = Balance(amount: 470, currency: "EUR", balanceType: .available, creditLimitIncluded: false, dateTime: Date(timeIntervalSinceNow: -60))
        let beide = try antwort([gestern, jetzt])
        XCTAssertEqual(beide.booked?.amount, "470")
        XCTAssertEqual(beide.gebucht?.amount, "500")
        XCTAssertNil(try antwort([gestern]).gebucht, "der gezeigte Stand ist schon der gebuchte")
        XCTAssertNil(try antwort([jetzt]).gebucht)
    }

    func test_nurNotFoundHeisstKontoUnbekannt() {
        XCTAssertTrue(YaxiService.kontoUnbekannt(RoutexError.notFound))
        XCTAssertFalse(YaxiService.kontoUnbekannt(RoutexError.unauthorized(userMessage: nil)))
        XCTAssertFalse(YaxiService.kontoUnbekannt(HTTPError.noResponse))
    }
}
