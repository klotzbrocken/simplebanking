import SwiftUI

// MARK: - Die Seitenleiste des Umsatzfensters
//
// Drei Abschnitte: Konten, Kategorien, Auswertungen. Sie löst die Bank-Kreise über der
// Liste ab, solange sie offen ist, und ist der zweite Ort, an dem eine Auswertung
// aufgehen kann (siehe `Seitenleiste.auswertungsPlatz`).
//
// **Sie ruft nichts bei der Bank ab.** Jeder Klick löst einen Ablauf aus, den es schon
// gibt: Kontowechsel über `AccountNavModel`, Filter über das Ansichtsmodell.
//
// **Sie scrollt und ihre Abschnitte klappen zu.** 14 eingebaute Kategorien plus
// Eigenkategorien, dazu Konten und Auswertungen, sind in einem 620 pt hohen Fenster
// nicht am Stück zu zeigen.
struct Seitenleistenansicht: View {

    @ObservedObject var vm: TransactionsViewModel
    @ObservedObject var store: MultibankingStore
    let accountNav: AccountNavModel
    @Binding var ansicht: Hauptansicht
    @Binding var kontenZu: Bool
    @Binding var kategorienZu: Bool
    @Binding var auswertungenZu: Bool
    @Binding var sendenZu: Bool
    /// Kann von diesem Konto überwiesen werden? Belegslots und PayPal können es nicht,
    /// und ohne freigeschaltetes Modul gibt es den Abschnitt nicht (gleiche Regel wie
    /// beim Papierflieger in der Fußzeile).
    var sendenMoeglich: Bool = false

    @ObservedObject private var logoStore = BankLogoStore.shared
    @ObservedObject private var gruppenStore = KontoGruppenStore.shared
    @Environment(\.colorScheme) private var farbschema
    /// Konto, für das gerade eine neue Gruppe benannt wird.
    @State private var neueGruppeFuer: String?
    /// Gruppe, die gerade umbenannt wird.
    @State private var umbenennenId: String?
    @State private var gruppenName = ""

    private var themed: Bool { !ThemeManager.shared.currentTheme.isDefault }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                abschnitt(L10n.t("Konten", "Accounts"), zu: $kontenZu) { konten }
                abschnitt(L10n.t("Kategorien", "Categories"), zu: $kategorienZu) { kategorien }
                abschnitt(L10n.t("Auswertungen", "Reports"), zu: $auswertungenZu) { auswertungen }
                if sendenMoeglich {
                    abschnitt(L10n.t("Geld senden", "Send money"), zu: $sendenZu) { senden }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
        .scrollIndicators(.automatic)
        // Der Freiraum für Ampel und Knopf liegt an der Bildlaufansicht, nicht an ihrem
        // Inhalt: Sonst scrollt die erste Zeile hinter den Ampelknöpfen durch.
        .padding(.top, Seitenleiste.titelleistenfreiraum)
        .frame(width: Seitenleiste.breite)
        .background(flaeche.ignoresSafeArea(.all, edges: .top))
        .alert(L10n.t("Neue Gruppe", "New group"), isPresented: Binding(
            get: { neueGruppeFuer != nil }, set: { if !$0 { neueGruppeFuer = nil } })) {
            TextField(L10n.t("Name, etwa „Geschäftlich“", "Name, e.g. \u{201C}Business\u{201D}"), text: $gruppenName)
            Button(L10n.t("Anlegen", "Create")) {
                if let slotId = neueGruppeFuer {
                    let name = gruppenName
                    gruppenStore.aendern { KontoGruppenRegeln.anlegen(name, mit: slotId, in: $0) }
                }
                neueGruppeFuer = nil
            }
            Button(L10n.t("Abbrechen", "Cancel"), role: .cancel) { neueGruppeFuer = nil }
        }
        .alert(L10n.t("Gruppe umbenennen", "Rename group"), isPresented: Binding(
            get: { umbenennenId != nil }, set: { if !$0 { umbenennenId = nil } })) {
            TextField(L10n.t("Name", "Name"), text: $gruppenName)
            Button(L10n.t("Umbenennen", "Rename")) {
                if let id = umbenennenId {
                    let name = gruppenName
                    gruppenStore.aendern { KontoGruppenRegeln.umbenennen(id, in: name, gruppen: $0) }
                }
                umbenennenId = nil
            }
            Button(L10n.t("Abbrechen", "Cancel"), role: .cancel) { umbenennenId = nil }
        }
    }

