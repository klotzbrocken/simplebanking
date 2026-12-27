import Charts
import SwiftUI

/// Reiter „Prognose“ in den Auswertungen, dasselbe wie der Finanzausblick auf dem iPhone (`App/Vorhersage.swift`).
/// Rechnet nichts selbst: Urteil und Kurve je Konto liegen in `ReichweiteStand`. Konten werden nie verrechnet.
struct PrognoseView: View {
    let konten: [BankSlot]
    @ObservedObject private var reichweite = ReichweiteStand.shared
    @State private var wahl: String?

    var body: some View {
        let mit = konten.filter { reichweite.lagen[$0.id]?.prognose != nil }
        let slot = mit.first { $0.id == wahl ?? MultibankingStore.shared.activeSlot?.id } ?? mit.first
        let lage = slot.flatMap { reichweite.lagen[$0.id] }
        VStack(spacing: 0) {
            TabHeader(L10n.t("Prognose", "Forecast"),
                      subtitle: L10n.t("Wie sich der Kontostand voraussichtlich entwickelt", "How the balance is likely to develop")) {
                if mit.count > 1, let slot {
                    Menu {
                        ForEach(mit) { k in Button { wahl = k.id } label: { menuCheckItem(name(k), selected: k.id == slot.id) } }
                    } label: { MenuTriggerLabel(text: name(slot)) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(Text(L10n.t("Konto: \(name(slot))", "Account: \(name(slot))")))
                }
            }
            Divider()
            if let slot, let lage, let e = lage.prognose {
                // Je Konto ein eigener Zustand: Der gewählte Tag gehört zu dieser Kurve.
                ScrollView { Prognoseblatt(e: e, lage: lage, slotId: slot.id).padding(20) }.id(slot.id)
            } else if !reichweite.gerechnet {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(L10n.t("Noch keine Prognose", "No forecast yet"), systemImage: "chart.xyaxis.line",
                                       description: Text(konten.lazy.compactMap { reichweite.lagen[$0.id]?.grund }.first { $0 == .dispo }?.text
                                           ?? L10n.t("Dafür braucht die App einen Kontostand und Umsätze auf einem Konto in Euro.", "The app needs a balance and transactions in a euro account for this.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.panelBackground)
    }

    private func name(_ k: BankSlot) -> String { k.nickname?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? k.displayName }
}

private struct Prognoseblatt: View {
    let e: Prognose.Ergebnis
    let lage: Reichweite.Lage
    let slotId: String
    @AppStorage(Kontowetter.schalterKey) private var wetter = false
    @State private var gewaehlt: Int?

    var body: some View {
        // Nach einem Abruf kann die Kurve kürzer sein als vorher.
        let tag = e.tage[min(gewaehlt ?? e.tief.tag, e.ende.tag)]
        VStack(alignment: .leading, spacing: 14) {
            Grid(horizontalSpacing: 12) {
                GridRow { karte { urteil }; karte { tiefpunkt } }
            }
            if let hinweis { Label(hinweis, systemImage: "info.circle").font(.system(size: 12)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
            karte {
                stichtagszeile
                kurve(tag.tag)
            }
            Grid(horizontalSpacing: 12) {
                GridRow {
                    // Der gewählte Tag steht daneben: Darüber schöbe er die Liste beim Klicken unter der Maus weg.
                    karte { zahlungen }
                    VStack(spacing: 12) {
                        karte { detail(tag) }.fixedSize(horizontal: false, vertical: true)
                        karte { ForEach(e.abschnitte, id: \.ende.tag) { abschnitt($0) } }
                    }
                }
            }
            DisclosureGroup(L10n.t("Warum diese Prognose?", "Why this forecast?")) {
                Text(warum).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
        }
        .font(.system(size: 12))
    }

    private func karte(@ViewBuilder _ inhalt: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8, content: inhalt)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .dashboardCard(padding: 14)
    }

    // MARK: Oben: reicht es, und wie tief geht es?

    @ViewBuilder private var urteil: some View {
        if let v = lage.vorschau {
            Urteilsblock(vorschau: v, termin: lage.termin, lage: lage)
        } else if let grund = lage.grund {
            Label(grund.text, systemImage: "questionmark.circle").fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tiefpunkt: some View {
        let tief = e.tief
        return VStack(alignment: .leading, spacing: 4) {
            Text(L10n.t("Niedrigster erwarteter Kontostand, nächste \(e.tage.count) Tage", "Lowest expected balance, next \(e.tage.count) days")).foregroundColor(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Glatt.euro(tief.stand)).font(.system(size: 26, weight: .bold)).foregroundColor(tief.stand < 0 ? .sbRedStrong : .primary)
                Text("· " + amTag(tief)).font(.system(size: 13)).foregroundColor(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            if e.start < 0 { Text(L10n.t("Das Konto ist im Minus.", "The account is overdrawn.")).foregroundColor(.sbRedStrong) }
            if lage.pufferCent > 0 {
                Text(L10n.t("Dein Puffer von \(Glatt.euro(lage.pufferCent)) ", "Your buffer of \(Glatt.euro(lage.pufferCent)) ")
                     + (e.unter(lage.pufferCent).map { L10n.t("wird \(amTag($0)) unterschritten.", "will be undercut \(amTag($0)).") } ?? L10n.t("bleibt unberührt.", "stays untouched.")))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    // MARK: Kurve

    /// Heute, jede Woche ein Tag und der letzte: für die Zeile und die Achse darunter dieselben.
    private var stichtage: [Int] { [0, 7, 14, 21, e.ende.tag] }
    /// Heute zählt der Stand jetzt, sonst der am Abend.
    private func stand(_ t: Int) -> Int { t == 0 ? e.start : e.tage[t].stand }

    private var stichtagszeile: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(stichtage, id: \.self) { t in
                VStack(spacing: 4) {
                    Text(t == 0 ? L10n.t("Heute", "Today") : BalanceSubMetricsLabel.kurzdatum(e.tage[t].datum)).foregroundColor(.secondary)
                    if wetter { Wetterzeichen(stufe: BalanceSignal.stufe(Double(stand(t)) / 100, slotId: slotId), groesse: 26) }
                    Text(Glatt.euro(stand(t))).fontWeight(.semibold).foregroundColor(stand(t) < 0 ? .sbRedStrong : .primary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func kurve(_ tag: Int) -> some View {
        let rot = Color.sbRedStrong, tief = e.tief, labels = Set(Prognose.beschriftet(e))
        let farbe = e.start < 0 ? .sbGreenStrong : BalanceSignal.style(for: BalanceSignal.stufe(Double(e.start) / 100, slotId: slotId)).amountColor
        // Null nur mit drin, wenn sie nah ist: Sonst wirkt jede Kurve flach.
        let werte = e.tage.map { Double($0.stand) / 100 }, lo = werte.min() ?? 0, hi = werte.max() ?? 0
        let nahNull = lo < abs(werte[0]) / 5, rand = max((hi - lo) * 0.12, 50)
        // Unten mehr: Dort steht „Tiefpunkt“, darunter gleich das Datum.
        let bereich = ((nahNull ? min(0, lo) : lo) - 1.5 * rand)...(hi + rand)
        // Unter null rot. Der Verlauf spannt sich über die Höhe der Marke, also vom Höchst- zum Tiefstwert. Bleibt alles darüber, kommt
        // kein Rot vor, sonst schaut es am tiefsten Punkt unter der Linie hervor.
        let null = max(0, hi) - min(0, lo) > 0 ? max(0, hi) / (max(0, hi) - min(0, lo)) : 1
        let tiefe = lo < 0 ? rot : farbe
        func verlauf(_ oben: (Double, Double), _ unten: (Double, Double)) -> LinearGradient {
            .init(stops: [.init(color: farbe.opacity(oben.0), location: 0), .init(color: farbe.opacity(oben.1), location: null),
                          .init(color: tiefe.opacity(unten.0), location: null), .init(color: tiefe.opacity(unten.1), location: 1)], startPoint: .top, endPoint: .bottom)
        }
        let imBild = AnnotationOverflowResolution(x: .fit(to: .plot))
        func name(_ text: String, fett: Bool = false) -> some View { Text(text).font(.system(size: 10.5, weight: fett ? .semibold : .regular)).foregroundColor(fett ? .primary : .secondary) }
        return Chart {
            ForEach(e.tage, id: \.tag) { t in
                AreaMark(x: .value("Tag", t.datum), yStart: .value("Boden", nahNull ? 0 : bereich.lowerBound), yEnd: .value("Stand", Double(t.stand) / 100))
                    .foregroundStyle(verlauf((0.16, 0), (0.08, 0.2)))
                LineMark(x: .value("Tag", t.datum), y: .value("Stand", Double(t.stand) / 100))
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .foregroundStyle(verlauf((1, 1), (1, 1)))
                if labels.contains(t.tag) {
                    PointMark(x: .value("Tag", t.datum), y: .value("Stand", Double(t.stand) / 100))
                        .symbolSize(30).foregroundStyle(t.stand < 0 ? rot : farbe)
                        // Kein „Miete +2“: Das liest sich wie ein Betrag. Nach rechts, denn von links fällt meist die Linie herab.
                        .annotation(position: .top, alignment: .leading, spacing: 4, overflowResolution: imBild) {
                            name(t.ereignisse.count > 1 ? L10n.t("\(t.ereignisse.count) Zahlungen", "\(t.ereignisse.count) payments") : t.ereignisse.first?.name ?? "")
                        }
                }
            }
            PointMark(x: .value("Tag", tief.datum), y: .value("Stand", Double(tief.stand) / 100))
                .symbolSize(60).foregroundStyle(tief.stand < 0 ? rot : .primary)
                .annotation(position: .bottom, spacing: 4, overflowResolution: imBild) { name(L10n.t("Tiefpunkt", "Low point"), fett: true) }
            if lage.pufferCent > 0, bereich.contains(Double(lage.pufferCent) / 100) {
                RuleMark(y: .value("Puffer", Double(lage.pufferCent) / 100)).foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) { name(L10n.t("Puffer", "Buffer")) }
            }
            if nahNull { RuleMark(y: .value("Null", 0)).foregroundStyle(rot.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1)) }
            RuleMark(x: .value("Auswahl", e.tage[tag].datum)).foregroundStyle(Color.primary.opacity(gewaehlt == nil ? 0 : 0.3))
        }
        // Der Tag unter dem Mauszeiger. Geht der weg, bleibt der letzte stehen.
        .chartOverlay { proxy in
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    guard case .active(let ort) = phase, let feld = proxy.plotFrame.map({ geo[$0] }), feld.contains(ort),
                          let d: Date = proxy.value(atX: ort.x - feld.minX) else { return }
                    gewaehlt = e.tage.min { abs($0.datum.timeIntervalSince(d)) < abs($1.datum.timeIntervalSince(d)) }?.tag
                }
            }
        }
        .chartXScale(domain: e.tage[0].datum...e.ende.datum)
        .chartXAxis {
            AxisMarks(values: stichtage.map { e.tage[$0].datum }) { t in
                AxisGridLine()
                AxisValueLabel(anchor: t.index == t.count - 1 ? .topTrailing : .topLeading) { Text(t.as(Date.self).map(BalanceSubMetricsLabel.kurzdatum) ?? "") }
            }
        }
        .chartYAxis { AxisMarks(position: .leading) { t in AxisGridLine(); AxisValueLabel { Text(t.as(Double.self).map(Glatt.text) ?? "") } } }
        .chartYScale(domain: bereich)
        .frame(height: 210)
        // Alles darin steht darunter auch als Text.
        .accessibilityHidden(true)
    }

    // MARK: Zahlen dazu

    /// Was in einem Teil der Zeit fließt, vom Stand davor bis zum Stand am letzten Tag.
    private func abschnitt(_ a: Prognose.Ergebnis) -> some View {
        let erster = a.tage[0].tag == 0, bis = lang(a.ende.datum), tage = a.tage.count, amTag = Glatt.euro(e.rate.amTag ?? 0)
        let festes = [(L10n.t("Fixkosten", "Fixed costs"), -a.fixkosten), (L10n.t("Sparraten", "Savings transfers"), -a.sparraten), (L10n.t("Vorgemerkt", "Pending"), -a.vorgemerkt)]
        let alltag = (tage == 1 ? L10n.t("Alltag, 1 Tag × \(amTag)", "Everyday, 1 day × \(amTag)") : L10n.t("Alltag, \(tage) Tage × \(amTag)", "Everyday, \(tage) days × \(amTag)"), -a.alltag)
        let einnahmen = (L10n.t("Regelmäßige Einnahmen", "Regular income"), a.regelmaessig)
        func zeilen(_ z: [(String, Int)]) -> some View { ForEach(z.filter { $0.1 != 0 }, id: \.0) { zeile($0.0, $0.1, fluss: true) } }
        return VStack(alignment: .leading, spacing: 5) {
            Text(!erster ? L10n.t("Danach bis \(bis)", "After that, until \(bis)")
                 : e.gehaltAm.map { $0 > a.ende.datum ? L10n.t("Bis zum Gehalt am \(lang($0))", "Until payday on \(lang($0))") : L10n.t("Heute", "Today") }
                     ?? L10n.t("Nächste \(e.tage.count) Tage", "Next \(e.tage.count) days"))
                .font(.system(size: 13, weight: .semibold))
            zeile(erster ? L10n.t("Kontostand jetzt", "Balance now") : L10n.t("Stand am Vortag", "Balance the day before"), a.start)
            if erster {
                zeilen(festes)
                zeile(e.gehaltAm == nil ? L10n.t("Nach allen festen Posten", "After all fixed costs")
                      : lage.pufferCent > 0 ? L10n.t("Frei samt Puffer", "Free including buffer") : L10n.t("Frei bis zum Gehalt", "Free until payday"), a.frei, fett: true)
                zeilen([einnahmen, alltag])
            } else {
                zeilen([(L10n.t("Gehalt", "Salary"), a.einnahmen), einnahmen] + festes + [alltag])
            }
            Divider()
            zeile(a.ende.tag == 0 ? L10n.t("Erwartet heute Abend", "Expected tonight") : L10n.t("Erwartet am \(bis)", "Expected on \(bis)"), a.ende.stand, fett: true)
        }
        .padding(.bottom, erster && e.abschnitte.count > 1 ? 10 : 0)
        .accessibilityElement(children: .combine)
    }

    /// Was an einem Tag passiert: was fällig ist, und ein normaler Alltag.
    private func detail(_ t: Prognose.Tag) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(t.tag == 0 ? L10n.t("Heute", "Today") : lang(t.datum)).font(.system(size: 13, weight: .semibold))
                if t.tag == e.tief.tag { Text(L10n.t("Tiefpunkt", "Low point")).foregroundColor(.secondary) }
            }
            zeile(t.tag == 0 ? L10n.t("Kontostand jetzt", "Balance now") : L10n.t("Stand am Vortag", "Balance the day before"), e.anfang(t))
            ForEach(Array(t.ereignisse.enumerated()), id: \.offset) { zeile($1.name, $1.cent, fluss: true) }
            if t.variabel > 0 { zeile(L10n.t("Alltag, normaler Tag", "Everyday, a normal day"), -t.variabel, fluss: true) }
            if t.ereignisse.isEmpty, t.variabel == 0 { Text(L10n.t("Nichts erwartet.", "Nothing expected.")).foregroundColor(.secondary) }
            Divider()
            zeile(t.tag == 0 ? L10n.t("Erwartet heute Abend", "Expected tonight") : L10n.t("Erwartet am Tagesende", "Expected by end of day"), t.stand, fett: true)
            Text(L10n.t("Zeig in der Kurve auf einen Tag oder wähl links eine Zahlung.", "Point at a day in the curve or pick a payment on the left.")).font(.system(size: 11)).foregroundColor(.secondary).padding(.top, 4)
        }
        .accessibilityElement(children: .combine)
    }

    /// Jede Zahlung einzeln: Eine Tagessumme mischt Gehalt und Abbuchung zu einer Zahl, die keiner kennt.
    private var zahlungen: some View {
        let alle = e.tage.flatMap { t in t.ereignisse.map { (t, $0) } }
        return VStack(alignment: .leading, spacing: 0) {
            Text(L10n.t("Erwartete Zahlungen", "Expected payments")).font(.system(size: 13, weight: .semibold)).padding(.bottom, 4)
            if alle.isEmpty { Text(L10n.t("Nichts erwartet.", "Nothing expected.")).foregroundColor(.secondary) }
            ForEach(Array(alle.enumerated()), id: \.offset) { _, paar in
                Button { gewaehlt = paar.0.tag } label: {
                    HStack(spacing: 10) {
                        Text(paar.0.tag == 0 ? L10n.t("Heute", "Today") : BalanceSubMetricsLabel.kurzdatum(paar.0.datum)).monospacedDigit().foregroundColor(.secondary).frame(width: 44, alignment: .leading)
                        zeile(paar.1.name, paar.1.cent, fluss: true, leise: false)
                    }
                    .padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hinweis(L10n.t("Zeigt den Tag", "Shows the day"))
            }
        }
    }

    // MARK: Worte

    private var hinweis: String? {
        var s: [String] = []
        switch e.rate.basis {
        case .keine: s.append(L10n.t("Weniger als 14 Tage Umsätze: Die Kurve zeigt nur bekannte Zahlungen, keine Alltagsausgaben.", "Less than 14 days of transactions: the curve only shows known payments, no everyday spending."))
        case .knapp: s.append(L10n.t("Erst \(e.rate.tage) Tage Umsätze, die Alltagsausgaben sind grob geschätzt.", "Only \(e.rate.tage) days of transactions so far, so everyday spending is a rough estimate."))
        case .mittel, .voll: break
        }
        switch e.lohn {
        case .geplant: break
        case .keins, .ausgeschaltet: s.append(L10n.t("Kein Gehalt erkannt, darum ist keins eingeplant.", "No salary detected, so none is planned."))
        case .ausgeblieben(let seit): s.append(L10n.t("Das letzte Gehalt kam am \(SubscriptionsView.fmtDate(seit)), darum ist keins eingeplant.", "Your last salary came on \(SubscriptionsView.fmtDate(seit)), so none is planned."))
        }
        if lage.vorschau?.unsicher == true { s.append(L10n.t("Die Bank verrät nicht, was genau im Kontostand steckt.", "The bank doesn't say what exactly the balance includes.")) }
        for t in e.verspaetet {
            s.append(L10n.t("\(t.name) war am \(lang(t.datum)) erwartet und zählt erst, wenn das Geld da ist.", "\(t.name) was expected on \(lang(t.datum)) and only counts once the money is in."))
        }
        if let d = Reichweite.abgerufenBis(slotId), lage.heute.timeIntervalSince(d) > 3 * 86400 {
            s.append(L10n.t("Die Umsätze reichen nur bis zum \(lang(d)). Aktualisiere für eine frische Prognose.", "Transactions only go up to \(lang(d)). Refresh for an up-to-date forecast."))
        }
        return s.isEmpty ? nil : s.joined(separator: " ")
    }

    private var warum: String {
        var s: [String] = []
        if let amTag = e.rate.amTag, amTag > 0 {
            let woche = Glatt.euro(7 * amTag)
            s.append(L10n.t("Gerechnet wird mit dem, was fest abgeht und hereinkommt, und mit einem normalen Alltag von \(Glatt.euro(amTag)) am Tag. Alltag ist alles andere, auch PayPal und einzelne Überweisungen: so viel wie im mittleren Monat der letzten \(min(180, e.rate.tage)) Tage, geteilt durch 30. Ein teurer Monat zieht ihn nicht hoch.",
                            "The calculation uses what is fixed to go out and come in, plus normal everyday spending of \(Glatt.euro(amTag)) a day. Everyday spending is everything else, including PayPal and single transfers: what the median month of the last \(min(180, e.rate.tage)) days came to, divided by 30. One expensive month doesn't push it up."))
            s.append(L10n.t("Nicht zum Alltag zählt, was mehr als eine Woche davon kostet, hier \(woche), außer derselbe Empfänger bekommt mindestens jeden zweiten Monat ähnlich viel. Höchstens eine Ausgabe je 30 Tage fällt so heraus.",
                            "Expenses above a week of that, here \(woche), don't count as everyday unless the same recipient gets a similar amount at least every second month. At most one expense per 30 days is left out this way."))
            s.append(L10n.t("Das Urteil oben folgt aus dem tiefsten Stand dieser Rechnung. „Reicht“ heißt: Es bleibt mindestens eine Woche Alltag übrig. „Reicht voraussichtlich nicht“ heißt: Schon das Feste passt nicht, oder es fehlt mehr als eine Woche Alltag. Dazwischen ist es knapp.",
                            "The verdict above follows from the lowest balance in this calculation. “Enough” means at least a week of everyday spending is left. “Probably not enough” means the fixed costs alone don't fit, or more than a week of everyday spending is missing. In between, it's tight."))
        } else {
            s.append(L10n.t("Gerechnet wird nur mit dem, was fest abgeht und hereinkommt.", "The calculation only uses what is fixed to go out and come in."))
        }
        s.append(L10n.t("Einnahmen zählen nur, wenn sie fest sind: das Gehalt und was seit mindestens drei Monaten einmal im Monat um denselben Tag in etwa gleicher Höhe kommt, auch von deinen anderen Konten. Alles andere zählt erst, wenn es da ist.",
                        "Income only counts if it is fixed: your salary, and anything that has come in once a month for at least three months, around the same day and at about the same amount, including from your other accounts. Everything else only counts once it's in."))
        s.append(L10n.t("Grundlage: \(e.rate.tage) Tage Umsätze, erkannte Fixkosten und Sparraten\(e.lohn == .geplant ? " und dein letztes Gehalt" : "").", "Based on: \(e.rate.tage) days of transactions, detected fixed costs and savings transfers\(e.lohn == .geplant ? " and your last salary" : "")."))
        s.append(L10n.t("Große einzelne Ausgaben kann die App nicht vorhersehen. Die Kurve ist eine Schätzung, kein Versprechen.", "The app can't foresee large single expenses. The curve is an estimate, not a promise."))
        return s.joined(separator: "\n\n")
    }

    /// „24. Januar“ oder „January 24“.
    private func lang(_ d: Date) -> String {
        d.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: AppLanguage.resolved() == .de ? "de_DE" : "en_US")))
    }
    private func amTag(_ t: Prognose.Tag) -> String { t.tag == 0 ? L10n.t("heute", "today") : L10n.t("am \(lang(t.datum))", "on \(lang(t.datum))") }

    /// `fluss`: Geld, das kommt oder geht, mit Vorzeichen. Auf den Cent: Einzeln gerundet ergäben die Zeilen oft nicht die Endzahl.
    private func zeile(_ titel: String, _ cent: Int, fluss: Bool = false, fett: Bool = false, leise: Bool = true) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(titel).foregroundColor(leise && !fett ? .secondary : .primary).lineLimit(1)
            Spacer(minLength: 8)
            Text((fluss && cent > 0 ? "+" : "") + SubscriptionsView.fmt(cent: cent)).monospacedDigit().fixedSize()
                .foregroundColor(fluss && cent > 0 ? .sbGreenStrong : !fluss && cent < 0 ? .sbRedStrong : .primary)
        }
        .fontWeight(fett ? .semibold : nil)
        .accessibilityElement(children: .combine)
    }
}
