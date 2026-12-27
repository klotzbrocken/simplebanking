import SwiftUI

/// Der Finanzstatus: ein Wort aus vier Zahlen, die auch sonst in der App stehen.
///
/// Bis 2.5.2 stand hier der „Money Mass Index“, im Kern der Kontostand von heute geteilt durch die Ausgaben. Er stieg mit jedem
/// Gehalt und fiel bis zum nächsten: Auf Testkonten wechselte die Note in fast jedem Monat. Darum zählen hier nur volle Monate,
/// der übliche Tiefststand und die Tage im Minus. Verglichen wird nur mit eigenen Zahlen, nie mit anderen Kunden.
struct Finanzstatus: Equatable, Sendable {
    /// Rot, gelb, grün. Der Rohwert ist, was der Punkt zählt.
    enum Note: Int, Sendable { case schlecht, mittel, gut }
    enum Stufe: Sendable { case solide, inOrdnung, angespannt, kritisch }

    /// Was ein Konto beiträgt. Gerechnet mit allem anderen in `Reichweite.lage`.
    struct Konto: Sendable {
        /// Die letzten 13 Monate, wie in „Einnahmen vs. Ausgaben“: für dieses Konto allein und ohne Überträge zwischen eigenen Konten.
        let monate: [EinAusMonat], ohneUmbuchungen: [EinAusMonat]
        /// Im Monat in Cent, wie in „Abos & Verträge“.
        let fixkosten: Int
        /// Der Stand am Ende jedes Tages bis gestern, höchstens ein Jahr. `nil` ohne Kontostand.
        let staende: [Int]?
        /// Ab wann alle Umsätze da sind.
        let beginn: Date

        init(_ k: Reichweite.Konto, staende: [Int]?, beginn: Date) {
            let spar = EinAusDaten.sparKennungen(liste: k.liste, zuordnung: k.zuordnung)
            func monate(_ ohneUmbuchungen: Bool) -> [EinAusMonat] {
                EinAusDaten.monate(buchungen: k.buchungen, sparKennungen: spar, ohneUmbuchungen: ohneUmbuchungen, anzahl: 13, jetzt: k.heute)
            }
            (self.monate, self.ohneUmbuchungen) = (monate(false), monate(true))
            fixkosten = Glatt.cents(k.liste.filter { Verpflichtungen.istFixkosten($0, zuordnung: k.zuordnung) }.reduce(0) { $0 + Verpflichtungen.monatsbetrag($1) })
            (self.staende, self.beginn) = (staende, beginn)
        }
    }

    struct Minus: Equatable, Sendable {
        let tage: Int, von: Int
        /// Der letzte dieser Tage.
        let zuletzt: Date?
        /// So viele Tage ist das her.
        let her: Int
        /// Gerade jetzt.
        let heute: Bool
    }

    /// So viele volle Monate, höchstens zwölf. Mit sechs hing das Ergebnis daran, ob ein Gehalt mehr oder weniger hineinfiel.
    let monate: Int
    /// Je Monat im Durchschnitt, in Cent.
    let einnahmen: Int, ausgaben: Int, fixkosten: Int
    /// Wie tief das Geld im Monat sonst geht (`Vorschau.tiefststand`), in Cent. `nil` unter drei vollen Monaten oder ohne Kontostand.
    let tief: Int?
    let minus: Minus?
}

extension Finanzstatus {
    /// `lagen`: die gezeigten Konten. `nil`, solange kein voller Monat da ist.
    init?(_ lagen: [Reichweite.Lage], alleKonten: Bool = false) {
        let konten = lagen.compactMap(\.status), kalender = Calendar.current
        // Nur so weit zurück, wie alle Konten reichen. Sonst fehlte, was auf dem jüngsten geschah.
        guard let heute = lagen.first.map({ kalender.startOfDay(for: $0.heute) }), let beginn = konten.map(\.beginn).max() else { return nil }
        let voll = konten.flatMap { alleKonten ? $0.ohneUmbuchungen : $0.monate }.filter { !$0.laufend && $0.monat >= beginn }
        monate = Set(voll.map(\.monat)).count
        guard monate > 0 else { return nil }
        einnahmen = Glatt.cents(voll.reduce(0) { $0 + $1.einnahmen }) / monate
        ausgaben = Glatt.cents(voll.reduce(0) { $0 + $1.ausgaben }) / monate
        fixkosten = konten.reduce(0) { $0 + $1.fixkosten }

        let staende = konten.compactMap(\.staende), tage = staende.map(\.count).min() ?? 0
        guard staende.count == konten.count, tage > 0 else { (tief, minus) = (nil, nil); return }
        let gemeinsam = staende.map { Array($0.suffix(tage)) }
        tief = Vorschau.tiefststand((0..<tage).map { t in gemeinsam.reduce(0) { $0 + $1[t] } }, heute: heute, kalender)
        // Guthaben auf einem Konto hilft dem anderen nicht: Ein Tag zählt, sobald eins im Minus endet.
        let rot = (0..<tage).filter { t in gemeinsam.contains { $0[t] < 0 } }
        let her = rot.last.map { tage - $0 } ?? 0
        minus = .init(tage: rot.count, von: tage, zuletzt: rot.isEmpty ? nil : kalender.date(byAdding: .day, value: -her, to: heute), her: her,
                      heute: lagen.contains { ($0.prognose?.start ?? 0) < 0 })
    }

