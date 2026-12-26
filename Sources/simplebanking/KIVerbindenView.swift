import SwiftUI
import AppKit

/// Einstellungen → Erweiterungen → „Mit KI verbinden": eine Zeile je Client, ein Knopf.
/// Die Logik steht in `KIVerbindung`, hier nur Anzeige und Rückmeldung.
struct KIVerbindenView: View {

    @State private var stand: [KIClient: (Verbindungsstand, MCPClientStore.Client?)] = [:]
    @State private var meldung: [KIClient: (text: String, fehler: Bool)] = [:]
    @State private var bereicheOffen: Set<KIClient> = []
    @State private var sonstige: [MCPClientStore.Client] = []

    private func t(_ de: String, _ en: String) -> String { L10n.t(de, en) }
    private static var titel: String { L10n.t("Mit KI verbinden", "Connect to AI") }

    init() { Einstellungssuche.titel(Self.titel, dazu: "MCP " + KIClient.allCases.map(\.titel).joined(separator: " ")) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsSectionHeader(title: Self.titel, icon: "sparkles")

            Text(t(
                "Ein Klick legt für den Client einen eigenen Zugang an und trägt ihn dort ein. Lesend, bis Du es änderst. Ein getrennter Zugang ist sofort ungültig; ein Programm auf diesem Mac kann die Daten aber weiterhin direkt lesen.",
                "One click creates a dedicated access for the client and adds it there. Read-only until you change it. A disconnected access stops working at once; a program on this Mac can still read the data directly."
            ))
            .font(ThemeFonts.body(size: 11))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            ForEach(KIClient.allCases) { client in
                zeile(client)
                if client != KIClient.allCases.last { Divider() }
            }

            DisclosureGroup {
                andererClient.padding(.top, 6)
            } label: {
                Text(t("Anderer Client …", "Other client …"))
                    .font(ThemeFonts.body(size: 12, weight: .medium))
            }
            .padding(.top, 4)
        }
        .onAppear(perform: neuLaden)
    }

    // MARK: Zeile

    @ViewBuilder
    private func zeile(_ client: KIClient) -> some View {
        let installiert = KIVerbindung.istInstalliert(client)
        let (konfig, zugang) = stand[client] ?? (.fehlt, nil)
        let verbunden = konfig != .fehlt

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: client.symbol)
                    .frame(width: 18)
                    .foregroundColor(installiert ? .primary : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(client.titel).font(ThemeFonts.body(size: 13, weight: .medium))
                    Text(beschreibung(installiert: installiert, konfig: konfig, zugang: zugang))
                        .font(ThemeFonts.body(size: 10.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let m = meldung[client] {
                        Text(m.text)
                            .font(ThemeFonts.body(size: 10.5))
                            .foregroundColor(m.fehler ? .sbRedStrong : .sbGreenStrong)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                if installiert {
                    if verbunden && zugang == nil {
                        // Altbestand oder widerrufener Zugang: weiter erlaubt, Umstellung anbieten.
                        Button(t("Eigenen Zugang einrichten", "Set up own access")) { ausfuehren(client, verbinden: true) }
                            .buttonStyle(.borderedProminent)
                    }
                    if verbunden {
                        Button(t("Trennen", "Disconnect")) { ausfuehren(client, verbinden: false) }
                            .buttonStyle(.bordered)
                    } else {
                        Button(t("Verbinden", "Connect")) { ausfuehren(client, verbinden: true) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }

            if let zugang, verbunden {
                DisclosureGroup(isExpanded: Binding(
                    get: { bereicheOffen.contains(client) },
                    set: { if $0 { bereicheOffen.insert(client) } else { bereicheOffen.remove(client) } }
                )) {
                    bereichsauswahl(zugang).padding(.leading, 4)
                } label: {
                    Text(t("Was darf \(client.titel) lesen?", "What may \(client.titel) read?"))
                        .font(ThemeFonts.body(size: 11))
                }
                .padding(.leading, 28)
            }
        }
        .padding(.vertical, 4)
        .opacity(installiert ? 1 : 0.55)
    }

    private func beschreibung(installiert: Bool, konfig: Verbindungsstand,
                              zugang: MCPClientStore.Client?) -> String {
        guard installiert else { return t("Nicht installiert", "Not installed") }
        switch (konfig, zugang) {
        case (.fehlt, _):
            return t("Nicht verbunden", "Not connected")
        case (.ohneMerkmal, _):
            return t("Verbunden ohne eigenen Zugang: liest alles außer Überweisungsentwürfen.",
                     "Connected without own access: reads everything except transfer drafts.")
        case (.mitMerkmal, nil):
            return t("Eingetragener Zugang ist widerrufen. Neu einrichten, damit es wieder läuft.",
                     "The configured access was revoked. Set it up again to restore it.")
        case (.mitMerkmal, let z?):
            let namen = MCPClientStore.Zugangsbereich.allCases.filter { z.bereiche.contains($0) }.map(\.titel)
            return t("Verbunden", "Connected") + " · "
                + (namen.isEmpty ? t("keine Bereiche", "no scopes") : namen.joined(separator: ", "))
        }
    }

    private func bereichsauswahl(_ zugang: MCPClientStore.Client) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(MCPClientStore.Zugangsbereich.allCases) { bereich in
                if bereich != .ueberweisung || LicenseManager.shared.isLicensedOrDemo {
                    Toggle(isOn: Binding(
                        get: { zugang.bereiche.contains(bereich) },
                        set: { an in
                            var neu = zugang.bereiche
                            if an { neu.insert(bereich) } else { neu.remove(bereich) }
                            try? MCPClientStore.bereicheSetzen(id: zugang.id, bereiche: neu)
                            neuLaden()
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(bereich.titel).font(ThemeFonts.body(size: 11.5))
                            Text(bereich.hinweis)
                                .font(ThemeFonts.body(size: 10))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
        }
    }

    private func ausfuehren(_ client: KIClient, verbinden: Bool) {
        do {
            if verbinden {
                try KIVerbindung.verbinden(client)
                meldung[client] = (client.brauchtNeustart
                    ? t("Verbunden. \(client.titel) einmal neu starten.", "Connected. Restart \(client.titel) once.")
                    : t("Verbunden. Gilt ab der nächsten Sitzung.", "Connected. Applies from the next session."), false)
            } else {
                try KIVerbindung.trennen(client)
                meldung[client] = (t("Getrennt.", "Disconnected."), false)
            }
        } catch {
            meldung[client] = (error.localizedDescription, true)
        }
        neuLaden()
    }

    private func neuLaden() {
        stand = Dictionary(uniqueKeysWithValues: KIClient.allCases.map { ($0, KIVerbindung.stand($0)) })
        sonstige = MCPClientStore.laden().filter { $0.app == nil }
    }

    // MARK: Anderer Client

    private var andererClient: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t(
                "Für AnythingLLM, Cline, Cursor und andere MCP-Clients: Ein Zugang mit eigenem Merkmal, die fertige Konfiguration landet in der Zwischenablage. Das Merkmal wird nur dieses eine Mal angezeigt.",
                "For AnythingLLM, Cline, Cursor and other MCP clients: an access with its own token; the finished configuration goes to the clipboard. The token is shown only this once."
            ))
            .font(ThemeFonts.body(size: 11))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            ForEach(sonstige) { z in
                HStack(spacing: 8) {
                    Image(systemName: z.aktiv ? "key.fill" : "key.slash")
                        .foregroundColor(z.aktiv ? .sbGreenStrong : .secondary)
                    Text(z.name).font(ThemeFonts.body(size: 12))
                    Spacer()
                    if z.aktiv {
                        Button(t("Widerrufen", "Revoke")) { try? MCPClientStore.widerrufen(id: z.id); neuLaden() }
                            .buttonStyle(.bordered)
                    } else {
                        Button(t("Entfernen", "Remove")) { try? MCPClientStore.loeschen(id: z.id); neuLaden() }
                            .buttonStyle(.borderless)
                            .foregroundColor(.secondary)
                    }
                }
            }

            Button(t("Zugang anlegen und Konfiguration kopieren …", "Create access and copy configuration …")) {
                andererZugangAnlegen()
            }
            .buttonStyle(.bordered)
        }
    }

    @MainActor
    private func andererZugangAnlegen() {
        let frage = NSAlert()
        frage.messageText = t("Zugang anlegen", "Grant access")
        frage.informativeText = t("Ein Name hilft Dir später beim Widerrufen, etwa „Cursor“ oder „Laptop“.",
                                  "A name helps you revoke it later, e.g. \u{201C}Cursor\u{201D} or \u{201C}Laptop\u{201D}.")
        let feld = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        feld.stringValue = "MCP-Client"
        frage.accessoryView = feld
        frage.addButton(withTitle: t("Anlegen", "Grant"))
        frage.addButton(withTitle: t("Abbrechen", "Cancel"))
        frage.window.initialFirstResponder = feld
        guard frage.runModal() == .alertFirstButtonReturn else { return }

        do {
            try? MCPInstaller.install()
            let bereiche = Set(MCPClientStore.Zugangsbereich.allCases.filter(\.standardmaessigAn))
            let (_, token) = try MCPClientStore.anlegen(name: feld.stringValue, bereiche: bereiche, gueltigTage: nil)
            let konfig = String(data: try KIKonfiguration.jsonEintragen(nil, befehl: KIVerbindung.serverPfad,
                                                                         token: token), encoding: .utf8) ?? ""
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(konfig, forType: .string)
            neuLaden()

            let fertig = NSAlert()
            fertig.messageText = t("Konfiguration kopiert", "Configuration copied")
            fertig.informativeText = t(
                "In der Zwischenablage liegt der Eintrag „simplebanking“ samt Merkmal. Im Client unter den MCP-Servern einfügen. Das Merkmal ist nirgends gespeichert, nur seine Prüfsumme.",
                "The clipboard holds the \u{201C}simplebanking\u{201D} entry including its token. Paste it into the client's MCP servers. The token is stored nowhere, only its checksum."
            )
            fertig.addButton(withTitle: "OK")
            fertig.runModal()
        } catch {
            let fehler = NSAlert()
            fehler.alertStyle = .warning
            fehler.messageText = t("Zugang konnte nicht angelegt werden", "Could not grant access")
            fehler.informativeText = error.localizedDescription
            fehler.addButton(withTitle: "OK")
            fehler.runModal()
        }
    }
}
