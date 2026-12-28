import XCTest
@testable import simplebanking

// MARK: - Die Highlights im „Was ist neu"-Fenster
//
// Der Zusammenhang, der leicht auseinanderläuft: `WhatsNewContent.highlights(for:)`
// schaltet über `CFBundleShortVersionString`. Fehlt der `case`, liefert die Funktion nil,
// das Fenster erscheint gar nicht — und mit ihm nicht die Newsletter-Anmeldung in dessen
// Fuß. Nichts schlägt fehl, es passiert einfach nichts. Genau deshalb steht das als
// Schritt 0 in RELEASING; hier ist der Wächter dazu.

@MainActor
final class WhatsNewInhaltTests: XCTestCase {

    /// Die Version, die ausgeliefert wird, muss Highlights haben. Bricht der Test, wurde
    /// `VERSION_BASE` erhöht, ohne den `case` nachzuziehen — genau der Fehler, den
    /// Schritt 0 in RELEASING verhindern soll.
    ///
    /// Gelesen wird `build-app.sh`, nicht `Bundle.main`: Im Testlauf ist das Bundle der
    /// XCTest-Runner, dessen Version („16.0") mit der App nichts zu tun hat.
    func test_auszuliefernedeVersionHatHighlights() throws {
        let skript = try String(
            contentsOf: Quelltext.paketwurzel.appendingPathComponent("build-app.sh"),
            encoding: .utf8)
        let zeile = try XCTUnwrap(
            skript.split(separator: "\n").first { $0.hasPrefix("VERSION_BASE=") },
            "VERSION_BASE steht nicht mehr in build-app.sh — dieser Test braucht einen neuen Anker."
        )
        // Die Zeile lautet VERSION_BASE="${VERSION_BASE:-2.0.2}" — gesucht ist der
        // Vorgabewert hinter dem `:-`, nicht die Shell-Ersetzung drumherum.
        let roh = zeile.replacingOccurrences(of: "VERSION_BASE=", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t"))
        let version: String
        if let start = roh.range(of: ":-"), let ende = roh.range(of: "}", range: start.upperBound..<roh.endIndex) {
            version = String(roh[start.upperBound..<ende.lowerBound])
        } else {
            version = roh
        }

        XCTAssertFalse(version.isEmpty)
        XCTAssertNotNil(WhatsNewContent.highlights(for: version),
                        "Für \(version) fehlen die Highlights — das Fenster erschiene beim Update nicht, und mit ihm nicht die Newsletter-Anmeldung in dessen Fuß.")
    }

    func test_202_hatDieNeuerungenDieserRunde() throws {
        let items = try XCTUnwrap(WhatsNewContent.highlights(for: "2.0.2"))
        let text = items.map { $0.title + " " + $0.description }.joined(separator: "\n")

        XCTAssertTrue(text.contains("bunq"), "bunq fehlt")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("importieren"), "Theme-Import fehlt")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Labor"), "das Labor-Feature fehlt")
    }

    /// Ein Labor-Feature ohne den Hinweis, dass es aus ist und wo man es einschaltet,
    /// erzeugt nur Suchen. Beides muss im Text stehen.
    func test_laborFeature_nenntSchalterUndStandard() throws {
        let items = try XCTUnwrap(WhatsNewContent.highlights(for: "2.0.2"))
        let labor = try XCTUnwrap(items.first { $0.description.localizedCaseInsensitiveContains("Labor") })
        XCTAssertTrue(labor.description.localizedCaseInsensitiveContains("aus"),
                      "der Standardzustand fehlt")
        XCTAssertTrue(labor.description.localizedCaseInsensitiveContains("Einstellungen"),
                      "der Weg zum Schalter fehlt")
    }

    /// bunq-Nutzer müssen einmalig neu einrichten — das darf nicht erst auffallen,
    /// wenn der Abruf scheitert.
    func test_bunq_nenntDieNeueinrichtung() throws {
        let items = try XCTUnwrap(WhatsNewContent.highlights(for: "2.0.2"))
        let bunq = try XCTUnwrap(items.first { $0.description.contains("bunq") })
        XCTAssertTrue(bunq.description.localizedCaseInsensitiveContains("neu eingerichtet"),
                      "die nötige Neueinrichtung wird verschwiegen")
    }