    // MARK: - Vier Punkte

    /// Was im Monat übrig bleibt. Gespartes ist nicht ausgegeben und zählt mit.
    var uebrig: Int { einnahmen - ausgaben }

    /// Grün ab einem Zehntel der Einnahmen. Bis 5 % darunter gleicht es sich aus, erst dann ist es rot. Auch dann nicht, wenn die
    /// Reserve das noch ein Jahr trägt: Wer von Erspartem lebt oder etwas Großes gekauft hat, ist nicht in Not.
    var uebrigNote: Note {
        guard uebrig < 0 else { return einnahmen > 0 && 10 * uebrig >= einnahmen ? .gut : .mittel }
        return 20 * -uebrig <= einnahmen || 12 * -uebrig <= tief ?? 0 ? .mittel : .schlecht
    }
    /// Reicht das Geld am tiefsten Tag noch für einen ganzen Monat?
    var reserveNote: Note? { tief.map { $0 < 0 ? .schlecht : $0 >= ausgaben ? .gut : .mittel } }
    /// Rot, wenn mehr als jeder zehnte Tag im Minus endete, zuletzt in den letzten drei Monaten.
    var minusNote: Note? { minus.map { $0.tage == 0 && !$0.heute ? .gut : 10 * $0.tage > $0.von && $0.her <= 90 ? .schlecht : .mittel } }
    /// Viel Festes macht unbeweglich, ist allein aber noch keine Not. Darum nie rot.
    var fixNote: Note? { fixkosten == 0 || einnahmen == 0 ? nil : 2 * fixkosten <= einnahmen ? .gut : .mittel }

    // MARK: - Ein Wort

    /// Jeder Punkt zählt gleich viel, und was die App nicht weiß, zählt wie gelb. Solide: höchstens einer ist nicht grün.
    /// In Ordnung: keiner ist rot, aber auch nicht alle vier gelb. Kritisch: mindestens zwei sind rot, und die anderen gleichen das nicht aus.
    var stufe: Stufe {
        let noten = [uebrigNote, reserveNote ?? .mittel, minusNote ?? .mittel, fixNote ?? .mittel]
        return switch noten.reduce(0, { $0 + $1.rawValue }) {
        case 7...: .solide
        case 5... where !noten.contains(.schlecht): .inOrdnung
        case 3...: .angespannt
        default: .kritisch
        }
    }

    /// Aus weniger als drei Monaten oder ohne Kontostand ist es nur ein erster Eindruck.
    var vorlaeufig: Bool { monate < 3 || tief == nil }
}

// MARK: - Worte

@MainActor
extension Finanzstatus {
    struct Punkt: Identifiable {
        let titel: String, wert: String, satz: String, ziel: String
        let note: Note?
        /// Warum er nicht grün ist, für den Satz unter dem Wort.
        let grund: String
        var id: String { titel }
    }

