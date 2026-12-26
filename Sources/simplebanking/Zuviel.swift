import SwiftUI

/// „Wo zahle ich zu viel?“ über die letzten zwölf Monate, verglichen nur mit den eigenen Buchungen. Die Regeln stehen in
/// `Hinweisregeln`, das Gegenstück auf dem iPhone heißt `App/Zuviel.swift`.
enum Zuviel {
    struct Doppelt: Equatable, Sendable { let name: String, datum: Date, cent: Int }
    struct Mehrere: Equatable { let art: Vertragsart, anzahl: Int, namen: [String], imJahr: Int }

    /// Was in den Buchungen selbst steht. Die Verträge kommen aus „Abos & Verträge“.
    struct Belege: Equatable, Sendable {
        /// Ab wann gezählt ist, höchstens ein Jahr zurück.
        var ab: Date?
        /// Gebühren und Zinsen, je Buchung.
        var gebuehren: [Int] = []
        var doppelt: [Doppelt] = []
    }

    static func belege(_ buchungen: [TransactionsResponse.Transaction], heute: Date = Date()) -> Belege {
        let kalender = Calendar.current, jahr = kalender.date(byAdding: .year, value: -1, to: kalender.startOfDay(for: heute)) ?? heute
        var b = Belege()
        // Je Konto: Derselbe Kauf auf zwei Konten ist nicht doppelt.
        for konto in Dictionary(grouping: buchungen, by: \.slotId).values {
            let alle = konto.compactMap(Reichweite.Buchung.init).filter { !$0.eigen }.map(\.regel)
            let gebuehr = alle.map { Zahlungsart($0) == .gebuehr }, rest = alle.indices.filter { !gebuehr[$0] }.map { alle[$0] }
            b.ab = [b.ab, alle.compactMap(\.datum).min().map { max($0, jahr) }].compactMap(\.self).min()
            b.gebuehren += alle.indices.filter { gebuehr[$0] && alle[$0].datum ?? .distantPast >= jahr }.map { -alle[$0].cent }
            b.doppelt += Hinweisregeln.doppelt(rest, kalender).compactMap { fund in
                guard let datum = rest[fund[0]].datum, datum >= jahr else { return nil }
                return Doppelt(name: rest[fund[0]].name ?? "", datum: datum, cent: -rest[fund[0]].cent * (fund.count - 1))
            }
        }
        b.doppelt.sort { $0.datum > $1.datum }
        return b
    }

    /// Neue Preise, die es schon zweimal gab, die teuersten zuerst.
    static func teurer(_ posten: [SubscriptionCandidate]) -> [(posten: SubscriptionCandidate, preis: Hinweisregeln.Preis)] {
        posten.compactMap { p in p.preis.flatMap { $0.teurer && $0.bestaetigt ? (p, $0) : nil } }.sorted { $0.preis.imJahr > $1.preis.imJahr }
    }

    /// Neue Preise aufs Jahr gerechnet, dazu Gebühren, Zinsen und doppelt Abgebuchtes.
    static func summe(_ posten: [SubscriptionCandidate], _ belege: Belege) -> Int {
        teurer(posten).reduce(0) { $0 + $1.preis.imJahr } + belege.gebuehren.reduce(0, +) + belege.doppelt.reduce(0) { $0 + $1.cent }
    }

    /// Verträge derselben Art. Ob einer davon zu viel ist, weiß nur der Nutzer.
    static func mehrere(_ posten: [SubscriptionCandidate]) -> [Mehrere] {
        let arten = Dictionary(grouping: posten.filter { $0.cadence.proJahr > 0 }) { p in
            p.matchedTransactions.first.map { TransactionCategorizer.vertragsart($0.regelbuchung) } ?? .sonstige
        }
        return [Vertragsart.strom, .telefon, .streaming, .versicherung].compactMap { art in
            guard let alle = arten[art], alle.count > 1 else { return nil }
            return Mehrere(art: art, anzahl: alle.count, namen: Array(Set(alle.map(\.displayName))).sorted(),
                           imJahr: alle.reduce(0) { $0 + Glatt.cents($1.lastAmount * $1.cadence.proJahr) })
        }
    }

