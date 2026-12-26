import SwiftUI

/// Tabs of the unified Dashboard. „Fixkosten" ist bewusst kein eigener Tab mehr — Fixkosten sind
/// die Verträge-/Verbindlichkeiten-Tabs innerhalb „Abos & Verträge".
enum DashboardTab: String, CaseIterable, Identifiable {
    case overview       // Financial Health / MMI
    case subscriptions  // Abos & Verträge (inkl. Fixkosten + Kalender + Stats)
    case calendar       // Ausgaben-Heatmap
    case moneyAge       // Geld-Alter
    case rules          // Regeln & Zuordnungen
    case lastschriften  // Wer darf bei mir abbuchen (Lastschrift-Wächter)

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview:      return "Übersicht"
        case .subscriptions: return "Abos & Verträge"
        case .calendar:      return "Kalender"
        case .moneyAge:      return "Geld-Alter"
        case .rules:         return "Regeln"
        case .lastschriften: return L10n.t("Lastschriften", "Direct debits")
        }
    }

    var icon: String {
        switch self {
        case .overview:      return "heart.text.square"
        case .subscriptions: return "repeat"
        case .calendar:      return "calendar"
        case .moneyAge:      return "hourglass"
        case .rules:         return "slider.horizontal.3"
        case .lastschriften: return "checkmark.shield"
        }
    }
}

/// State shared between the `DashboardPanel` host and the SwiftUI `DashboardView`. The host updates
/// the snapshot (transactions/balance) + the active tab when opening; the view reacts.
@MainActor
final class DashboardModel: ObservableObject {
    @Published var tab: DashboardTab
    @Published var transactions: [TransactionsResponse.Transaction]
    /// `nil`, solange kein Kontostand abgerufen wurde. Nicht 0: Ein echter Nullsaldo ist
    /// bewertbar, ein unbekannter nicht (Audit 04.12.2026).
    @Published var balance: Double?
    /// Bank-Kontext DIESES Snapshots. Der Header liest den Slot aus dem Model —
    /// nicht live aus `MultibankingStore` — damit Logo/Name, Saldo und Transaktionen
    /// IMMER zum selben Konto gehören (sonst zeigt das offene Dashboard nach einem
    /// Slot-Wechsel Bank B im Kopf, rechnet aber weiter mit Bank A).
    @Published var slot: BankSlot?
    /// Aggregiert dieser Snapshot mehrere Konten (Unified-Modus)? Dann zeigt der
    /// Header „Alle Konten" statt einer einzelnen Bank — sonst würde z.B. „Sparkasse"
    /// im Kopf stehen, während MMI/Geld-Alter alle Konten auswerten.
    @Published var isUnified: Bool
    /// Monoton steigender Token, bei jedem `apply` (= Öffnen / Slot-Wechsel / Refresh)
    /// inkrementiert. Subviews mit interner Berechnung hängen ihr `.task(id:)` daran,
    /// damit MMI/Abos/Kalender bei Kontowechsel UND Refresh frisch rechnen.
    @Published var snapshotID: Int = 0

    /// Die Buchungen, aus denen gerechnet wird: **ohne** Überträge zwischen eigenen
    /// Konten.
    ///
    /// Eine Umbuchung ist keine Ausgabe und keine Einnahme, sie ist dasselbe Geld an
    /// einem anderen Ort. Mitgezählt bläht sie die Monatsausgaben auf und erfindet
    /// Einnahmen.
    ///
    /// Einmal beim `apply` gerechnet und nicht als berechnete Eigenschaft: Die Prüfung
    /// greift je Buchung auf `OwnPartyRegistry` zu (Lock), und SwiftUI wertet `body`
    /// beliebig oft aus.
    @Published private(set) var auswertbareTransaktionen: [TransactionsResponse.Transaction] = []
    /// Wie viele Buchungen die Auswertung deshalb auslässt. 0 heißt: kein Hinweis nötig.
    @Published private(set) var umbuchungenImSnapshot: Int = 0

