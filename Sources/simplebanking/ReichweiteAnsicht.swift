import SwiftUI

/// Das Urteil je Konto (`slotId`), gefüllt von `BalanceBar.recomputeLeftToPay`.
@MainActor
final class ReichweiteStand: ObservableObject {
    static let shared = ReichweiteStand()
    @Published var lagen: [String: Reichweite.Lage] = [:]
    /// Solange das Blatt offen ist, schließt sich das Flyout nicht von selbst.
    var blattOffen = false

    /// Ein anderes eigenes Konto, das die Lücke schließen kann und danach selbst noch reicht. Verrechnet wird nie.
    func hilft(_ luecke: Int, slotId: String, konten: [BankSlot] = MultibankingStore.shared.slots) -> BankSlot? {
        konten.first { a in
            a.id != slotId && lagen[a.id]?.vorschau.map { $0.urteil($0.verfuegbar - luecke) == .reicht } == true
        }
    }
}

// MARK: - Worte, dieselben wie auf dem iPhone (`App/Reichweite.swift`)

/// Ganze Euro, das Zeichen rutscht nie allein in die nächste Zeile.
@MainActor private func euro(_ cent: Int) -> String { Glatt.text(Double(cent) / 100).replacingOccurrences(of: " ", with: "\u{A0}") }

extension Vorschau.Urteil {
    var wort: String {
        switch self {
        case .reicht: L10n.t("Reicht", "Enough")
        case .knapp: L10n.t("Knapp", "Tight")
        case .reichtNicht: L10n.t("Reicht wohl nicht", "Probably not enough")
        }
    }

    /// Drei Formen, damit das Urteil nicht nur an der Farbe hängt.
    var zeichen: String {
        switch self {
        case .reicht: "checkmark.circle.fill"
        case .knapp: "exclamationmark.circle.fill"
        case .reichtNicht: "exclamationmark.triangle.fill"
        }
    }

    @MainActor var farbe: Color {
        let themed = !ThemeManager.shared.currentTheme.isDefault
        return switch self {
        case .reicht: themed ? .themedIncome : .sbGreenStrong
        case .knapp: themed ? .themedAccent : .sbOrangeStrong
        case .reichtNicht: themed ? .themedExpense : .sbRedStrong
        }
    }
}

@MainActor
extension Vorschau {
    /// „Reicht bis 24.11.“, ohne Gehalt „Reicht für die nächsten 30 Tage“.
    func titel(bis termin: Date?, _ urteil: Urteil? = nil) -> String {
        guard let termin else {
            return switch urteil ?? self.urteil {
            case .reicht: L10n.t("Reicht für die nächsten 30 Tage", "Enough for the next 30 days")
            case .knapp: L10n.t("Knapp in den nächsten 30 Tagen", "Tight over the next 30 days")
            case .reichtNicht: L10n.t("Reicht voraussichtlich nicht für die nächsten 30 Tage", "Probably not enough for the next 30 days")
            }
        }
        let bis = BalanceSubMetricsLabel.kurzdatum(termin)
        return switch urteil ?? self.urteil {
        case .reicht: L10n.t("Reicht bis \(bis)", "Enough until \(bis)")
        case .knapp: L10n.t("Knapp bis \(bis)", "Tight until \(bis)")
        case .reichtNicht: L10n.t("Reicht voraussichtlich nicht bis \(bis)", "Probably not enough until \(bis)")
        }
    }