    /// Wann eine Kündigung wegen des Preises möglich ist: nur die allgemeine Regel, nie ein Urteil über diesen Vertrag, und nur
    /// bei deutschen Anbietern. Gesetze gelesen am 26.12.2026.
    static func kuendigungsrecht(_ b: Regelbuchung) -> String? {
        guard b.glaeubigerID?.uppercased().hasPrefix("DE") == true else { return nil }
        let text: String? = switch TransactionCategorizer.vertragsart(b) {
        // https://www.gesetze-im-internet.de/enwg_2005/__41.html
        case .strom: L10n.t("Strom und Gas: Einen höheren Preis muss der Versorger einen Monat vorher ankündigen. Zu dem Tag, ab dem er gilt, ist eine Kündigung ohne Frist möglich (§ 41 Abs. 5 EnWG). Ein höherer Abschlag kann auch am Verbrauch liegen.",
                            "Electricity and gas in Germany: The supplier must announce a higher price one month ahead. You can cancel without notice for the day it takes effect (section 41 (5) EnWG). A higher instalment can also be due to your consumption.")
        // https://www.gesetze-im-internet.de/tkg_2021/__57.html
        case .telefon: L10n.t("Telefon und Internet: Ändert der Anbieter den Vertrag einseitig, ist bis drei Monate nach seiner Mitteilung eine Kündigung ohne Frist möglich (§ 57 TKG). Endet nur ein Rabatt, gilt das nicht.",
                              "Phone and internet in Germany: If the provider changes the contract unilaterally, you can cancel without notice until three months after being told (section 57 TKG). This does not apply when a discount simply ends.")
        // https://www.gesetze-im-internet.de/vvg_2008/__40.html, private Krankenversicherung: § 205 Abs. 4
        case .versicherung: L10n.t("Versicherung: Steigt der Beitrag, ohne dass der Schutz mitwächst, ist meist bis einen Monat nach der Mitteilung eine Kündigung möglich (§ 40 VVG). Für private Krankenversicherungen gelten andere Fristen.",
                                   "Insurance in Germany: If the premium rises without better cover, you can usually cancel until one month after being told (section 40 VVG). Other periods apply to private health insurance.")
        default: nil
        }
        // Das Paragrafenzeichen bleibt in der Zeile seiner Nummer.
        return text?.replacingOccurrences(of: "§ ", with: "§\u{a0}")
    }
}

extension Vertragsart {
    var titel: String {
        switch self {
        case .strom: L10n.t("Strom und Gas", "Electricity and gas")
        case .telefon: L10n.t("Telefon und Internet", "Phone and internet")
        case .streaming: L10n.t("Streaming", "Streaming")
        case .versicherung: L10n.t("Versicherungen", "Insurance")
        case .krankenkasse: L10n.t("Krankenkasse", "Health insurance")
        case .wohnen: L10n.t("Kredit und Miete", "Loan and rent")
        case .sonstige: L10n.t("Sonstige", "Other")
        }
    }
}

/// Oben in der Statistik von „Abos & Verträge“.
struct ZuvielBlock: View {
    let posten: [SubscriptionCandidate]
    let belege: Zuviel.Belege
    let konten: [BankSlot]
    let oeffnen: (SubscriptionCandidate) -> Void
    @ObservedObject private var reichweite = ReichweiteStand.shared

