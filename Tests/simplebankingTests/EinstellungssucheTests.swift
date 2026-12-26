import XCTest
@testable import simplebanking

/// Die Suche in den Einstellungen kennt keine eigene Liste: Jeder Titel meldet sich, wenn die Seiten aufgebaut werden.
@MainActor
final class EinstellungssucheTests: XCTestCase {
    private var sprache: Any?

    override func setUp() async throws {
        sprache = UserDefaults.standard.object(forKey: AppLanguage.storageKey)
        UserDefaults.standard.set(AppLanguage.de.rawValue, forKey: AppLanguage.storageKey)
    }

    override func tearDown() async throws { UserDefaults.standard.set(sprache, forKey: AppLanguage.storageKey) }

    private var index: [Einstellungssuche.Fund] { SettingsView().suchindex(konto: BankSlot(id: "test-suche", iban: "", displayName: "Musterbank")) }

    /// Was unter einer Einstellung steht, gehört zu ihr und nicht zur Zeile darüber.
    func test_titelNehmenIhreTexteMit() {
        let funde = Einstellungssuche.sammle(3, "Bereich", dazu: "Inhalt") {
            Einstellungssuche.text("Vorwort")
            // So kommt eine fertige Zeile an: erst Titel und Untertitel als Text, dann der Titel.
            Einstellungssuche.text("Sprache")
            Einstellungssuche.text("Deutsch oder Englisch")
            Einstellungssuche.titel("Sprache")
            Einstellungssuche.text("Gilt sofort")
            Einstellungssuche.titel("Raycast")
        }
        XCTAssertEqual(funde.map(\.titel), ["Bereich", "Sprache", "Raycast"])
        XCTAssertEqual(funde[0].texte, ["Bereich", "Inhalt", "Vorwort"])
        XCTAssertEqual(funde[1].texte.filter { !$0.isEmpty }, ["Sprache", "Sprache", "Deutsch oder Englisch", "Gilt sofort"])
        Einstellungssuche.titel("Niemand sammelt")
        XCTAssertEqual(Einstellungssuche.sammle(0, "Leer") {}.count, 1)
    }

    func test_passt() {
        for (suche, text, passt) in [
            ("sprache", "Sprache", true), ("ÜBERWEISUNG", "Schnellüberweisung im Flyout", true), ("uberweisung", "Schnellüberweisung im Flyout", true),
            ("cache logo", "Logo-Cache löschen", true), ("logo haus", "Logo-Cache löschen", false),
            ("KI", "KI-Kategorisierung", true), ("ki", "ohne die Cookies deines Browsers", false), ("(cli", "Kommandozeile (CLI)", true),
        ] { XCTAssertEqual(Einstellungssuche.passt(suche, auf: ["", text]), passt, "\(suche) in \(text)") }
    }

    func test_findetEinstellungenAllerSeiten() {
        let index = index
        for (suche, bereich, titel) in [
            ("anmeldung", 0, "Starte bei der Anmeldung"), ("intervall", 1, "Abfrage-Intervall"), ("dispo", 1, "Dispositionskredit"), ("aufrunden", 1, "Aufrunden aktivieren"),
            ("sicherung", 1, "Sicherung"), ("kontoring", 2, "Kontoring anzeigen"), ("sprache", 3, "Sprache"), ("glocke", 3, "Attention Inbox anzeigen"),
            ("passwort", 4, "App-Passwort"), ("mcp", 7, "Mit KI verbinden"), ("raycast", 7, "Raycast"), ("ki", 6, "KI-Kategorisierung"), ("stern", 8, "Unterstützen"), ("protokoll", 5, "Protokollierung"),
        ] { XCTAssertTrue(index.contains { $0.bereich == bereich && $0.titel == titel && Einstellungssuche.passt(suche, auf: $0.texte) }, suche) }
        XCTAssertEqual(Set(index.map(\.id)).count, index.count, "Der Sprung braucht je Seite eindeutige Titel.")
        XCTAssertTrue(index.contains { $0.imKonto && $0.titel == "Persönlicher Puffer" })
    }

    /// Ein Titel aus einem nackten `Text` fehlte in der Suche, und niemand merkte es.
    func test_keinTitelAmSammelnVorbei() throws {
        let quelle = Quelltext.ohneKommentare(try Quelltext.datei("SettingsPanel.swift"))
        XCTAssertNil(quelle.range(of: #"Text\(t\([^)]*\)\)\s*\.font\(ThemeFonts\.body\(size: 13, weight: \.medium\)\)"#, options: .regularExpression), "Dafür gibt es `Einstellungstitel`.")
    }
}