    /// Die Zahlen, aus denen das Urteil folgt. Bis zum Gehalt ist es „frei“ gegen den Alltag: Unter dem Mittel reicht es voraussichtlich
    /// nicht, ab dem oberen Ende reicht es. Darüber hinaus kommt Geld herein, dann zählt der tiefste Stand.
    func satz(bis termin: Date?, pufferCent: Int, heute: Date) -> String {
        let am = Calendar.current.date(byAdding: .day, value: engster, to: heute).map(BalanceSubMetricsLabel.kurzdatum) ?? ""
        var s: [String] = []
        if termin == nil {
            let t = tief(puffer: pufferCent)
            s.append(engster == 0 ? L10n.t("Am tiefsten steht das Konto voraussichtlich heute mit \(euro(t.stand)).", "The balance is probably lowest today, at \(euro(t.stand)).")
                     : L10n.t("Am tiefsten steht das Konto voraussichtlich am \(am) mit \(euro(t.stand)).", "The balance is probably lowest on \(am), at \(euro(t.stand))."))
            s.append(L10n.t("Üblich sind \(euro(t.von)) bis \(euro(t.bis)).", "Usually that is between \(euro(t.von)) and \(euro(t.bis))."))
            if pufferCent > 0 { s.append(L10n.t("Dein Puffer von \(euro(pufferCent)) soll dabei liegen bleiben.", "Your buffer of \(euro(pufferCent)) should stay untouched.")) }
        } else {
            let (von, bis) = alltag
            s.append(frei <= 0 ? L10n.t("Frei ist bis dahin nichts.", "Nothing is free until then.") : L10n.t("Frei sind \(euro(frei)).", "\(euro(frei)) is free."))
            s.append(bis == 0 ? L10n.t("Im Alltag geht bis dahin üblich nichts weg.", "Until then, there is usually no everyday spending.")
                     : L10n.t("Im Alltag gehen bis dahin üblich \(euro(von)) bis \(euro(bis)) weg, im Mittel \(euro(mittel)).",
                              "Until then, everyday spending is usually \(euro(von)) to \(euro(bis)), typically \(euro(mittel))."))
            if kommt >= 100 {
                s.append(L10n.t("Geschätzt kommen noch \(euro(kommt)) herein.", "An estimated \(euro(kommt)) should still come in."))
                // Kommt zwischendurch Geld, zählt der Tag davor. Das Datum bringt seinen Punkt mit.
                if engster < tage - 1 { s.append(L10n.t("Am engsten wird es am \(am)", "The tightest day is \(am).")) }
            }
        }
        if unsicher, verfuegbar >= genug {
            s.append(L10n.t("Was genau im Kontostand steckt, ist unsicher. Darum nur knapp.", "It's unclear what exactly the balance includes, so this is only tight."))
        }
        return s.joined(separator: " ")
    }

    /// Nur über Vergangenes, darum im Konjunktiv.
    var frueher: String? {
        vonZehn.map { n in
            grenze < grenzeSicher
                ? L10n.t("Ohne unsichere Einnahmen hätte es in \(n) von 10 vergleichbaren Zeiträumen gereicht.", "Without uncertain income, it would have been enough in \(n) out of 10 comparable periods.")
                : L10n.t("In \(n) von 10 vergleichbaren Zeiträumen hätte es gereicht.", "It would have been enough in \(n) out of 10 comparable periods.")
        }
    }

    var ausgelassen: String? {
        let summe = euro(grosse.reduce(0) { $0 + $1.cent })
        return grosse.isEmpty ? nil : grosse.count == 1
            ? L10n.t("Nicht eingerechnet: 1 große Zahlung im letzten halben Jahr, \(summe).", "Not included: 1 large payment in the last six months, \(summe).")
            : L10n.t("Nicht eingerechnet: \(grosse.count) große Zahlungen im letzten halben Jahr, zusammen \(summe).",
                     "Not included: \(grosse.count) large payments in the last six months, \(summe) in total.")
    }
}

@MainActor
extension Reichweite.Lage {
    /// Für das Widget: „Reicht bis 24.11.“, ohne Gehalt „30 Tage: Reicht“, und bis wann das gilt.
    var kurz: (text: String, bis: Date)? {
        guard let wort = vorschau?.urteil.wort, let monatsende = Calendar.current.date(byAdding: .day, value: 30, to: heute) else { return nil }
        return termin.map { (L10n.t("\(wort) bis \(BalanceSubMetricsLabel.kurzdatum($0))", "\(wort) until \(BalanceSubMetricsLabel.kurzdatum($0))"), $0) }
            ?? (L10n.t("30 Tage: \(wort)", "30 days: \(wort)"), monatsende)
    }

