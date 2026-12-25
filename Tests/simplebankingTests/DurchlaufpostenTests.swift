import XCTest
@testable import simplebanking

/// Gemeldet am 01.10.2026: In „Noch offen" stand ein großer Posten „PayPal, monatlich",
/// den es nicht gibt.
///
/// Dahinter lagen zwei Einkäufe in verschiedenen Läden, beide mit dem Verwendungszweck
/// „…/PP.1234.PP/. , Ihr Einkauf bei " — ohne Namen dahinter.
/// `MerchantResolver` konnte keinen Empfänger herausziehen, also blieb der Dienstleister
/// selbst als Händler stehen, und zwei zufällig ähnlich große Beträge ergaben eine
/// „monatliche Fixkostenposition".
///
/// Zwei unabhängige Fehler trafen hier zusammen, und beide sind einzeln wirksam:
/// 1. Ein Zahlungsdienstleister ist kein Empfänger (`istDurchlaufposten`).
/// 2. Zwei Beträge belegen keine Regelmäßigkeit, wenn sie sich fast um das Doppelte
///    unterscheiden (`ErkennungBeiZweiBuchungenTests`).
final class DurchlaufpostenTests: XCTestCase {

    // MARK: - Was ein Durchlaufposten ist

    func test_dieGemeldetenFaelle() {
        XCTAssertTrue(FixedCostsAnalyzer.istDurchlaufposten("PayPal"))
        XCTAssertTrue(FixedCostsAnalyzer.istDurchlaufposten("PayPal Europe"))
        XCTAssertTrue(FixedCostsAnalyzer.istDurchlaufposten("Stichting Mollie"))
    }

    func test_weitereDienstleister() {
        for name in ["Klarna Bank", "Klarna AB", "Adyen", "Stripe", "SumUp",
                     "Amazon Payments", "Google Pay", "Apple Pay", "Concardis",
                     "Unzer GmbH", "Shopify Payments", "Mollie B.V."] {
            XCTAssertTrue(FixedCostsAnalyzer.istDurchlaufposten(name), name)
        }
    }

    func test_schreibweiseUndZeichenEntscheidenNicht() {
        XCTAssertTrue(FixedCostsAnalyzer.istDurchlaufposten("PAYPAL"))
        XCTAssertTrue(FixedCostsAnalyzer.istDurchlaufposten("Pay-Pal") == false,
                      "nur die zusammengeschriebene Marke, nicht jede Trennvariante")
        XCTAssertTrue(FixedCostsAnalyzer.istDurchlaufposten("PayPal (Europe) S.à r.l."))
    }

    // MARK: - Und was keiner ist

    /// Der wichtigste Test hier. Wird der Shop erkannt, heißt die Gruppe nach ihm — und
    /// genau diese Posten sind echte Abos, etwa „Google" über PayPal oder „Anthropic" über
    /// Klarna. Sie müssen bleiben.
    func test_derErkannteShopBleibt() {
        for name in ["Google", "Google Store", "Anthropic", "Netflix", "Apple",
                     "Amazon", "Zalando", "Rossmann"] {
            XCTAssertFalse(FixedCostsAnalyzer.istDurchlaufposten(name), name)
        }
    }

    /// Teilwörter dürfen nicht treffen.
    func test_teilwoerterTreffenNicht() {
        XCTAssertFalse(FixedCostsAnalyzer.istDurchlaufposten("Paypalooza GmbH"))
        XCTAssertFalse(FixedCostsAnalyzer.istDurchlaufposten("Stripemaster"))
        XCTAssertFalse(FixedCostsAnalyzer.istDurchlaufposten("Nexidental"))
    }

    func test_leererNameIstKeinDurchlaufposten() {
        XCTAssertFalse(FixedCostsAnalyzer.istDurchlaufposten(""))
        XCTAssertFalse(FixedCostsAnalyzer.istDurchlaufposten("   "))
    }

    // MARK: - Am Analysepfad

    private func buchung(_ datum: String, _ betrag: Double, empfaenger: String,
                         zweck: String) -> TransactionsResponse.Transaction {
        TransactionsResponse.Transaction(
            bookingDate: datum, valueDate: datum, status: "booked", endToEndId: nil,
            amount: TransactionsResponse.Amount(currency: "EUR",
                                                amount: String(format: "%.2f", -betrag)),
            creditor: TransactionsResponse.Party(name: empfaenger, iban: "DE02120300000000202051", bic: nil),
            debtor: nil, remittanceInformation: [zweck],
            additionalInformation: nil, purposeCode: nil)
    }

    /// Der gemeldete Fall, Ende zu Ende: Diese beiden Buchungen dürfen keine
    /// Fixkostenposition ergeben.
    func test_zweiFremdeEinkaeufeUeberPayPal_ergebenKeineFixkosten() {
        let tx = [buchung("2026-08-10", 300.00, empfaenger: "PayPal Europe",
                          zweck: "4567891234567/PP.1234.PP/. , Ihr Einkauf bei "),
                  buchung("2026-09-10", 520.00, empfaenger: "PayPal Europe",
                          zweck: "5678912345678/PP.1234.PP/. , Ihr Einkauf bei ")]
        let gefunden = FixedCostsAnalyzer.analyze(transactions: tx, jetzt: stichtag("2026-09-15"))
        XCTAssertTrue(gefunden.isEmpty,
                      "gefunden: \(gefunden.map { "\($0.merchant) \($0.averageAmount)" })")
    }

    /// Auch gleich hohe Beträge ändern daran nichts — die Gruppe ist schon vom Begriff her
    /// keine. Dieser Test hält fest, dass die Dienstleister-Regel **ohne** die Varianz
    /// wirkt und nicht bloß ein Nebeneffekt der engeren Schranke ist.
    func test_auchGleicheBetraegeUeberPayPal_ergebenKeineFixkosten() {
        let tx = [buchung("2026-07-09", 50.00, empfaenger: "PayPal Europe", zweck: "PP.1234.PP/. , Ihr Einkauf bei "),
                  buchung("2026-08-09", 50.00, empfaenger: "PayPal Europe", zweck: "PP.1234.PP/. , Ihr Einkauf bei "),
                  buchung("2026-09-09", 50.00, empfaenger: "PayPal Europe", zweck: "PP.1234.PP/. , Ihr Einkauf bei ")]
        XCTAssertTrue(FixedCostsAnalyzer.analyze(transactions: tx, jetzt: stichtag("2026-09-15")).isEmpty)
    }

    /// Gegenprobe am Analysepfad: Steht der Shop im Verwendungszweck, bleibt der Posten.
    func test_erkannterShopUeberPayPal_bleibtEineFixkostenposition() {
        let tx = [buchung("2026-08-10", 9.99, empfaenger: "PayPal Europe",
                          zweck: "6789123456789/PP.1234.PP/. Google, Ihr Einkauf bei Google"),
                  buchung("2026-09-10", 9.99, empfaenger: "PayPal Europe",
                          zweck: "7891234567891/PP.1234.PP/. Google, Ihr Einkauf bei Google")]
        let gefunden = FixedCostsAnalyzer.analyze(transactions: tx, jetzt: stichtag("2026-09-15"))
        XCTAssertEqual(gefunden.count, 1, "der erkannte Shop muss bleiben")
        XCTAssertFalse(gefunden.first.map { FixedCostsAnalyzer.istDurchlaufposten($0.merchant) } ?? true)
    }
}