    var body: some View {
        let teurer = Zuviel.teurer(posten), mehrere = Zuviel.mehrere(posten), gebuehren = belege.gebuehren.reduce(0, +)
        let minus = konten.compactMap { k in reichweite.lagen[k.id]?.minus.flatMap { $0.tage > 0 ? (k, $0) : nil } }
        let summe = Zuviel.summe(posten, belege)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.t("Wo zahle ich zu viel?", "Where am I paying too much?"))
                    Spacer()
                    if summe > 0 { Text(L10n.t("Zusammen \(geld(summe))", "\(geld(summe)) in total")).monospacedDigit() }
                }
                .font(.system(size: 15, weight: .bold))
                if let ab = belege.ab {
                    let seit = SubscriptionsView.fmtDate(ab)
                    Text(summe > 0 || !minus.isEmpty
                         ? L10n.t("Seit \(seit), Erhöhungen auf ein Jahr gerechnet. Verglichen wird nur mit deinen eigenen Buchungen.",
                                  "Since \(seit), increases calculated for one year. Compared only with your own transactions.")
                         : L10n.t("Seit \(seit) ist nichts aufgefallen: kein Vertrag teurer, keine Gebühren, nichts doppelt.",
                                  "Nothing stood out since \(seit): no contract went up, no fees, nothing charged twice."))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(teurer, id: \.posten.id) { t in
                HStack(spacing: 10) {
                    zeile(L10n.t("\(t.posten.displayName) ist teurer geworden", "\(t.posten.displayName) went up"),
                          L10n.t("\(geld(t.preis.alt)) → \(geld(t.preis.neu)) seit \(SubscriptionsView.fmtMonat(t.preis.seit))",
                                 "\(geld(t.preis.alt)) → \(geld(t.preis.neu)) since \(SubscriptionsView.fmtMonat(t.preis.seit))"),
                          L10n.t("+\(geld(t.preis.imJahr)) im Jahr", "+\(geld(t.preis.imJahr)) a year"))
                    // Genau eine Handlung: kündigen, wo es einen Weg gibt, sonst nachsehen.
                    if let entry = t.posten.cancellationEntry {
                        Button(L10n.t("Kündigen", "Cancel contract")) { NSWorkspace.shared.open(entry.url) }.buttonStyle(.bordered).controlSize(.small)
                    } else {
                        Button(L10n.t("Ansehen", "View")) { oeffnen(t.posten) }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            if gebuehren > 0 {
                zeile(L10n.t("Gebühren und Zinsen", "Fees and interest"),
                      belege.gebuehren.count == 1 ? L10n.t("1 Buchung", "1 transaction") : L10n.t("\(belege.gebuehren.count) Buchungen", "\(belege.gebuehren.count) transactions"),
                      geld(gebuehren))
            }
            ForEach(Array(belege.doppelt.enumerated()), id: \.offset) { _, d in
                zeile(L10n.t("Wohl doppelt abgebucht: \(d.name)", "Probably charged twice: \(d.name)"),
                      L10n.t("Gleicher Betrag und Text am \(SubscriptionsView.fmtDate(d.datum)), bisher nichts zurück",
                             "Same amount and text on \(SubscriptionsView.fmtDate(d.datum)), nothing refunded so far"), geld(d.cent))
            }
            ForEach(minus, id: \.0.id) { konto, m in
                zeile(L10n.t("Im Minus", "Overdrawn"), konten.count > 1 ? konto.nickname ?? konto.displayName : L10n.t("Stand am Ende des Tages", "Balance at the end of the day"),
                      L10n.t("\(m.tage) von \(m.von) Tagen", "\(m.tage) of \(m.von) days"))
                if m.dauerhaft {
                    // https://www.gesetze-im-internet.de/bgb/__504a.html, gelesen am 26.12.2026
                    Text(L10n.t("Seit sechs Monaten ohne Pause im Minus und im Schnitt mit mehr als drei Vierteln des Dispos: Dann muss eine Bank eine Beratung zu günstigeren Alternativen anbieten (§\u{a0}504a BGB).",
                                "Overdrawn for six months without a break and using more than three quarters of the overdraft on average: In Germany a bank must then offer advice on cheaper alternatives (section 504a BGB)."))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !mehrere.isEmpty {
                Divider()
                Text(L10n.t("Mehrere Verträge derselben Art. Ob einer zu viel ist, weißt nur du.", "Several contracts of the same kind. Only you know if one is too many."))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            ForEach(mehrere, id: \.art) { m in
                zeile("\(m.anzahl) × \(m.art.titel)", m.namen.joined(separator: ", "), L10n.t("\(geld(m.imJahr)) im Jahr", "\(geld(m.imJahr)) a year"))
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.cardBackground)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(NSColor.separatorColor).opacity(0.5), lineWidth: 1)))
    }

    private func geld(_ cent: Int) -> String { SubscriptionsView.fmt(cent: cent) }

    private func zeile(_ titel: String, _ dazu: String, _ wert: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(titel).font(.system(size: 13, weight: .medium))
                Text(dazu).font(.system(size: 11.5)).foregroundColor(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(wert).font(.system(size: 13, weight: .semibold)).monospacedDigit().fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}