    /// Eigene Fläche statt `NSVisualEffectView`: Die App hat nirgends eines, und die
    /// Toolbar flog aus genau diesem Fenster, weil ihr Material den Verlauf überdeckte.
    private var flaeche: some View {
        ZStack {
            Color.themedSurfaceOrClear
            (farbschema == .dark ? Color.white : Color.black).opacity(0.05)
        }
    }

    // MARK: - Abschnitt

    @ViewBuilder
    private func abschnitt<Inhalt: View>(_ titel: String, zu: Binding<Bool>,
                                         @ViewBuilder inhalt: () -> Inhalt) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { zu.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text(titel)
                    .font(ThemeFonts.flyoutBody(size: 11, weight: .semibold))
                    .textCase(ThemeChrome.textCase)
                    .foregroundColor(.secondary)
                Image(systemName: zu.wrappedValue ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(.secondary.opacity(0.7))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(titel))
        .accessibilityValue(Text(zu.wrappedValue ? L10n.t("zugeklappt", "collapsed")
                                                 : L10n.t("aufgeklappt", "expanded")))
        if !zu.wrappedValue { inhalt() }
    }

    // MARK: - Konten

    @ViewBuilder
    private var konten: some View {
        if let stand = standText {
            Text(stand)
                .font(ThemeFonts.flyoutBody(size: 10))
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 3)
        }
        if store.realSlotCount > 1 {
            Seitenleistenzeile(aktiv: vm.unifiedModeEnabled,
                               kante: true,
                               beschriftung: L10n.t("Alle Konten", "All accounts"),
                               betrag: gesamtsaldo) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(width: 18, height: 18)
            } aktion: {
                vm.unifiedModeEnabled = true
                ansicht = .umsaetze
            }
        }
        let gruppen = KontoGruppenRegeln.bereinigt(gruppenStore.gruppen, gueltig: Set(store.slots.map(\.id)))
        let gruppiert = Set(gruppen.flatMap(\.slotIds))
        let alle = Array(store.slots.enumerated())
        // Konten ohne Gruppe wie bisher oben, darunter die Gruppen.
        ForEach(alle.filter { !gruppiert.contains($0.element.id) }, id: \.element.id) { idx, slot in
            kontoZeile(idx, slot, gruppen: gruppen)
        }
        ForEach(gruppen) { gruppe in
            gruppenKopf(gruppe)
            if !gruppe.zu {
                ForEach(alle.filter { gruppe.slotIds.contains($0.element.id) }, id: \.element.id) { idx, slot in
                    kontoZeile(idx, slot, gruppen: gruppen)
                        .padding(.leading, 10)
                }
            }
        }
    }

    private func kontoZeile(_ idx: Int, _ slot: BankSlot, gruppen: [KontoGruppe]) -> some View {
        Seitenleistenzeile(aktiv: !vm.unifiedModeEnabled && idx == store.activeIndex,
                           kante: true,
                           beschriftung: slot.nickname?.nilIfEmpty ?? slot.displayName,
                           betrag: saldo(slot)) {
            kachel(slot)
        } aktion: {
            if vm.unifiedModeEnabled { vm.unifiedModeEnabled = false }
            accountNav.onSwitchToIndex?(idx)
            ansicht = .umsaetze
        }
        // Drag & Drop: Konto auf Konto setzt es davor und in dessen Gruppe.
        .draggable(slot.id)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, id != slot.id else { return false }
            store.ordnen(nach: KontoGruppenRegeln.reihenfolge(store.slots.map(\.id), verschiebe: id, vor: slot.id))
            gruppenStore.aendern { KontoGruppenRegeln.ablegen(id, bei: slot.id, in: $0) }
            return true
        }
        .contextMenu {
            let eigene = KontoGruppenRegeln.gruppe(von: slot.id, in: gruppen)
            Button(L10n.t("Neue Gruppe mit diesem Konto …", "New group with this account …")) {
                gruppenName = ""
                neueGruppeFuer = slot.id
            }
            let andere = gruppen.filter { $0.id != eigene?.id }
            if !andere.isEmpty {
                Menu(L10n.t("In Gruppe verschieben", "Move to group")) {
                    ForEach(andere) { g in
                        Button(g.name) { gruppenStore.aendern { KontoGruppenRegeln.verschieben(slot.id, nach: g.id, in: $0) } }
                    }
                }
            }
            if eigene != nil {
                Button(L10n.t("Aus Gruppe nehmen", "Remove from group")) {
                    gruppenStore.aendern { KontoGruppenRegeln.herausnehmen(slot.id, aus: $0) }
                }
            }
        }
    }

    /// Kopf einer Gruppe: Klick klappt sie ein und aus. Die Summe nur, wenn zu jedem
    /// Konto ein Saldo bekannt ist (dieselbe Regel wie bei „Alle Konten").
    private func gruppenKopf(_ gruppe: KontoGruppe) -> some View {
        let mitglieder = store.slots.filter { gruppe.slotIds.contains($0.id) }
        let werte = mitglieder.compactMap { saldo($0) }
        let summe: Double? = werte.count == mitglieder.count && !werte.isEmpty ? werte.reduce(0, +) : nil
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                gruppenStore.aendern { KontoGruppenRegeln.umschalten(gruppe.id, in: $0) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: gruppe.zu ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 18, height: 18)
                Text(gruppe.name)
                    .font(ThemeFonts.flyoutBody(size: 12, weight: .semibold))
                    .foregroundColor(themed ? Color.themedInk : .primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let summe {
                    Text(Seitenleistenansicht.euro(summe))
                        .font(ThemeFonts.flyoutBody(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, store.slots.contains(where: { $0.id == id }) else { return false }
            gruppenStore.aendern { KontoGruppenRegeln.verschieben(id, nach: gruppe.id, in: $0) }
            return true
        }
        .accessibilityLabel(Text(gruppe.name))
        .accessibilityValue(Text(gruppe.zu ? L10n.t("zugeklappt", "collapsed") : L10n.t("aufgeklappt", "expanded")))
        .contextMenu {
            Button(L10n.t("Umbenennen …", "Rename …")) {
                gruppenName = gruppe.name
                umbenennenId = gruppe.id
            }
            Button(L10n.t("Gruppe auflösen", "Ungroup")) {
                gruppenStore.aendern { KontoGruppenRegeln.aufloesen(gruppe.id, in: $0) }
            }
        }
    }

    @ViewBuilder
    private func kachel(_ slot: BankSlot) -> some View {
        let marke = BankLogoAssets.resolve(displayName: slot.displayName,
                                           logoID: slot.logoId,
                                           iban: slot.isReceiptSlot ? nil : slot.iban)
        Group {
        if let bild = slot.brandLogoImage ?? logoStore.image(for: marke) {
            BankMark(image: bild, brandId: marke?.id, size: 18, cornerRadius: 5,
                     dark: farbschema == .dark)
        } else {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.secondary.opacity(0.25))
                .frame(width: 18, height: 18)
                .overlay(
                    Text(String((slot.nickname?.nilIfEmpty ?? slot.displayName).prefix(1)).uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                )
        }
        }
        // Das Logo selbst anstoßen. `image(for:)` sieht nur nach, was schon geladen ist;
        // geladen wurde es bisher erst, wenn das Konto anderswo gebraucht wurde, etwa
        // nach einem Klick darauf (gemeldet am 27.11.2026).
        .task(id: marke?.id) { logoStore.preload(brand: marke) }
    }

    /// Der gespeicherte Saldo dieses Kontos. `nil`, wenn nie einer geholt wurde.
    private func saldo(_ slot: BankSlot) -> Double? {
        let schluessel = "simplebanking.cachedBalance.\(slot.id)"
        guard UserDefaults.standard.object(forKey: schluessel) != nil else { return nil }
        return UserDefaults.standard.double(forKey: schluessel)
    }

    /// Summe über alle Konten, aber **nur**, wenn von jedem ein Zeitpunkt bekannt ist.
    ///
    /// Eine Summe aus Zahlen verschiedenen Alters sieht genauer aus, als sie ist. Fehlt
    /// zu einem Konto der Zeitpunkt, bleibt die Zeile ohne Zahl.
    private var gesamtsaldo: Double? {
        let echte = store.slots.filter { !$0.isReceiptSlot }
        guard !echte.isEmpty,
              echte.allSatisfy({ Saldoalter.zeitpunkt(slotId: $0.id) != nil }) else { return nil }
        let werte = echte.compactMap { saldo($0) }
        guard werte.count == echte.count else { return nil }
        return werte.reduce(0, +)
    }

    /// Eine Zeile für alle: Wie alt die Zahlen sind, zählt der älteste Abruf.
    private var standText: String? {
        let zeiten = store.slots.filter { !$0.isReceiptSlot }
            .compactMap { Saldoalter.zeitpunkt(slotId: $0.id) }
        guard let aeltester = zeiten.min() else { return nil }
        return L10n.t("Stand: \(Saldoalter.beschriftung(aeltester))",
                      "As of: \(Saldoalter.beschriftung(aeltester))")
    }

    // MARK: - Kategorien

    @ViewBuilder
    private var kategorien: some View {
        Seitenleistenzeile(aktiv: vm.kategorieFilter == nil,
                           beschriftung: L10n.t("Alle Umsätze", "All transactions"),
                           betrag: nil) {
            Circle().fill(Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
                .frame(width: 18, height: 18)
        } aktion: {
            vm.kategorieFilter = nil
            ansicht = .umsaetze
        }
        ForEach(TransactionCategory.allCases, id: \.self) { kategorie in
            Seitenleistenzeile(aktiv: vm.kategorieFilter == kategorie,
                               beschriftung: kategorie.displayName,
                               betrag: nil) {
                Circle().fill(Kategoriefarbe.ton(fuer: kategorie).grundfarbe)
                    .frame(width: 8, height: 8)
                    .frame(width: 18, height: 18)
            } aktion: {
                vm.kategorieFilter = kategorie
                ansicht = .umsaetze
            }
        }
    }

    // MARK: - Auswertungen

    @ViewBuilder
    private var auswertungen: some View {
        ForEach(DashboardTab.allCases) { reiter in
            Seitenleistenzeile(aktiv: ansicht == .auswertung(reiter),
                               beschriftung: reiter.label,
                               betrag: nil) {
                Image(systemName: reiter.icon)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(width: 18, height: 18)
            } aktion: {
                ansicht = .auswertung(reiter)
            }
        }
    }

    // MARK: - Geld senden

    @ViewBuilder
    private var senden: some View {
        ForEach(Sendeart.allCases) { art in
            Seitenleistenzeile(aktiv: ansicht == .senden(art),
                               beschriftung: art.label,
                               betrag: nil) {
                Image(systemName: art.icon)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(width: 18, height: 18)
            } aktion: {
                ansicht = .senden(art)
            }
        }
    }

    private static let waehrung: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "EUR"
        f.maximumFractionDigits = 2
        return f
    }()

    static func euro(_ wert: Double) -> String {
        waehrung.string(from: NSNumber(value: wert)) ?? "\(wert)"
    }
}

// MARK: - Zeile, auch für die Leiste der Einstellungen

struct Seitenleistenzeile<Symbol: View>: View {
    let aktiv: Bool
    /// Kontozeilen markieren die Auswahl zusätzlich mit einer schmalen Kante. Konto und Kategorie sind gleichzeitig
    /// hinterlegt; die Kante zeigt, zu welchem Konto die Liste gehört (UX-Audit 30.11.2026).
    var kante = false
    let beschriftung: String
    var betrag: Double?
    /// Themes färben nur Flyout und Umsatzliste, nicht die Einstellungen.
    var mitTheme = true
    @ViewBuilder let symbol: () -> Symbol
    let aktion: () -> Void

    @Environment(\.colorScheme) private var farbschema
    private var themed: Bool { mitTheme && !ThemeManager.shared.currentTheme.isDefault }

    var body: some View {
        let gewicht: Font.Weight = aktiv ? .semibold : .regular
        Button(action: aktion) {
            HStack(spacing: 6) {
                symbol()
                Text(beschriftung)
                    .font(mitTheme ? ThemeFonts.flyoutBody(size: 12, weight: gewicht) : ThemeFonts.body(size: 12, weight: gewicht))
                    .foregroundColor(themed ? Color.themedInk : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let betrag {
                    Text(Seitenleistenansicht.euro(betrag))
                        .font(ThemeFonts.flyoutBody(size: 11))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(aktiv ? (farbschema == .dark ? Color.white.opacity(0.11)
                                                       : Color.black.opacity(0.075))
                                : Color.clear)
            )
            .overlay(alignment: .leading) {
                if kante && aktiv {
                    Capsule()
                        .fill(themed ? Color.themedAccent : Color.accentColor)
                        .frame(width: 3)
                        .padding(.vertical, 4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(aktiv ? [.isSelected] : [])
    }
}
