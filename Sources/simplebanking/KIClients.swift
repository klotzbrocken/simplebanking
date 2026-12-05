import Foundation

// MARK: - Mit KI verbinden
//
// Bis 2.4.0 hieß ein eigener Zugang: Merkmal anlegen, kopieren, von Hand als
// `SIMPLEBANKING_MCP_TOKEN` unter `env` in die Konfiguration des Clients schreiben und
// den Client neu starten. Genau der Schritt, der die Bereiche je Agent erst wirksam
// macht, war der schwierigste. Jetzt schreibt die App ihn selbst.
//
// Oben die reinen Umformungen (testbar, kein Dateizugriff), unten `KIVerbindung`, das
// sie auf die echten Dateien anwendet.

enum KIClient: String, CaseIterable, Identifiable {
    case claudeDesktop = "claude-desktop"
    case claudeCode    = "claude-code"
    case codex         = "codex"

    var id: String { rawValue }

    var titel: String {
        switch self {
        case .claudeDesktop: return "Claude Desktop"
        case .claudeCode:    return "Claude Code"
        case .codex:         return "Codex"
        }
    }

    var symbol: String {
        switch self {
        case .claudeDesktop: return "macwindow"
        case .claudeCode:    return "terminal"
        case .codex:         return "chevron.left.forwardslash.chevron.right"
        }
    }

    /// Claude Code liest die Konfiguration bei jeder neuen Sitzung, die beiden anderen
    /// nur beim Start.
    var brauchtNeustart: Bool { self != .claudeCode }
}

/// Was in der Konfiguration eines Clients über simplebanking steht.
enum Verbindungsstand: Equatable {
    case fehlt
    /// Eintrag aus der Zeit vor den Zugängen: liest alles, was ein Client ohne Merkmal lesen darf.
    case ohneMerkmal
    case mitMerkmal(String)
}

enum KIKonfiguration {

    static let servername = "simplebanking"
    static let tokenVariable = "SIMPLEBANKING_MCP_TOKEN"

    struct Unlesbar: LocalizedError {
        let datei: String
        var errorDescription: String? {
            L10n.t("\(datei) ist kein gültiges JSON. Unverändert gelassen, damit nichts verloren geht.",
                   "\(datei) is not valid JSON. Left unchanged so nothing is lost.")
        }
    }

    // MARK: JSON (Claude Desktop, gelesen auch für Claude Code)