    /// Das Urteil nach einer Zahlung, falls sie es kippt. Eine nach dem Gehalt tut das nicht.
    func danach(_ cent: Int, am tag: Date? = nil) -> String? {
        guard let v = vorschau, tag.flatMap({ t in termin.map { t < $0 } }) ?? true else { return nil }
        let neu = v.urteil(v.verfuegbar - cent), titel = v.titel(bis: termin, neu)
        // „bis 24.11.“ bringt seinen Punkt mit.
        return neu == v.urteil ? nil : L10n.t("Danach: ", "Afterwards: ") + titel + (titel.hasSuffix(".") ? "" : ".")
    }
}

extension Reichweite.Lage.Grund {
    var text: String {
        switch self {
        case .dispo: L10n.t("Im Kontostand dieser Bank steckt der Dispo. Trag ihn in den Einstellungen unter „Konten“ ein, dann rechnet die App ohne ihn.",
                            "This bank includes the overdraft in the balance. Enter it in Settings under “Accounts” and the app will leave it out.")
        case .gehaltFehlt: L10n.t("Das Gehalt ist fällig, aber noch nicht da. Wie lange das Geld reichen muss, ist darum offen.",
                                  "Your salary is due but hasn't arrived yet, so it's unclear how long the money has to last.")
        case .umsaetze(1): L10n.t("Für ein Urteil fehlen noch Umsätze von 1 Tag.", "1 more day of transactions is needed for a verdict.")
        case .umsaetze(let tage): L10n.t("Für ein Urteil fehlen noch Umsätze von \(tage) Tagen.", "\(tage) more days of transactions are needed for a verdict.")
        }
    }
}

// MARK: - Marke vor „Fixkosten offen“ und „frei bis“

/// Das Urteil als Zeichen, wo Platz ist mit Wort. Klick: warum, und „Kann ich mir das leisten?“.
struct Urteilsmarke: View {
    let lage: Reichweite.Lage
    let slotId: String
    let mitWort: Bool
    @Binding var offen: Bool

    var body: some View {
        let urteil = lage.vorschau?.urteil, titel = lage.vorschau?.titel(bis: lage.termin) ?? L10n.t("Noch kein Urteil", "No verdict yet")
        Button { offen.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: urteil?.zeichen ?? "questionmark.circle").font(.system(size: 12, weight: .semibold))
                if mitWort, let urteil {
                    Text(urteil.wort).font(ThemeFonts.flyoutBody(size: 13)).textCase(ThemeChrome.textCase).lineLimit(1)
                }
            }
            .foregroundColor(urteil?.farbe ?? .secondary)
            .frame(height: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .beschriftet(titel, wert: lage.vorschau?.satz(bis: lage.termin, pufferCent: lage.pufferCent, heute: lage.heute) ?? lage.grund?.text,
                     hinweis: L10n.t("\(titel). Klick zeigt, warum.", "\(titel). Click to see why."))
        .popover(isPresented: $offen, arrowEdge: .bottom) { ReichweiteBlatt(lage: lage, slotId: slotId) }
    }
}

// MARK: - Blatt

struct ReichweiteBlatt: View {
    let lage: Reichweite.Lage
    let slotId: String
    @State private var eingabe = ""
    @State private var quote: Reichweite.Trefferquote?

    private var betrag: Int? { QuickSendFormatting.amountDecimal(QuickSendFormatting.sanitizeAmountInput(eingabe)).map(Spielraum.cent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let v = lage.vorschau {
                block(v, lage.termin, dazu: [hilfe(v), quote.map {
                    L10n.t("Bei den letzten \($0.von) Gehältern lag die Spanne \($0.richtig)-mal richtig.", "For the last \($0.von) salaries, the range was right \($0.richtig) times.")
                }, lage.monat == nil ? tiefststand : nil])
                Divider()
                kauf(v)
            } else if let grund = lage.grund {
                Label(grund.text, systemImage: "questionmark.circle").fixedSize(horizontal: false, vertical: true)
            }
            if let m = lage.monat {
                Divider()
                block(m, nil, dazu: [tiefststand])
            }
            if !lage.jahr.isEmpty {
                Divider()
                jahr
            }
        }
        .font(.system(size: 12))
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .onAppear { ReichweiteStand.shared.blattOffen = true }
        .onDisappear { ReichweiteStand.shared.blattOffen = false }
        .task {
            // Rechnet die letzten fünf Gehälter nach, das dauert.
            guard let k = lage.konto, k.gehalt != nil else { return }
            quote = await Task.detached(priority: .userInitiated) { Reichweite.trefferquote(k) }.value
        }
    }