    /// Jeder Eintrag braucht Symbol, Titel und Text — ein leeres Feld fällt im Fenster
    /// als Loch auf, nicht als Fehler.
    func test_keineLeerenFelder() throws {
        for version in ["2.0.2", "2.0.1", "1.5.0"] {
            let items = try XCTUnwrap(WhatsNewContent.highlights(for: version), version)
            XCTAssertFalse(items.isEmpty, version)
            for item in items {
                XCTAssertFalse(item.icon.isEmpty, "\(version): Symbol fehlt")
                XCTAssertFalse(item.title.isEmpty, "\(version): Titel fehlt")
                XCTAssertFalse(item.description.isEmpty, "\(version): Text fehlt bei „\(item.title)")
            }
        }
    }

    /// Seit 2.3.0 sind die Texte kurz: höchstens 300 Zeichen. Das Fenster geht beim
    /// Update auf und wird gelesen, nicht studiert. Die älteren Einträge stammen aus der
    /// Zeit davor und bleiben, wie sie sind.
    func test_neueTexteBleibenKurz() throws {
        for version in ["2.3.0", "2.4.0", "2.5.0", "2.6.0", "2.6.1"] {
            let items = try XCTUnwrap(WhatsNewContent.highlights(for: version))
            XCTAssertFalse(items.isEmpty)
            for item in items {
                XCTAssertLessThanOrEqual(
                    item.description.count, 300,
                    "\(version) \(item.title): \(item.description.count) Zeichen")
            }
        }
    }

    func test_240_hatSiebenEintraege() throws {
        XCTAssertEqual(try XCTUnwrap(WhatsNewContent.highlights(for: "2.4.0")).count, 7)
    }

    /// Jeder Eintrag von 2.3.0 trägt Symbol, Titel und beide Sprachen.
    func test_230_istVollstaendig() throws {
        let items = try XCTUnwrap(WhatsNewContent.highlights(for: "2.3.0"))
        XCTAssertEqual(items.count, 4)
        for item in items {
            XCTAssertFalse(item.icon.isEmpty)
            XCTAssertFalse(item.title.isEmpty)
            XCTAssertFalse(item.description.isEmpty)
        }
    }

    /// 2.5.1 bringt das Kontostand-Widget vorneweg und reicht 2.5.0 darunter weiter.
    /// Wer von 2.5.0 kommt, bekommt das Fenster also wieder, wegen des Widgets.
    func test_251_widgetVorneweg() throws {
        let items = try XCTUnwrap(WhatsNewContent.highlights(for: "2.5.1"))
        XCTAssertEqual(items.count, try XCTUnwrap(WhatsNewContent.highlights(for: "2.5.0")).count + 1)
        XCTAssertFalse(WhatsNewContent.gleicherInhalt("2.5.0", "2.5.1"))
        XCTAssertFalse(WhatsNewContent.gleicherInhalt("2.4.0", "2.5.1"))
        XCTAssertFalse(WhatsNewContent.gleicherInhalt("0.0.1", "2.5.1"))
    }

    /// Wer 2.5.1 schon hat, muss das Fenster für 2.5.2 wieder sehen.
    func test_252_zweiNeueVorneweg() throws {
        let items = try XCTUnwrap(WhatsNewContent.highlights(for: "2.5.2"))
        XCTAssertEqual(items.count, try XCTUnwrap(WhatsNewContent.highlights(for: "2.5.1")).count + 2)
        XCTAssertFalse(WhatsNewContent.gleicherInhalt("2.5.1", "2.5.2"))
        for item in items.prefix(2) {
            XCTAssertLessThanOrEqual(item.description.count, 300, item.title)
        }
    }

    /// Wer 2.6.0 von Hand geladen hat, muss das Fenster für das Kontowetter wieder sehen.
    func test_261_wetterVorneweg() throws {
        let items = try XCTUnwrap(WhatsNewContent.highlights(for: "2.6.1"))
        XCTAssertEqual(items.count, try XCTUnwrap(WhatsNewContent.highlights(for: "2.6.0")).count + 1)
        XCTAssertFalse(WhatsNewContent.gleicherInhalt("2.6.0", "2.6.1"))
        XCTAssertTrue(items[0].description.contains("Finanzen"), "der Weg zurück zum Ring fehlt")
    }

    /// Versionen ohne kuratierte Highlights zeigen bewusst kein Fenster.
    func test_unbekannteVersion_zeigtNichts() {
        XCTAssertNil(WhatsNewContent.highlights(for: "0.0.1"))
    }
}