    /// Ohne Kontostand oder mit zu wenigen Monaten bleiben zwei Punkte offen. `unklar` sagt, warum der Kontostand fehlt.
    func punkte(alleKonten: Bool, unklar: String?) -> [Punkt] {
        let euro = Glatt.euro, offen = unklar ?? L10n.t("Dafür braucht die App den Kontostand und drei volle Monate.", "The app needs the balance and three full months for this.")
        let traegt = uebrig < 0 && uebrigNote == .mittel && 20 * -uebrig > einnahmen
        let anteil = einnahmen > 0 ? L10n.t(" Das sind \(100 * uebrig / einnahmen)\u{A0}% der Einnahmen.", " That is \(100 * uebrig / einnahmen)% of your income.") : ""
        let reservetage = tief.map { ausgaben > 0 ? max(0, $0) * 30 / ausgaben : 0 } ?? 0
        return [
            .init(titel: L10n.t("Bleibt übrig", "Left over"),
                  wert: (uebrig > 0 ? "+" : "") + euro(uebrig) + L10n.t(" im Monat", " a month"),
                  satz: L10n.t("Im Schnitt kommen \(euro(einnahmen)) herein, \(euro(ausgaben)) gehen weg.", "On average, \(euro(einnahmen)) comes in and \(euro(ausgaben)) goes out.") + anteil
                      + (traegt ? L10n.t(" Die Reserve trägt das noch mindestens ein Jahr.", " Your reserve can cover that for at least another year.") : ""),
                  ziel: L10n.t("Grün ab 10\u{A0}%. Gespartes zählt nicht als Ausgabe.", "Green from 10%. Savings don't count as spending."), note: uebrigNote,
                  grund: uebrigNote == .schlecht || traegt ? L10n.t("es geht mehr weg, als hereinkommt", "more goes out than comes in")
                      : uebrig < 0 ? L10n.t("es bleibt nichts übrig", "nothing is left over") : L10n.t("es bleibt kaum etwas übrig", "hardly anything is left over")),
            .init(titel: L10n.t("Reserve", "Reserve"),
                  wert: tief.map { tief in
                      tief < 0 ? L10n.t("Keine", "None") : ausgaben == 0 ? euro(tief) : reservetage == 1 ? L10n.t("1 Tag", "1 day")
                          : reservetage < 60 ? L10n.t("\(reservetage) Tage", "\(reservetage) days")
                          : L10n.t("\(reservetage / 30) Monate", "\(reservetage / 30) months")
                  } ?? "–",
                  satz: tief.map { tief in
                      L10n.t("Am tiefsten Tag im Monat sind meist \(euro(tief)) da.", "On the lowest day of the month there is usually \(euro(tief)).")
                          + (tief > 0 && ausgaben > 0 ? L10n.t(" So lange reicht das ohne neues Geld.", " That is how long it lasts without new money.") : "")
                  } ?? offen,
                  ziel: L10n.t("Grün ab einem Monat. Geld auf Konten außerhalb der App fehlt hier.", "Green from one month. Money in accounts outside the app is missing here."), note: reserveNote,
                  grund: reserveNote == .schlecht ? alleKonten ? L10n.t("alle Konten zusammen rutschen im Monat meist ins Minus", "all accounts together usually dip below zero during the month")
                          : L10n.t("das Konto rutscht im Monat meist ins Minus", "the account usually dips below zero during the month")
                      : L10n.t("die Reserve reicht nicht für einen Monat", "the reserve doesn't cover a month")),
            .init(titel: L10n.t("Tage im Minus", "Days overdrawn"),
                  wert: minus.map { L10n.t("\($0.tage) von \($0.von)", "\($0.tage) of \($0.von)") } ?? "–",
                  satz: minus.map { m in
                      (m.heute ? alleKonten ? L10n.t("Gerade ist ein Konto im Minus.", "One account is overdrawn right now.") : L10n.t("Gerade ist das Konto im Minus.", "The account is overdrawn right now.")
                          : m.zuletzt.map { L10n.t("Zuletzt am \(SubscriptionsView.fmtDate($0)).", "Most recently on \(SubscriptionsView.fmtDate($0)).") }
                              ?? L10n.t("Kein Tag endete im Minus.", "No day ended below zero."))
                          + (alleKonten ? L10n.t(" Ein Tag zählt, sobald ein Konto im Minus ist.", " A day counts as soon as one account is overdrawn.") : "")
                  } ?? offen,
                  ziel: L10n.t("Grün bei 0. Rot, wenn es mehr als jeder zehnte Tag ist.", "Green at 0. Red when it is more than every tenth day."), note: minusNote,
                  grund: minusNote == .schlecht ? alleKonten ? L10n.t("ein Konto ist oft im Minus", "an account is often overdrawn") : L10n.t("das Konto ist oft im Minus", "the account is often overdrawn")
                      : alleKonten ? L10n.t("ein Konto war an einzelnen Tagen im Minus", "an account was overdrawn on some days") : L10n.t("das Konto war an einzelnen Tagen im Minus", "the account was overdrawn on some days")),
            .init(titel: L10n.t("Fest verplant", "Committed"),
                  wert: fixNote == nil ? "–" : "\((100 * fixkosten + einnahmen - 1) / einnahmen)\u{A0}%",
                  satz: fixkosten == 0 ? L10n.t("Noch sind keine Fixkosten erkannt.", "No fixed costs have been found yet.")
                      : L10n.t("Von den Einnahmen gehen \(euro(fixkosten)) im Monat an Fixkosten, wie in „Abos & Verträge“.", "\(euro(fixkosten)) of your monthly income goes to fixed costs, as in “Subscriptions & contracts”."),
                  ziel: L10n.t("Grün bis zur Hälfte.", "Green up to half."), note: fixNote,
                  grund: L10n.t("mehr als die Hälfte der Einnahmen ist fest verplant", "more than half of your income is committed")),
        ]
    }