    init(tab: DashboardTab = .overview,
         transactions: [TransactionsResponse.Transaction] = [],
         balance: Double? = nil,
         slot: BankSlot? = nil,
         isUnified: Bool = false) {
        self.tab = tab
        self.transactions = transactions
        self.balance = balance
        self.slot = slot
        self.isUnified = isUnified
        teileUmbuchungenAb()
    }

    /// Setzt Bank-Kontext + Daten ATOMAR (ein Objekt-Update). Nutzung beim Öffnen
    /// und bei jedem Slot-Wechsel/Refresh, solange das Panel offen ist.
    func apply(transactions: [TransactionsResponse.Transaction], balance: Double?,
               slot: BankSlot?, isUnified: Bool) {
        self.transactions = transactions
        self.balance = balance
        self.slot = slot
        self.isUnified = isUnified
        teileUmbuchungenAb()
        self.snapshotID &+= 1
    }

    private func teileUmbuchungenAb() {
        // Ein Übertrag auf ein eigenes Konto außerhalb der App bleibt drin: Das Geld
        // verlässt den Blick der App (`TransactionCategorizer.istAbgangNachAussen`).
        let gefiltert = transactions.filter { !TransactionCategorizer.istInterneUmbuchung($0) }
        auswertbareTransaktionen = gefiltert
        umbuchungenImSnapshot = transactions.count - gefiltert.count
    }
}

/// The single overview surface — replaces the five separate sheets (Financial Health, Fixkosten,
/// Kalender, Abos, Geld-Alter) with one tabbed window.
struct DashboardView: View {
    @ObservedObject var model: DashboardModel
    /// Eingebettet im Umsatzfenster navigiert die Seitenleiste, dann entfällt die
    /// Reiterleiste: Zwei Wege zur selben Auswahl nebeneinander wären einer zu viel.
    var reiterleisteSichtbar: Bool = true

    private func bankLogo(for slot: BankSlot) -> NSImage? {
        // Alle drei Merkmale mitgeben, nicht nur den Namen.
        //
        // `resolve` geht sie der Reihe nach durch: logoID, dann Name, dann IBAN. Hier
        // standen die anderen beiden auf `nil`, also blieb allein der Anzeigename — und
        // wenn der kein bekanntes Stichwort enthält, gab es kein Logo, obwohl die
        // Bankleitzahl es verraten hätte (vierte Stelle 5 heißt Sparkasse, 6 oder 9
        // Volks- und Raiffeisenbank). Jede andere Stelle in der App übergibt längst
        // alles drei; diese hier war übrig geblieben.
        //
        // Belegslots (REWE, dm) bleiben außen vor: Ihre „IBAN" ist keine, und eine
        // Bankleitzahl daraus zu lesen ergäbe ein zufälliges Logo. Dasselbe Muster wie
        // im Konto-Umschalter.
        let brand = BankLogoAssets.resolve(displayName: slot.displayName,
                                           logoID: slot.logoId,
                                           iban: slot.isReceiptSlot ? nil : slot.iban)
        BankLogoStore.shared.preload(brand: brand)
        return BankLogoStore.shared.image(for: brand)
    }

