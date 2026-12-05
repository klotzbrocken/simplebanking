import XCTest
import Foundation
@testable import simplebanking

// MARK: - Mit KI verbinden: was die App in fremde Konfigurationsdateien schreibt
//
// Die Dateien gehören Claude Desktop und Codex. Eine Umformung, die dort fremde Server
// oder Einstellungen verliert, legt ein anderes Programm lahm. Deshalb prüfen die Tests
// vor allem, was stehen bleiben muss.

final class KIKonfigurationJSONTests: XCTestCase {

    private let befehl = "/Users/x/.local/bin/simplebanking-mcp"

    private func lesen(_ d: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    }

    func test_eintragenBehaeltFremdeServerUndSchluessel() throws {
        let alt = Data(#"{"globalShortcut":"Cmd+K","mcpServers":{"andere":{"command":"/bin/x"}}}"#.utf8)
        let neu = try lesen(try KIKonfiguration.jsonEintragen(alt, befehl: befehl, token: "abc"))

        XCTAssertEqual(neu["globalShortcut"] as? String, "Cmd+K")
        let server = try XCTUnwrap(neu["mcpServers"] as? [String: Any])
        XCTAssertEqual((server["andere"] as? [String: Any])?["command"] as? String, "/bin/x")
        let eigen = try XCTUnwrap(server["simplebanking"] as? [String: Any])
        XCTAssertEqual(eigen["command"] as? String, befehl)
        XCTAssertEqual((eigen["env"] as? [String: String])?["SIMPLEBANKING_MCP_TOKEN"], "abc")
    }

    func test_eintragenErsetztDenAltbestand() throws {
        let alt = Data(#"{"mcpServers":{"simplebanking":{"command":"/alt"}}}"#.utf8)
        XCTAssertEqual(KIKonfiguration.jsonStand(alt), .ohneMerkmal)
        let neu = try KIKonfiguration.jsonEintragen(alt, befehl: befehl, token: "t1")
        XCTAssertEqual(KIKonfiguration.jsonStand(neu), .mitMerkmal("t1"))
    }

    func test_leereOderFehlendeDateiIstKeinFehler() throws {
        XCTAssertEqual(KIKonfiguration.jsonStand(nil), .fehlt)
        XCTAssertNoThrow(try KIKonfiguration.jsonEintragen(nil, befehl: befehl, token: "t"))
        XCTAssertNoThrow(try KIKonfiguration.jsonEintragen(Data("  \n".utf8), befehl: befehl, token: "t"))
    }

    /// Lieber gar nicht verbinden als eine Datei überschreiben, die man nicht lesen konnte.
    func test_kaputtesJSONWirdNichtUeberschrieben() {
        XCTAssertThrowsError(try KIKonfiguration.jsonEintragen(Data("{ kaputt".utf8), befehl: befehl, token: "t"))
        XCTAssertThrowsError(try KIKonfiguration.jsonEntfernen(Data("{ kaputt".utf8)))
    }

    func test_entfernenLaesstDenRestStehen() throws {
        let alt = try KIKonfiguration.jsonEintragen(
            Data(#"{"mcpServers":{"andere":{"command":"/bin/x"}}}"#.utf8), befehl: befehl, token: "t")
        let neu = try KIKonfiguration.jsonEntfernen(alt)
        XCTAssertEqual(KIKonfiguration.jsonStand(neu), .fehlt)
        XCTAssertNotNil((try lesen(neu)["mcpServers"] as? [String: Any])?["andere"])
    }
}

final class KIKonfigurationTOMLTests: XCTestCase {

    /// Aufbau wie die echte `~/.codex/config.toml` mit dem MCP-Server der ChatGPT-App.
    private let fremd = """
        model = "gpt-5"

        [mcp_servers.node_repl]
        command = "/Applications/ChatGPT.app/node_repl"

        [mcp_servers.node_repl.env]
        CODEX_HOME = "/Users/x/.codex"

        [projects."/Users/x/a"]
        trust_level = "trusted"

        """

    func test_eintragenHaengtEinenBlockAnUndLaesstFremdesStehen() {
        let neu = KIKonfiguration.tomlEintragen(fremd, befehl: "/bin/sb", token: "abc")
        XCTAssertTrue(neu.hasPrefix(fremd.trimmingCharacters(in: .newlines)))
        XCTAssertTrue(neu.contains("[mcp_servers.node_repl.env]\nCODEX_HOME = \"/Users/x/.codex\""))
        XCTAssertTrue(neu.contains("[mcp_servers.simplebanking]\ncommand = \"/bin/sb\""))
        XCTAssertEqual(KIKonfiguration.tomlStand(neu), .mitMerkmal("abc"))
    }

    func test_erneutesEintragenErsetztStattZuStapeln() {
        let einmal = KIKonfiguration.tomlEintragen(fremd, befehl: "/bin/sb", token: "alt")
        let zweimal = KIKonfiguration.tomlEintragen(einmal, befehl: "/bin/sb", token: "neu")
        XCTAssertEqual(zweimal.components(separatedBy: "[mcp_servers.simplebanking]").count, 2)
        XCTAssertEqual(zweimal.components(separatedBy: "[mcp_servers.simplebanking.env]").count, 2)
        XCTAssertEqual(KIKonfiguration.tomlStand(zweimal), .mitMerkmal("neu"))
    }

    /// Unser Block mitten in der Datei: Entfernen nimmt genau ihn und seinen
    /// Unterabschnitt, der folgende fremde Abschnitt bleibt.
    func test_entfernenMittenInDerDatei() {
        let text = """
            [mcp_servers.simplebanking]
            command = "/alt"

            [mcp_servers.simplebanking.env]
            SIMPLEBANKING_MCP_TOKEN = "x"

            [mcp_servers.node_repl]
            command = "/n"

            """
        XCTAssertEqual(KIKonfiguration.tomlStand(text), .mitMerkmal("x"))
        let neu = KIKonfiguration.tomlEntfernen(text)
        XCTAssertFalse(neu.contains("simplebanking"))
        XCTAssertTrue(neu.contains("[mcp_servers.node_repl]\ncommand = \"/n\""))
        XCTAssertEqual(KIKonfiguration.tomlStand(neu), .fehlt)
    }

    func test_altbestandOhneMerkmal() {
        XCTAssertEqual(KIKonfiguration.tomlStand("[mcp_servers.simplebanking]\ncommand = \"/x\"\n"), .ohneMerkmal)
        XCTAssertEqual(KIKonfiguration.tomlStand(""), .fehlt)
    }

    /// Ein Server namens `simplebanking-dev` ist nicht unserer.
    func test_aehnlicherNameIstFremd() {
        let text = "[mcp_servers.simplebanking-dev]\ncommand = \"/dev\"\n"
        XCTAssertEqual(KIKonfiguration.tomlStand(text), .fehlt)
        XCTAssertTrue(KIKonfiguration.tomlEntfernen(text).contains("simplebanking-dev"))
    }

    func test_pfadMitAnfuehrungszeichenWirdMaskiert() {
        let neu = KIKonfiguration.tomlEintragen("", befehl: #"/Users/a "b"/sb"#, token: "t")
        XCTAssertTrue(neu.contains(#"command = "/Users/a \"b\"/sb""#))
    }
}

final class KIZugangBereicheTests: XCTestCase {

    private var gesichert: Data?

    override func setUp() {
        super.setUp()
        gesichert = try? Data(contentsOf: MCPClientStore.dateiURL)
        try? FileManager.default.removeItem(at: MCPClientStore.dateiURL)
    }

    override func tearDown() {
        if let gesichert {
            try? gesichert.write(to: MCPClientStore.dateiURL)
        } else {
            try? FileManager.default.removeItem(at: MCPClientStore.dateiURL)
        }
        super.tearDown()
    }

    /// Bereiche ändern darf das Merkmal nicht verlieren, sonst hörte der verbundene
    /// Client still auf zu arbeiten.
    func test_bereicheSetzenBehaeltMerkmalUndApp() throws {
        let (client, token) = try MCPClientStore.anlegen(name: "Codex", bereiche: [.konten, .auswertung],
                                                         gueltigTage: nil, app: KIClient.codex.rawValue)
        try MCPClientStore.bereicheSetzen(id: client.id, bereiche: [.konten])

        let daten = try Data(contentsOf: MCPClientStore.dateiURL)
        let liste = try XCTUnwrap((try JSONSerialization.jsonObject(with: daten) as? [String: Any])?["clients"] as? [[String: Any]])
        XCTAssertEqual(liste.first?["tokenHash"] as? String, MCPClientStore.hash(token))
        XCTAssertEqual(liste.first?["scopes"] as? [String], ["accounts"])

        let geladen = try XCTUnwrap(MCPClientStore.laden().first)
        XCTAssertEqual(geladen.app, "codex")
        XCTAssertEqual(geladen.bereiche, [.konten])
    }
}