    /// Ein Satz: was den Ausschlag gibt, höchstens zwei Gründe, Rotes zuerst.
    func satz(_ punkte: [Punkt]) -> String {
        // Reserve und Tage im Minus sagen dasselbe, wenn beide rot sind.
        let rot = punkte.filter { $0.note == .schlecht }.map(\.grund).filter { !(reserveNote == .schlecht && $0 == punkte[2].grund) }
        let gelb = punkte.filter { $0.note == .mittel }.map(\.grund)
        let gruende = (rot.isEmpty ? gelb : rot).prefix(2).joined(separator: L10n.t(", und ", ", and "))
        switch stufe {
        case .solide: return gruende.isEmpty ? L10n.t("Was die App prüfen kann, ist im grünen Bereich.", "Everything the app can check is in the green.")
            : L10n.t("Fast alles ist im grünen Bereich, aber \(gruende).", "Almost everything is in the green, but \(gruende).")
        case .inOrdnung: return gruende.isEmpty ? L10n.t("Nichts ist rot.", "Nothing is red.") : L10n.t("Nichts ist rot, aber \(gruende).", "Nothing is red, but \(gruende).")
        case .angespannt, .kritisch: return gruende.prefix(1).uppercased() + gruende.dropFirst() + "."
        }
    }

    var hinweis: String? {
        guard vorlaeufig else { return nil }
        return monate < 3 ? monate == 1 ? L10n.t("Vorläufig, denn bisher gibt es erst einen vollen Monat Umsätze.", "Preliminary, as there is only one full month of transactions so far.")
                : L10n.t("Vorläufig, denn bisher gibt es erst zwei volle Monate Umsätze.", "Preliminary, as there are only two full months of transactions so far.")
            : L10n.t("Vorläufig, denn ohne Kontostand bleiben zwei Punkte offen.", "Preliminary, as two points stay open without a balance.")
    }
}

extension Finanzstatus.Stufe {
    var wort: String {
        switch self {
        case .solide: L10n.t("Solide", "Solid")
        case .inOrdnung: L10n.t("In Ordnung", "Okay")
        case .angespannt: L10n.t("Angespannt", "Strained")
        case .kritisch: L10n.t("Kritisch", "Critical")
        }
    }

    /// Vier Formen, damit das Wort nicht nur an der Farbe hängt.
    var zeichen: String {
        switch self {
        case .solide: "checkmark.seal.fill"
        case .inOrdnung: "checkmark.circle.fill"
        case .angespannt: "exclamationmark.circle.fill"
        case .kritisch: "exclamationmark.triangle.fill"
        }
    }

    var farbe: Color {
        switch self {
        case .solide, .inOrdnung: .sbGreenStrong
        case .angespannt: .sbOrangeStrong
        case .kritisch: .sbRedStrong
        }
    }
}

// MARK: - Ansicht

/// Reiter „Finanzstatus“ in den Auswertungen. Rechnet nichts selbst, die Zahlen je Konto liegen in `ReichweiteStand`.
struct FinanzstatusView: View {
    let konten: [BankSlot]
    let alleKonten: Bool
    @ObservedObject private var reichweite = ReichweiteStand.shared