    private static func wurzel(_ daten: Data?, datei: String) throws -> [String: Any] {
        guard let daten, !daten.isEmpty,
              !(String(data: daten, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [:] }
        guard let w = try? JSONSerialization.jsonObject(with: daten) as? [String: Any] else {
            throw Unlesbar(datei: datei)
        }
        return w
    }

    private static func json(_ wurzel: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: wurzel,
                                   options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Setzt den eigenen Eintrag, alle anderen Server und Schlüssel bleiben, wie sie sind.
    static func jsonEintragen(_ alt: Data?, befehl: String, token: String,
                              datei: String = "claude_desktop_config.json") throws -> Data {
        var w = try wurzel(alt, datei: datei)
        var server = w["mcpServers"] as? [String: Any] ?? [:]
        server[servername] = ["command": befehl, "env": [tokenVariable: token]] as [String: Any]
        w["mcpServers"] = server
        return try json(w)
    }

    static func jsonEntfernen(_ alt: Data?, datei: String = "claude_desktop_config.json") throws -> Data {
        var w = try wurzel(alt, datei: datei)
        var server = w["mcpServers"] as? [String: Any] ?? [:]
        server[servername] = nil
        w["mcpServers"] = server
        return try json(w)
    }

    static func jsonStand(_ daten: Data?) -> Verbindungsstand {
        guard let w = try? wurzel(daten, datei: ""),
              let eintrag = (w["mcpServers"] as? [String: Any])?[servername] as? [String: Any] else {
            return .fehlt
        }
        if let token = (eintrag["env"] as? [String: Any])?[tokenVariable] as? String, !token.isEmpty {
            return .mitMerkmal(token)
        }
        return .ohneMerkmal
    }

    // MARK: TOML (Codex)
    //
    // shortcut: kein TOML-Parser, nur Abschnittsgrenzen. Reicht, weil wir den Block selbst
    // schreiben; ein von Hand umgebauter Eintrag in Inline-Tabellen-Form würde nicht erkannt.

    private static let tomlKopf = "mcp_servers.\(servername)"

    /// Name einer Kopfzeile `[a.b]` bzw. `[[a.b]]`, sonst nil.
    private static func tabellenname(_ zeile: String) -> String? {
        let z = zeile.trimmingCharacters(in: .whitespaces)
        guard z.hasPrefix("["), let ende = z.firstIndex(of: "]") else { return nil }
        return z[z.index(after: z.startIndex)..<ende]
            .trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
    }

    private static func istEigen(_ name: String) -> Bool {
        name == tomlKopf || name.hasPrefix(tomlKopf + ".")
    }

    /// Die Zeilen ohne unseren Block, und die Zeilen des Blocks.
    private static func tomlZerlegen(_ text: String) -> (rest: [String], block: [String]) {
        var rest: [String] = [], block: [String] = []
        var drin = false
        for zeile in text.components(separatedBy: "\n") {
            if let name = tabellenname(zeile) { drin = istEigen(name) }
            if drin { block.append(zeile) } else { rest.append(zeile) }
        }
        return (rest, block)
    }

    private static func tomlText(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func tomlEntfernen(_ text: String) -> String {
        var rest = tomlZerlegen(text).rest
        while let letzte = rest.last, letzte.trimmingCharacters(in: .whitespaces).isEmpty { rest.removeLast() }
        return rest.isEmpty ? "" : rest.joined(separator: "\n") + "\n"
    }

    static func tomlEintragen(_ text: String, befehl: String, token: String) -> String {
        let vorher = tomlEntfernen(text)
        let block = """
            [\(tomlKopf)]
            command = \(tomlText(befehl))

            [\(tomlKopf).env]
            \(tokenVariable) = \(tomlText(token))

            """
        return vorher.isEmpty ? block : vorher + "\n" + block
    }

    static func tomlStand(_ text: String) -> Verbindungsstand {
        let block = tomlZerlegen(text).block
        guard !block.isEmpty else { return .fehlt }
        for zeile in block {
            let teile = zeile.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard teile.count == 2, teile[0].hasSuffix(tokenVariable) else { continue }
            let wert = teile[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !wert.isEmpty { return .mitMerkmal(wert) }
        }
        return .ohneMerkmal
    }
}

// MARK: - Auf die echten Dateien anwenden

@MainActor
enum KIVerbindung {

    struct Fehler: LocalizedError {
        let errorDescription: String?
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private static var desktopDatei: URL {
        home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }
    private static var codexDatei: URL { home.appendingPathComponent(".codex/config.toml") }
    /// Claude Code legt Server im Benutzerbereich hier ab. Gelesen, nie geschrieben:
    /// Die Datei gehört dem Programm, geschrieben wird über sein CLI.
    private static var claudeCodeDatei: URL { home.appendingPathComponent(".claude.json") }

    static var serverPfad: String {
        MCPInstaller.isInstalled
            ? MCPInstaller.symlinkURL.path
            : Bundle.main.bundlePath + "/Contents/MacOS/simplebanking-mcp"
    }

    static func istInstalliert(_ client: KIClient) -> Bool {
        let fm = FileManager.default
        switch client {
        case .claudeDesktop:
            return fm.fileExists(atPath: "/Applications/Claude.app")
                || fm.fileExists(atPath: home.appendingPathComponent("Applications/Claude.app").path)
                || fm.fileExists(atPath: desktopDatei.deletingLastPathComponent().path)
        case .claudeCode:
            return claudeBinary() != nil
        case .codex:
            return fm.fileExists(atPath: codexDatei.deletingLastPathComponent().path)
        }
    }

    /// Was in der Konfiguration steht, und welcher Zugang dazu gehört.
    static func stand(_ client: KIClient) -> (Verbindungsstand, MCPClientStore.Client?) {
        let konfig: Verbindungsstand
        switch client {
        case .claudeDesktop: konfig = KIKonfiguration.jsonStand(try? Data(contentsOf: desktopDatei))
        case .claudeCode:    konfig = KIKonfiguration.jsonStand(try? Data(contentsOf: claudeCodeDatei))
        case .codex:
            konfig = KIKonfiguration.tomlStand((try? String(contentsOf: codexDatei, encoding: .utf8)) ?? "")
        }
        let zugang = MCPClientStore.laden().last { $0.app == client.rawValue && $0.aktiv }
        return (konfig, zugang)
    }

    /// Legt einen eigenen Zugang an und schreibt ihn in die Konfiguration des Clients.
    /// Ein vorhandener Zugang dieses Clients wird ersetzt, nicht gestapelt.
    static func verbinden(_ client: KIClient) throws {
        try? MCPInstaller.install()
        let vorherige = MCPClientStore.laden().filter { $0.app == client.rawValue && $0.aktiv }

        let bereiche = Set(MCPClientStore.Zugangsbereich.allCases.filter(\.standardmaessigAn))
        let (neu, token) = try MCPClientStore.anlegen(name: client.titel, bereiche: bereiche,
                                                      gueltigTage: nil, app: client.rawValue)
        do {
            try eintragen(client, token: token)
        } catch {
            // Kein Zugang, der in keiner Konfiguration steht.
            try? MCPClientStore.loeschen(id: neu.id)
            throw error
        }
        for alt in vorherige { try? MCPClientStore.widerrufen(id: alt.id) }
    }

    static func trennen(_ client: KIClient) throws {
        switch client {
        case .claudeDesktop:
            try schreiben(desktopDatei, try KIKonfiguration.jsonEntfernen(try? Data(contentsOf: desktopDatei)))
        case .claudeCode:
            _ = try claude(["mcp", "remove", "-s", "user", KIKonfiguration.servername])
        case .codex:
            let alt = (try? String(contentsOf: codexDatei, encoding: .utf8)) ?? ""
            try schreiben(codexDatei, Data(KIKonfiguration.tomlEntfernen(alt).utf8))
        }
        for z in MCPClientStore.laden() where z.app == client.rawValue && z.aktiv {
            try? MCPClientStore.widerrufen(id: z.id)
        }
    }

    // MARK: Schreiben

    private static func eintragen(_ client: KIClient, token: String) throws {
        let befehl = serverPfad
        switch client {
        case .claudeDesktop:
            let alt = try? Data(contentsOf: desktopDatei)
            try schreiben(desktopDatei, try KIKonfiguration.jsonEintragen(alt, befehl: befehl, token: token))
        case .claudeCode:
            // Vorhandenen Eintrag erst entfernen: `add` lehnt einen bestehenden Namen ab.
            _ = try? claude(["mcp", "remove", "-s", "user", KIKonfiguration.servername])
            // `-e` nach dem Namen: Die Option nimmt mehrere Werte und schluckte sonst den Namen.
            let status = try claude(["mcp", "add", "-s", "user", KIKonfiguration.servername,
                                     "-e", "\(KIKonfiguration.tokenVariable)=\(token)", "--", befehl])
            guard status == 0 else {
                throw Fehler(errorDescription: L10n.t("claude mcp add ist fehlgeschlagen (Status \(status)).",
                                                      "claude mcp add failed (status \(status))."))
            }
        case .codex:
            let alt = (try? String(contentsOf: codexDatei, encoding: .utf8)) ?? ""
            try schreiben(codexDatei, Data(KIKonfiguration.tomlEintragen(alt, befehl: befehl, token: token).utf8))
        }
    }

    /// Schreibt atomar und legt vorher eine Sicherung der alten Fassung daneben.
    private static func schreiben(_ url: URL, _ daten: Data) throws {
        let fm = FileManager.default
        if let alt = try? Data(contentsOf: url), !alt.isEmpty {
            let sicherung = url.deletingPathExtension().appendingPathExtension("backup." + url.pathExtension)
            try? alt.write(to: sicherung, options: .atomic)
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try daten.write(to: url, options: .atomic)
    }

    // MARK: Claude-CLI

    /// Sucht das `claude`-Programm an den üblichen Orten (GUI-Apps erben den Shell-PATH nicht).
    static func claudeBinary() -> String? {
        let fm = FileManager.default
        var kandidaten = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map { "\($0)/claude" }
        let h = home.path
        kandidaten += ["\(h)/.local/bin/claude", "\(h)/.claude/local/claude",
                       "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return kandidaten.first { fm.isExecutableFile(atPath: $0) }
    }

    private static func claude(_ argumente: [String]) throws -> Int32 {
        guard let pfad = claudeBinary() else {
            throw Fehler(errorDescription: L10n.t("Das Programm „claude“ wurde nicht gefunden.",
                                                  "The \u{201C}claude\u{201D} program was not found."))
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: pfad)
        p.arguments = argumente
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
}
