import SwiftUI

/// „Wer darf bei mir abbuchen": jeder Gläubiger, der im geladenen Zeitraum per
/// Lastschrift eingezogen hat, mit Häkchen „kenne ich". Oben der Wachsam-Modus für die
/// Monate nach einem Datenleck. Siehe `Lastschriftwaechter`.
struct LastschriftenView: View {
    let transactions: [TransactionsResponse.Transaction]

    @State private var geprueft = Lastschriftwaechter.geprueft
    @State private var wachsamBis = Lastschriftwaechter.wachsamBis

    private var glaeubiger: [Lastschriftwaechter.Glaeubiger] {
        Lastschriftwaechter.liste(transactions) {
            MerchantResolver.resolve(transaction: $0).effectiveMerchant
        }
        // Ungeprüfte zuerst, sonst bleibt die Reihenfolge (neueste Abbuchung oben).
        .enumerated().sorted { a, b in
            let pa = geprueft.contains(a.element.id), pb = geprueft.contains(b.element.id)
            return pa != pb ? !pa : a.offset < b.offset
        }.map(\.element)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wachsam
                .padding(16)
            Divider()
            if glaeubiger.isEmpty {
                Text(L10n.t("Im geladenen Zeitraum gibt es keine Lastschriften.",
                            "There are no direct debits in the loaded period."))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                kopfzeile
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(glaeubiger) { g in
                            zeile(g)
                                .padding(.horizontal, 16)
                            Divider().padding(.leading, 16)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Wachsam-Modus

    private var wachsam: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("Wachsam nach einem Datenleck", "On alert after a data leak"))
                    .font(.system(size: 13, weight: .medium))
                Text(wachsamBis.map { L10n.t("Jede Lastschrift meldet sich per Mitteilung, bis \(tag($0)).",
                                              "Every direct debit sends a notification until \(tag($0)).") }
                     ?? L10n.t("Meldet sechs Monate lang jede Lastschrift, nicht nur die von neuen Gläubigern. Für die Zeit, nachdem deine IBAN irgendwo abgeflossen ist.",
                               "Reports every direct debit for six months, not only those from new creditors. For the time after your IBAN leaked somewhere."))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.t("Eine Lastschrift, die nicht von dir ist, gibst du über deine Bank zurück: acht Wochen lang ohne Begründung.",
                            "Return a direct debit that isn't yours via your bank: no reason needed for eight weeks."))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { wachsamBis != nil },
                set: { an in
                    let bis = an ? Calendar.current.date(byAdding: .month, value: 6, to: Date()) : nil
                    Lastschriftwaechter.wachsamBis = bis
                    wachsamBis = bis
                }))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel(L10n.t("Wachsam nach einem Datenleck", "On alert after a data leak"))
        }
    }

    // MARK: - Zeile

    private static let betragsbreite: CGFloat = 90
    private static let bekanntbreite: CGFloat = 56

    private var kopfzeile: some View {
        HStack(spacing: 12) {
            Text(L10n.t("Gläubiger", "Creditor"))
            Spacer()
            Text(L10n.t("Zuletzt", "Last"))
                .frame(width: Self.betragsbreite, alignment: .trailing)
            Text(L10n.t("Bekannt", "Known"))
                .frame(width: Self.bekanntbreite)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundColor(.secondary)
    }

    private func zeile(_ g: Lastschriftwaechter.Glaeubiger) -> some View {
        let bekannt = geprueft.contains(g.id)
        return HStack(spacing: 12) {
            GlaeubigerLogo(buchung: g.letzte)
            VStack(alignment: .leading, spacing: 2) {
                Text(g.name.isEmpty ? L10n.t("Unbekannt", "Unknown") : g.name)
                    .font(.system(size: 13, weight: bekannt ? .regular : .semibold))
                Text(details(g))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Text(betrag(g.letzte.parsedAmount))
                .font(.system(size: 12).monospacedDigit())
                .frame(width: Self.betragsbreite, alignment: .trailing)
            Toggle("", isOn: Binding(
                get: { bekannt },
                set: { an in
                    if an { geprueft.insert(g.id) } else { geprueft.remove(g.id) }
                    Lastschriftwaechter.geprueft = geprueft
                }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel(L10n.t("\(g.name) ist bekannt", "\(g.name) is known"))
                .frame(width: Self.bekanntbreite)
        }
        .padding(.vertical, 8)
    }

    private func details(_ g: Lastschriftwaechter.Glaeubiger) -> String {
        var teile: [String] = []
        if let d = g.letzte.bookingDate.flatMap(Lastschriftwaechter.datum) {
            teile.append(L10n.t("zuletzt \(tag(d))", "last \(tag(d))"))
        }
        teile.append(g.anzahl == 1 ? L10n.t("1 Abbuchung", "1 debit") : L10n.t("\(g.anzahl) Abbuchungen", "\(g.anzahl) debits"))
        if let id = g.glaeubigerId, !id.isEmpty { teile.append(id) }
        return teile.joined(separator: " · ")
    }

    private func tag(_ d: Date) -> String {
        d.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year())
    }

    private func betrag(_ wert: Double) -> String {
        wert.formatted(.currency(code: "EUR").locale(Locale(identifier: "de_DE")))
    }
}

/// Händlerlogo wie in der Umsatzliste, sonst das Lastschrift-Symbol.
private struct GlaeubigerLogo: View {
    let buchung: TransactionsResponse.Transaction
    @ObservedObject private var logoService = MerchantLogoService.shared
    @Environment(\.displayScale) private var displayScale

    private var schluessel: String {
        logoService.effectiveLogoKey(
            normalizedMerchant: MerchantResolver.resolve(transaction: buchung).normalizedMerchant,
            empfaenger: buchung.creditor?.name ?? "",
            verwendungszweck: (buchung.remittanceInformation ?? []).joined(separator: " "))
    }

    var body: some View {
        Group {
            if let bild = logoService.anzeigebild(for: schluessel, kante: 20, skala: displayScale) {
                Image(nsImage: bild)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .shadow(color: .black.opacity(0.12), radius: 1.5, x: 0, y: 1)
            } else {
                Image(systemName: "arrow.down.left.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.secondary)
            }
        }
        .frame(width: 20, height: 20)
        .onAppear { logoService.preload(normalizedMerchant: schluessel) }
    }
}