    var body: some View {
        let lagen = konten.compactMap { reichweite.lagen[$0.id] }, status = Finanzstatus(lagen, alleKonten: alleKonten)
        VStack(spacing: 0) {
            TabHeader(L10n.t("Finanzstatus", "Financial health"),
                      subtitle: status.map { $0.monate == 1 ? L10n.t("Aus dem letzten vollen Monat", "From the last full month") : L10n.t("Aus den letzten \($0.monate) vollen Monaten", "From the last \($0.monate) full months") }
                          ?? L10n.t("Wie steht es um dein Geld?", "How are your finances doing?"))
            Divider()
            if let status {
                ScrollView { inhalt(status, unklar: lagen.contains { $0.grund == .dispo } ? Reichweite.Lage.Grund.dispo.text : nil).padding(20) }
            } else if !reichweite.gerechnet {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(L10n.t("Noch kein Finanzstatus", "No financial health yet"), systemImage: "heart.text.square",
                                       description: Text(L10n.t("Er braucht mindestens einen vollen Monat Umsätze auf einem Konto in Euro.", "It needs at least one full month of transactions in a euro account.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.panelBackground)
    }

    private func inhalt(_ s: Finanzstatus, unklar: String?) -> some View {
        let punkte = s.punkte(alleKonten: alleKonten, unklar: unklar)
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Label { Text(s.stufe.wort).foregroundColor(.sbTextPrimary) } icon: { Image(systemName: s.stufe.zeichen).foregroundColor(s.stufe.farbe) }
                    .font(.system(size: 30, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(s.satz(punkte)).font(.system(size: 14))
                if let hinweis = s.hinweis { Label(hinweis, systemImage: "info.circle").font(.system(size: 12)).foregroundColor(.secondary) }
                skala(s.stufe)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashboardCard(padding: 16)

            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow { karte(punkte[0]); karte(punkte[1]) }
                GridRow { karte(punkte[2]); karte(punkte[3]) }
            }

            Text(L10n.t("Alle vier Punkte zählen gleich viel. Solide: Höchstens einer ist gelb. In Ordnung: Keiner ist rot. Angespannt: Etwas ist rot, oder alle sind gelb. Kritisch: Rot überwiegt. Gezählt werden nur volle Monate, darum ist es egal, ob das Gehalt gerade kam. Das ist kein Bonitätswert und keine Beratung.",
                        "All four points count the same. Solid: at most one is yellow. Okay: none is red. Strained: something is red, or all are yellow. Critical: mostly red. Only full months count, so it doesn't matter whether your salary has just arrived. This is not a credit score or financial advice.")
                 + (alleKonten ? L10n.t(" Überträge zwischen deinen Konten zählen nicht mit.", " Transfers between your accounts don't count.")
                    : L10n.t(" Überträge von und zu deinen anderen Konten zählen hier mit, bei „Alle Konten“ nicht.", " Transfers to and from your other accounts count here, but not under “All accounts”.")))
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Wo das Wort auf den vier Stufen steht.
    private func skala(_ stufe: Finanzstatus.Stufe) -> some View {
        HStack(spacing: 4) {
            ForEach([Finanzstatus.Stufe.kritisch, .angespannt, .inOrdnung, .solide], id: \.self) { s in
                VStack(spacing: 4) {
                    Capsule().fill(s == stufe ? s.farbe : Color.sbBorder).frame(height: 6)
                    Text(s.wort).font(.system(size: 11, weight: s == stufe ? .semibold : .regular)).foregroundColor(s == stufe ? .primary : .secondary)
                }
            }
        }
        .padding(.top, 4)
        .accessibilityHidden(true)
    }

    private func karte(_ p: Finanzstatus.Punkt) -> some View {
        let (zeichen, farbe, wort): (String, Color, String) = switch p.note {
        case .gut: ("checkmark.circle.fill", .sbGreenStrong, L10n.t("Grün", "Green"))
        case .mittel: ("exclamationmark.circle.fill", .sbOrangeStrong, L10n.t("Gelb", "Yellow"))
        case .schlecht: ("exclamationmark.triangle.fill", .sbRedStrong, L10n.t("Rot", "Red"))
        case nil: ("questionmark.circle", .secondary, L10n.t("Offen", "Open"))
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: zeichen).foregroundColor(farbe).accessibilityLabel(Text(wort))
                Text(p.titel)
            }
            .font(.system(size: 13, weight: .semibold))
            Text(p.wert).font(.system(size: 21, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(p.satz).font(.system(size: 12))
            Text(p.ziel).font(.system(size: 11)).foregroundColor(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dashboardCard(padding: 14)
        .accessibilityElement(children: .combine)
    }
}
