import SwiftUI

/// Hinter dem Stift in den Buchungsdetails: der Name für diese Buchung oder, auf Wunsch, für das Konto.
/// Nichts davon wirkt, bevor du speicherst.
struct HaendlerEditor: View {
    let buchung: TransactionsResponse.Transaction
    let konto: String
    let kontoTitel: String
    @Environment(\.dismiss) private var schliessen
    @State private var lage: Haendlernamen.Lage
    @State private var name: String
    @State private var anfang: String
    @State private var merken = false
    /// Alle Buchungen mit demselben Banktext, sobald sie gelesen sind.
    @State private var passende: [TransactionsResponse.Transaction]?
    /// Die Reichweite, die gerade zu lesen ist. Gespeichert wird nur genau sie.
    @State private var gezeigt: Haendlernamen.Reichweite?
    @State private var laeuft = false
    @State private var verwerfen = false
    @State private var zuruecknehmen = false
    @State private var vergessen = false
    @State private var liste = false
    @State private var meldung: String?

    init(buchung: TransactionsResponse.Transaction, konto: String, kontoTitel: String, lage: Haendlernamen.Lage) {
        (self.buchung, self.konto, self.kontoTitel) = (buchung, konto, kontoTitel)
        _lage = State(initialValue: lage)
        _name = State(initialValue: lage.name)
        _anfang = State(initialValue: lage.name)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Händlernamen ändern").font(.headline).padding(.top, 16)
            Form {
                angaben
                geltung
                verwaltung
            }
            .formStyle(.grouped)
            HStack {
                Button("Abbrechen", role: .cancel) { if veraendert { verwerfen = true } else { schliessen() } }
                    .keyboardShortcut(.cancelAction)
                    .confirmationDialog("Änderung verwerfen?", isPresented: $verwerfen) {
                        Button("Verwerfen", role: .destructive) { schliessen() }
                        Button("Weiter bearbeiten", role: .cancel) {}
                    }
                Spacer()
                if laeuft { ProgressView().controlSize(.small) }
                if lage.aenderbar {
                    Button(merken ? "Für dieses Konto speichern" : "Speichern") { speichern() }
                        .keyboardShortcut(.defaultAction).disabled(!wirksam || laeuft)
                }
            }
            .padding(16)
        }
        .frame(width: 400, height: 520)
        .interactiveDismissDisabled(veraendert)
        .onChange(of: name) { _, _ in rechnen() }
        .onChange(of: merken) { _, an in
            if let regel = lage.regel, name == anfang || name == regel { name = an ? regel : anfang }
            rechnen()
            if an { lesen() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .haendlernamenGeaendert)) { _ in auffrischen() }
        .sheet(isPresented: $liste) { GemerkteNamen(konto: konto, kontoTitel: kontoTitel) }
        .alert("Nicht gespeichert", isPresented: Binding { meldung != nil } set: { if !$0 { meldung = nil } }) {} message: { Text(meldung ?? "") }
    }

    private var veraendert: Bool { name != anfang || merken }

    private var angaben: some View {
        Section {
            if lage.aenderbar { TextField("Name", text: $name) } else { LabeledContent("Name", value: lage.name) }
            if !lage.bank.isEmpty, lage.bank != lage.name {
                LabeledContent("Name laut Bank") { Text(lage.bank).textSelection(.enabled) }
            }
            if let dienst = lage.text?.via { LabeledContent("Bezahlt über", value: dienst) }
        } footer: {
            if !lage.aenderbar { fuss(gesperrt) }
            else if case .failure(let grund) = MerchantNames.check(name) { fuss(fehler(grund), farbe: .sbRedStrong) }
        }
    }

    @ViewBuilder private var geltung: some View {
        if lage.merkbar {
            Section {
                if lage.regel == nil {
                    Toggle("Auch für passende Buchungen dieses Kontos merken", isOn: $merken)
                } else {
                    Picker("Gilt für", selection: $merken) {
                        Text("Nur diese Buchung ändern").tag(false)
                        Text("Gemerktes ändern").tag(true)
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                }
            } footer: {
                if merken { fuss(gezeigt.map(text) ?? "") }
                else { fuss(lage.regel.map { "Für \(kontoTitel) ist „\($0)“ gemerkt." } ?? "Gilt nur auf diesem Gerät.") }
            }
        } else if lage.aenderbar {
            Section {} footer: {
                fuss(lage.defekt ? "Die gemerkten Namen dieses Kontos sind nicht lesbar. Die App überschreibt sie nicht von selbst."
                    : lage.eigeneRegel ? "Für diesen Händler gilt eine eigene Regel für alle Konten. Du änderst sie unter „Regeln verwalten“. Hier gilt der Name nur für diese Buchung."
                    : "Dieser Banktext kann für viele Läden stehen. Der Name gilt deshalb nur für diese Buchung.")
            }
        }
    }

    private var verwaltung: some View {
        Section {
            if lage.einzeln {
                Button("Änderung zurücknehmen", role: .destructive) { zuruecknehmen = true }
                    .confirmationDialog("Änderung zurücknehmen?", isPresented: $zuruecknehmen) {
                        Button("Zurücknehmen", role: .destructive) { fertig(Haendlernamen.zuruecknehmen(buchung)) }
                    } message: { Text("Diese Buchung heißt dann wieder „\(lage.danach)“.") }
            }
            if lage.regel != nil, let text = lage.text {
                Button("Für dieses Konto vergessen", role: .destructive) { vergessen = true }
                    .confirmationDialog("Gemerkten Namen vergessen?", isPresented: $vergessen) {
                        Button("Vergessen", role: .destructive) { fertig(Haendlernamen.vergessen(text.key, konto: konto)) }
                    } message: { Text("Passende Buchungen auf \(kontoTitel) heißen dann wieder „\(lage.standard)“. Einzeln geänderte bleiben, wie sie sind.") }
            }
            if lage.defekt {
                Button("Unlesbare Namen löschen", role: .destructive) { if !Haendlernamen.vergessen(konto: konto) { meldung = Self.unveraendert } }
            }
            if !Haendlernamen.stand(konto).gemerkt.rules.isEmpty { Button("Gemerkte Namen…") { liste = true } }
        }
    }

    private func fuss(_ text: String, farbe: Color = .secondary) -> some View {
        Text(text).font(.callout).foregroundStyle(farbe).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Ablauf

    private static let unveraendert = "Das hat nicht geklappt. Es bleibt alles, wie es war."

    /// Derselbe Name darf als Regel neu dazukommen, sonst muss sich etwas ändern.
    private var wirksam: Bool {
        guard case .success(let neu) = MerchantNames.check(name) else { return false }
        return merken ? gezeigt != nil && neu != lage.regel : neu != lage.name
    }

    private func auffrischen() {
        guard let neu = Haendlernamen.lage(buchung) else { return schliessen() }
        if name == anfang { name = neu.name }
        (anfang, lage) = (neu.name, neu)
        rechnen()
    }

    private func lesen() {
        Task {
            passende = await Task.detached { [buchung] in try? Haendlernamen.passende(buchung) }.value
            rechnen()
            if merken, let gezeigt { AccessibilityNotification.Announcement(text(gezeigt)).post() }
        }
    }

    private func rechnen() {
        let stand = Haendlernamen.stand(konto)
        guard merken, let passende, let neu = stand.geaendert(name, fuer: buchung, merken: true) else { return gezeigt = nil }
        gezeigt = stand.reichweite(bis: neu, fuer: buchung, in: passende)
    }

    private func speichern() {
        laeuft = true
        Task {
            let ergebnis = await Task.detached { [name, buchung, bestaetigt = merken ? gezeigt : nil] in
                Haendlernamen.speichern(name, fuer: buchung, bestaetigt: bestaetigt)
            }.value
            laeuft = false
            switch ergebnis {
            case .gespeichert: schliessen()
            case .reichweiteGeaendert:
                lesen()
                meldung = "Inzwischen sind Buchungen dazugekommen. Prüfe, für wie viele der Name jetzt gilt, und speichere noch einmal."
            case .voll: meldung = "Für dieses Konto sind \(MerchantMemory.limit) Namen gemerkt, mehr gehen nicht. Vergiss einen, dann passt ein neuer."
            case .fehler: meldung = "Es bleibt beim bisherigen Namen. Versuche es noch einmal."
            }
        }
    }

    private func fertig(_ ok: Bool) { if ok { schliessen() } else { meldung = Self.unveraendert } }

    // MARK: - Texte

    private func text(_ r: Haendlernamen.Reichweite) -> String {
        let weitere = r.weitere == 1 ? "1 weitere Buchung" : "\(r.weitere) weitere Buchungen"
        let jetzt = switch (r.diese, r.weitere) {
        case (true, 0): "Diese Buchung"
        case (true, _): "Diese und \(weitere)"
        case (false, 0): "Im Moment ändert sich keine Anzeige"
        case (false, _): weitere
        }
        return "\(kontoTitel) · \(jetzt). Gilt auch für künftige passende Kartenzahlungen, nur auf diesem Gerät."
    }

    private var gesperrt: String {
        buchung.istVorgemerkt ? "Du kannst den Namen ändern, sobald die Buchung endgültig ist."
            : "Diese Buchung lässt sich nicht sicher von einer anderen unterscheiden: Tag, Betrag und Text sind gleich, oder die Bank nennt keinen Tag."
    }

    private func fehler(_ p: MerchantNames.Problem) -> String {
        switch p {
        case .empty: "Gib einen Namen ein."
        case .symbols: "Ein Name braucht mindestens einen Buchstaben oder eine Ziffer."
        case .control: "Der Name enthält unsichtbare Zeichen oder einen Zeilenumbruch."
        case .long: "Der Name ist zu lang."
        }
    }
}

/// Auch erreichbar, wenn die ursprüngliche Buchung längst verschwunden ist.
private struct GemerkteNamen: View {
    let konto: String
    let kontoTitel: String
    @Environment(\.dismiss) private var schliessen
    @State private var namen: [String: String] = [:]
    @State private var alle = false
    @State private var weg: String?
    @State private var fehler = false

    var body: some View {
        VStack(spacing: 0) {
            Text("Gemerkte Namen").font(.headline).padding(.top, 16)
            Form {
                Section {
                    ForEach(namen.sorted { ($0.value.lowercased(), $0.key) < ($1.value.lowercased(), $1.key) }, id: \.key) { schluessel, name in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name)
                                // Vor dem Strich steht der Zahlungsdienst.
                                Text(schluessel.split(separator: "|").joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                            Spacer()
                            Button("\(name) vergessen", systemImage: "trash", role: .destructive) { weg = schluessel }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                } footer: {
                    Text("Gilt für passende Kartenzahlungen auf \(kontoTitel), nur auf diesem Gerät. Darunter steht der Text der Bank.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .confirmationDialog("Gemerkten Namen vergessen?", isPresented: Binding { weg != nil } set: { if !$0 { weg = nil } }, presenting: weg) { s in
                Button("Vergessen", role: .destructive) { vergiss(s) }
            } message: { _ in Text("Einzeln geänderte Buchungen bleiben, wie sie sind.") }
            HStack {
                Button("Alle vergessen", role: .destructive) { alle = true }.disabled(namen.isEmpty)
                    .confirmationDialog("Alle gemerkten Namen vergessen?", isPresented: $alle) {
                        Button("Alle vergessen", role: .destructive) { vergiss(nil) }
                    } message: { Text("Gilt für \(kontoTitel). Einzeln geänderte Buchungen bleiben, wie sie sind.") }
                Spacer()
                Button("Fertig") { schliessen() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 400, height: 520)
        .onAppear { namen = Haendlernamen.stand(konto).gemerkt.rules }
        .alert("Das hat nicht geklappt", isPresented: $fehler) {} message: { Text("Es bleibt alles, wie es war.") }
    }

    private func vergiss(_ schluessel: String?) {
        fehler = !Haendlernamen.vergessen(schluessel, konto: konto)
        namen = Haendlernamen.stand(konto).gemerkt.rules
    }
}