    /// Sagt, was die Auswertung weggelassen hat.
    ///
    /// Ohne diese Zeile sieht eine deutlich kleinere Ausgabensumme wie ein Fehler aus.
    /// Sie steht nur da, wenn es wirklich etwas zu erklären gibt, und nicht bei den
    /// Regeln — die rechnen nichts.
    @ViewBuilder
    private var umbuchungshinweis: some View {
        // Nicht bei den Abos: Dort stehen die Überträge seit 2.3.1 drin, der Satz
        // wäre schlicht falsch.
        if model.umbuchungenImSnapshot > 0, model.tab != .rules, model.tab != .subscriptions {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10))
                Text(model.umbuchungenImSnapshot == 1
                     ? "Ohne 1 Übertrag zwischen eigenen Konten"
                     : "Ohne \(model.umbuchungenImSnapshot) Überträge zwischen eigenen Konten")
                Spacer()
            }
            .font(ThemeFonts.body(size: 11))
            .foregroundColor(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if reiterleisteSichtbar {
            HStack(spacing: 4) {
                // Aktive Bank — Logo + Name vor den Tabs. Quelle = Model-Snapshot (atomar
                // mit Saldo/Transaktionen), NICHT der Live-Store. Im Unified-Modus
                // „Alle Konten", da Saldo/Transaktionen kontenübergreifend aggregiert sind.
                if model.isUnified {
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack.3d.up.fill").font(.system(size: 13))
                            .foregroundColor(.secondary)
                        Text(L10n.t("Alle Konten", "All accounts"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    Divider().frame(height: 16).padding(.trailing, 2)
                } else if let slot = model.slot {
                    HStack(spacing: 6) {
                        if let logo = bankLogo(for: slot) {
                            Image(nsImage: logo).resizable().scaledToFit()
                                .frame(width: 16, height: 16)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        Text(slot.nickname?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? slot.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    Divider().frame(height: 16).padding(.trailing, 2)
                }
                ForEach(DashboardTab.allCases) { tab in
                    let active = model.tab == tab
                    Button { model.tab = tab } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.icon).font(.system(size: 12))
                            Text(tab.label).font(.system(size: 13, weight: active ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        // Reiter brechen nie um; wird es eng, kürzt sich der Kontoname davor.
                        .fixedSize()
                        .foregroundColor(active ? .primary : .secondary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(active ? Color.cardBackground : Color.clear)
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(active ? Color.sbBorder : Color.clear, lineWidth: 1))
                                .shadow(color: .black.opacity(active ? 0.05 : 0), radius: 1, y: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.sbInputTint))
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()
            }

            Group {
                switch model.tab {
                // Alles, was Geld summiert, rechnet ohne Überträge zwischen eigenen
                // Konten. „Regeln" nicht: Dort ordnet man Buchungen zu, und eine
                // Umbuchung, die man nicht sieht, kann man nicht zuordnen.
                case .overview:
                    FinancialHealthScoreView(transactions: model.auswertbareTransaktionen,
                                             balance: model.balance,
                                             embedded: true, reloadToken: model.snapshotID)
                case .subscriptions:
                    // Überträge auf eigene Konten gehören hierher, anders als in
                    // jede Summe: Ein fester Betrag aufs Haushaltskonto ist eine
                    // Verpflichtung, auch wenn er keine Ausgabe ist. Überträge landen
                    // über `istUmbuchung` im Reiter „Sparen".
                    SubscriptionsView(transactions: model.transactions, embedded: true,
                                      reloadToken: model.snapshotID,
                                      konten: model.isUnified ? MultibankingStore.shared.slots : model.slot.map { [$0] } ?? [])
                case .calendar:
                    // `reloadToken` (= snapshotID) deckt Slot-Wechsel UND Same-Slot-Refresh ab;
                    // ersetzt das frühere `.id(slot)`, das nur den Slot-Wechsel erfasste.
                    CalendarHeatmapView(mode: .spending, embedded: true,
                                        injectedTransactions: model.auswertbareTransaktionen,
                                        reloadToken: model.snapshotID)
                case .moneyAge:
                    MoneyAgeSheet(transactions: model.auswertbareTransaktionen, embedded: true)
                case .rules:
                    RulesManagerView(embedded: true, transactions: model.transactions)
                case .lastschriften:
                    LastschriftenView(transactions: model.transactions)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Fußleiste: Der Inhalt endet an einer Kante statt am Fensterrand.
            Divider()
            umbuchungshinweis
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .background(Color.sbInputTint)
        }
        .background(Color.panelBackground)
    }
}
