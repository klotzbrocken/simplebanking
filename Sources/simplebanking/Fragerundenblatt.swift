import SwiftUI

/// „Zehn Händler“ (`Fragerunde`): Jede Antwort gilt sofort und für alle Buchungen des Händlers, auch die künftigen.
struct Fragerundenblatt: View {
    let konten: [String]
    /// Was gerade geladen ist: für die Demo, sonst nur, falls die Datenbank nicht lesbar ist.
    let geladen: [TransactionsResponse.Transaction]

    @Environment(\.dismiss) private var schliessen
    /// Der Stand beim Öffnen: Was beantwortet ist, soll nicht unter dem Zeiger verschwinden.
    @State private var fragen: [TransactionCategorizer.Haendlerfrage]?
    /// Noch einmal auf dieselbe getippt, nimmt sie zurück.
    @State private var antworten: [String: TransactionCategorizer.Haendlerfrage.Antwort] = [:]
    @State private var geaendert = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("Händler einordnen", "Sort merchants")).font(.headline)
                Text(L10n.t("Eine Antwort gilt für alle Buchungen des Händlers, auch für künftige.",
                            "One answer covers all bookings of the merchant, including future ones."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)
            Divider()
            inhalt.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button(L10n.t("Fertig", "Done")) { schliessen() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 460, height: 560)
        .background(Color.panelBackground)
        .task {
            let (konten, geladen, demo) = (konten, geladen, UserDefaults.standard.bool(forKey: "demoMode"))
            fragen = await Task.detached(priority: .userInitiated) {
                let alle = demo ? nil : try? TransactionsDatabase.loadUnifiedTransactions(slots: konten, days: 400)
                return TransactionCategorizer.offeneHaendler(alle ?? geladen)
            }.value
        }
        .onDisappear { if geaendert { AssignmentRules.aendern {} } }
    }

    @ViewBuilder private var inhalt: some View {
        if let fragen, fragen.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 36)).foregroundColor(.sbGreenStrong)
                Text(L10n.t("Gerade nichts offen", "Nothing open right now")).font(.headline)
                Text(L10n.t("Wer öfter vorkommt, hat eine Kategorie.", "Every merchant you see often has a category."))
                    .font(.subheadline).foregroundColor(.secondary)
            }
        } else if let fragen {
            ScrollView {
                VStack(spacing: 10) { ForEach(fragen) { zeile($0) } }.padding(16)
            }
        } else {
            ProgressView()
        }
    }

    private func zeile(_ f: TransactionCategorizer.Haendlerfrage) -> some View {
        let gewaehlt = antworten[f.id]
        let andere: TransactionCategory? = if case .kategorie(let k)? = gewaehlt, !f.vorschlaege.contains(k) { k } else { nil }
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Haendlerlogo(buchung: f.buchung, ersatz: "questionmark.circle")
                VStack(alignment: .leading, spacing: 1) {
                    Text(f.id == Haendlerschluessel.bargeld ? L10n.t("Bargeldabhebungen", "Cash withdrawals") : MerchantResolver.anzeigeName(f.buchung)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(herkunft(f)).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button(gewaehlt == .unbekannt ? L10n.t("Frage kommt nicht wieder", "Won't ask again") : L10n.t("Weiß ich nicht", "I don't know")) {
                    antworte(.unbekannt, f)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(gewaehlt == .unbekannt ? .primary : .secondary)
            }
            HStack(spacing: 6) {
                ForEach(f.vorschlaege, id: \.self) { k in
                    let an = gewaehlt == .kategorie(k)
                    Button { antworte(.kategorie(k), f) } label: { marke(k.displayName, an ? "checkmark" : k.icon, an) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(an ? .isSelected : [])
                }
                Menu {
                    ForEach(TransactionCategory.allCases.filter { !f.vorschlaege.contains($0) }, id: \.self) { k in
                        Button { antworte(.kategorie(k), f) } label: { Label(k.displayName, systemImage: k.icon) }
                    }
                } label: { marke(andere?.displayName ?? L10n.t("Andere", "Other"), andere == nil ? "ellipsis" : "checkmark", andere != nil) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.cardBackground))
        // Wer den Namen nicht zuordnen kann, erkennt es oft am Zweck.
        .help((f.buchung.remittanceInformation ?? []).joined(separator: " "))
    }

    private func marke(_ text: String, _ symbol: String, _ an: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: an ? .bold : .regular))
            Text(text).font(.system(size: 11, weight: an ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundColor(an ? .white : .primary)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(an ? Color.accentColor : Color.secondary.opacity(0.13)))
        .contentShape(Capsule())
    }

    private func herkunft(_ f: TransactionCategorizer.Haendlerfrage) -> String {
        let betrag = abs(f.buchung.parsedAmount).formatted(.currency(code: f.buchung.amount?.currency ?? "EUR").locale(Locale(identifier: "de_DE")))
        let tag = f.buchung.regelbuchung.datum.map(BalanceSubMetricsLabel.kurzdatum) ?? ""
        return L10n.t("\(f.anzahl) Buchungen, zuletzt \(betrag) am \(tag)", "\(f.anzahl) bookings, last \(betrag) on \(tag)")
    }

    private func antworte(_ a: TransactionCategorizer.Haendlerfrage.Antwort, _ f: TransactionCategorizer.Haendlerfrage) {
        let neu = antworten[f.id] == a ? nil : a
        antworten[f.id] = neu
        TransactionCategorizer.antworte(f, neu)
        geaendert = true
    }
}