    private func block(_ v: Vorschau, _ termin: Date?, dazu: [String?]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label { Text(v.titel(bis: termin)).foregroundColor(.sbTextPrimary) } icon: { Image(systemName: v.urteil.zeichen).foregroundColor(v.urteil.farbe) }
                .font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(v.satz(bis: termin, pufferCent: lage.pufferCent, heute: lage.heute))
            ForEach(([v.frueher, v.ausgelassen] + dazu).compactMap(\.self), id: \.self) { Text($0).foregroundColor(.sbTextSecondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var tiefststand: String? {
        lage.tief.map { cent in
            let tief = euro(cent / 1000 * 1000)
            return L10n.t("Im Monat geht das Konto sonst bis auf etwa \(tief) herunter.", "In a month, the account usually drops to about \(tief).")
        }
    }

    private func hilfe(_ v: Vorschau) -> String? {
        guard v.luecke > 0, let konto = ReichweiteStand.shared.hilft(v.luecke, slotId: slotId) else { return nil }
        return L10n.t("Mit \(euro(v.luecke)) mehr hieße es „Reicht“. So viel ist auf „\(konto.nickname ?? konto.displayName)“ übrig.",
                      "With \(euro(v.luecke)) more, it would say “Enough”. “\(konto.nickname ?? konto.displayName)” has that much to spare.")
    }

    private func kauf(_ v: Vorschau) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.t("Kann ich mir das leisten?", "Can I afford it?")).font(.system(size: 12, weight: .semibold))
                Spacer()
                TextField("0", text: $eingabe)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 90)
                    .accessibilityLabel(Text(L10n.t("Betrag in Euro", "Amount in euros")))
                Text("€").foregroundColor(.sbTextSecondary)
            }
            if let betrag {
                zeile(L10n.t("Vorher", "Before"), v.urteil)
                zeile(L10n.t("Danach", "Afterwards"), v.urteil(v.verfuegbar - betrag))
            }
        }
    }

    private func zeile(_ titel: String, _ urteil: Vorschau.Urteil) -> some View {
        HStack {
            Text(titel).foregroundColor(.sbTextSecondary)
            Spacer()
            Label(urteil.wort, systemImage: urteil.zeichen).foregroundColor(urteil.farbe)
        }
        .accessibilityElement(children: .combine)
    }

    private var jahr: some View {
        let summe = lage.jahr.reduce(0) { $0 + $1.cent }
        return VStack(alignment: .leading, spacing: 4) {
            Text(L10n.t("Was im Jahr kommt", "Due over the next 12 months")).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
            ForEach(Array(lage.jahr.prefix(8).enumerated()), id: \.offset) { _, p in
                HStack {
                    Text(p.name).lineLimit(1)
                    Spacer()
                    Text(BalanceSubMetricsLabel.kurzdatum(p.termin)).foregroundColor(.sbTextSecondary)
                    Text(euro(p.cent)).frame(minWidth: 60, alignment: .trailing)
                }
                .monospacedDigit()
                .accessibilityElement(children: .combine)
            }
            if lage.jahr.count > 8 { Text(L10n.t("und \(lage.jahr.count - 8) weitere", "and \(lage.jahr.count - 8) more")).foregroundColor(.sbTextSecondary) }
            let rate = euro((summe + 1199) / 1200 * 100)
            Text(L10n.t("Zusammen \(euro(summe)). Dafür wären \(rate) im Monat zurückzulegen.", "\(euro(summe)) in total. You would need to set aside \(rate) a month for it."))
                .foregroundColor(.sbTextSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
