import XCTest
import WidgetDaten
@testable import simplebanking

final class KontostandwidgetTests: XCTestCase {

    private let giro = BankSlot(id: "giro", iban: "DE89370400440532013000", displayName: "Girokonto",
                                logoId: nil, nickname: "Privat", customColor: "#AABBCC")
    private let usd = BankSlot(id: "usd", iban: "DE02120300000000202051", displayName: "Dollarkonto",
                               logoId: nil, currency: "USD")
    private let rewe = BankSlot(id: "rewe", iban: "", displayName: "REWE", logoId: nil, source: .rewe)
    private let neu = BankSlot(id: "neu", iban: "", displayName: "Neues Konto", logoId: nil)
    private let paypal = BankSlot(id: "pp", iban: "", displayName: "PayPal", logoId: nil, source: .paypal)

    private func schnappschuss(_ slots: [BankSlot], _ salden: [String: Double],
                               _ zeiten: [String: Date] = [:]) -> WidgetSchnappschuss {
        Kontostandwidget.schnappschuss(slots: slots, saldo: { salden[$0] }, abgerufen: { zeiten[$0] })
    }

    func test_belegkontenUndKontenOhneSaldo_bleibenDraussen() {
        let s = schnappschuss([giro, rewe, neu, paypal], ["giro": 100, "rewe": 42.5, "pp": 7])
        XCTAssertEqual(s.konten.map(\.name), ["Privat", "PayPal"])
    }

    func test_waehrungUndFarbe_kommenVomKonto() {
        let s = schnappschuss([giro, usd, paypal], ["giro": 1, "usd": 2, "pp": 3])
        XCTAssertEqual(s.konten.map(\.waehrung), ["EUR", "USD", "EUR"])
        XCTAssertEqual(s.konten[0].farbe, "AABBCC", "eigene Farbe ohne #")
        XCTAssertEqual(s.konten[2].farbe, MerchantWash.brandHex(for: .paypal))
    }

    func test_summenJeWaehrung_nieZusammengezaehlt() {
        let s = schnappschuss([giro, usd, paypal], ["giro": 1000, "usd": 1500, "pp": -200])
        XCTAssertEqual(s.summen, [.init(waehrung: "USD", betrag: 1500), .init(waehrung: "EUR", betrag: 800)])
    }

    func test_stand_istDerAeltesteAbruf() {
        let alt = Date(timeIntervalSince1970: 1_000), jung = Date(timeIntervalSince1970: 9_000)
        let s = schnappschuss([giro, usd], ["giro": 1, "usd": 2], ["giro": jung, "usd": alt])
        XCTAssertEqual(s.stand, alt)
    }

    func test_stimmung_jeKonto_undIdBleibtSlotId() {
        let s = Kontostandwidget.schnappschuss(slots: [giro, usd], saldo: { ["giro": -50, "usd": 9000][$0] },
                                               abgerufen: { _ in nil },
                                               stufe: { _, saldo in saldo < 0 ? .overdraft : .veryGood })
        XCTAssertEqual(s.konten.map(\.stimmung), [.dispo, .sehrGut])
        XCTAssertEqual(s.konten.map(\.id), ["giro", "usd"])
    }

    /// „Reicht bis 24.11.“ steht nur da, solange es gilt. Das Widget rechnet nicht selbst und zeichnet sich zu `urteilBis` neu.
    func test_urteilStattStimmung_solangeEsGilt() {
        let bis = Date(timeIntervalSince1970: 2_000)
        let s = Kontostandwidget.schnappschuss(slots: [giro, usd], saldo: { ["giro": 500, "usd": 900][$0] }, abgerufen: { _ in nil },
                                               stufe: { _, _ in .veryGood }, urteil: { $0 == "giro" ? ("Reicht bis 24.11.", bis) : nil })
        XCTAssertEqual([0, 1].map { s.konten[$0].zeile(bis.addingTimeInterval(-1)) }, ["Reicht bis 24.11.", WidgetSchnappschuss.Stimmung.sehrGut.text])
        XCTAssertEqual([0, 1].map { s.konten[$0].zeile(bis) }, [WidgetSchnappschuss.Stimmung.sehrGut.text, WidgetSchnappschuss.Stimmung.sehrGut.text])
    }

    func test_dateiRundreise_undLoeschen() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("widgettest-\(UUID().uuidString)/kontostand.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let s = WidgetSchnappschuss(konten: [.init(id: "a", name: "A", saldo: 12.34, waehrung: "EUR", farbe: nil)],
                                    stand: Date(timeIntervalSince1970: 1_700_000_000))
        try WidgetDaten.schreiben(s, nach: url)
        XCTAssertEqual(WidgetDaten.lesen(von: url), s)
        WidgetDaten.loeschen(url: url)
        XCTAssertNil(WidgetDaten.lesen(von: url))
    }

    /// Ohne diesen Einstiegspunkt startet das Widget und stürzt sofort ab; es taucht nie
    /// in der Auswahl auf, und kein Build meldet einen Fehler.
    func test_widget_linktMitExtensionEinstieg() throws {
        let paket = try String(contentsOf: Quelltext.paketwurzel.appendingPathComponent("Package.swift"),
                               encoding: .utf8)
        XCTAssertTrue(paket.contains("\"-e\", \"-Xlinker\", \"_NSExtensionMain\""))
    }

    /// App und Widget müssen dieselbe Gruppe tragen, sonst liest das Widget ins Leere.
    func test_gruppe_stehtInAllenEntitlements() throws {
        for pfad in ["Sources/simplebanking/simplebanking.entitlements",
                     "Sources/simplebanking/simplebanking-dev.entitlements",
                     "Sources/simplebanking-widget/simplebanking-widget.entitlements"] {
            let text = try String(contentsOf: Quelltext.paketwurzel.appendingPathComponent(pfad), encoding: .utf8)
            XCTAssertTrue(text.contains("<string>\(WidgetDaten.gruppe)</string>"), pfad)
        }
    }
}
