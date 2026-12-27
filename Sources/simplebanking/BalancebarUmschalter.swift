import SwiftUI

// MARK: - Maße

/// Die drei Orte der Balancebar (Konzept, Abschnitt 3).
enum BalancebarGroesse {
    case flyout, schmal, gross

    /// Höhe der Zone in Ansicht 2 und 3. Nie höher als die Zeile in Ansicht 1: Ring 72,
    /// linke Spalte der Umsatzliste mindestens 90.
    var zoneHoehe: CGFloat {
        switch self {
        case .flyout: return 72
        case .schmal: return 80
        case .gross:  return 90
        }
    }
    var zoneBreite: CGFloat? { self == .gross ? nil : 176 }
    var zoneMaxBreite: CGFloat { self == .gross ? 546 : 176 }
    var linkeSpalte: CGFloat { self == .gross ? 250 : 128 }
    /// Kontostand in Ansicht 2 und 3; Untergrenze, damit er nicht untergeht.
    var saldoSchrift: CGFloat { self == .gross ? 26 : 22 }
    var monate: Int { self == .gross ? 6 : 3 }
    var kompakt: Bool { self != .gross }
}

// MARK: - Umschalter

/// Die Balancebar mit drei Ansichten.
///
/// Ansicht 1 ist die Zeile, die der Gastgeber heute schon zeichnet (`gehalt`). Sie wird
/// **immer** gelegt, in Ansicht 2 und 3 nur unsichtbar: Darüber liegt die kompakte
/// Zeile und bekommt genau deren Maße. So kann sich die Höhe der Leiste in keinem
/// Zustand ändern, gleich wie hoch Ring, Gehaltspunkte oder IBAN gerade sind.
struct BalancebarUmschalter<Gehalt: View, Links: View>: View {
    @Binding var gemerkt: Int
    let verfuegbar: [BalancebarAnsicht]
    let groesse: BalancebarGroesse
    /// `nil`: für dieses Konto noch nicht gerechnet. Dann bleibt die Zone leer, statt
    /// „Noch keine Umsätze" oder die Zahlen eines anderen Kontos zu zeigen.
    let einAus: [EinAusMonat]?
    let bisGehalt: BisGehalt?
    var alleKonten: Bool = false
    @ViewBuilder let gehalt: () -> Gehalt
    /// Linke Spalte in Ansicht 2 und 3: Kontostand, kleiner und ohne Unterzeile.
    @ViewBuilder let links: () -> Links

    @State private var gezeigt: BalancebarAnsicht?
    @State private var winkel: Double = 0
    @Environment(\.accessibilityReduceMotion) private var ruhig

    private var ansicht: BalancebarAnsicht { BalancebarAnsicht.wirksam(gemerkt, verfuegbar: verfuegbar) }

    var body: some View {
        let g = gezeigt ?? ansicht
        gehalt()
            .opacity(g == .gehalt ? 1 : 0)
            .allowsHitTesting(g == .gehalt)
            .accessibilityHidden(g != .gehalt)
            .overlay {
                if g != .gehalt { kompakteZeile(g) }
            }
            .rotation3DEffect(.degrees(winkel), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
            .onChange(of: ansicht) { _, neu in klappe(zu: neu) }
    }

    private func kompakteZeile(_ a: BalancebarAnsicht) -> some View {
        HStack(alignment: .center, spacing: 12) {
            links()
                .frame(width: groesse.linkeSpalte, alignment: .leading)
            // Umgeschaltet wird per Klick auf die ganze Leiste (`balancebarWechsel`).
            Group {
                if a == .einAus {
                    EinAusZone(monate: einAus.map { Array($0.suffix(groesse.monate)) }, groesse: groesse, alleKonten: alleKonten)
                } else {
                    BisGehaltZone(daten: bisGehalt, groesse: groesse)
                }
            }
            .frame(width: groesse.zoneBreite, height: groesse.zoneHoehe)
            .frame(maxWidth: groesse.zoneMaxBreite)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// Die ganze Leiste klappt um die waagrechte Achse: 170 ms raus, Inhalt tauschen,
    /// 170 ms rein. Bei „Bewegung reduzieren" nur Überblenden.
    private func klappe(zu neu: BalancebarAnsicht) {
        if ruhig {
            withAnimation(.easeInOut(duration: 0.2)) { gezeigt = neu }
            return
        }
        withAnimation(.easeIn(duration: 0.17)) { winkel = 90 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(170))
            gezeigt = neu
            winkel = -90
            withAnimation(.easeOut(duration: 0.17)) { winkel = 0 }
        }
    }
}

// MARK: - Klicks

/// Doppelklick der Karte (Flyout: Umsatzliste öffnen). Die Klicks auf der Leiste
/// verbrauchen den Doppelklick, also reichen sie ihn hierüber weiter.
private struct BalancebarDoppelklickKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

extension EnvironmentValues {
    var balancebarDoppelklick: (() -> Void)? {
        get { self[BalancebarDoppelklickKey.self] }
        set { self[BalancebarDoppelklickKey.self] = newValue }
    }
}

extension View {
    /// Klick irgendwo auf die Leiste: nächste Ansicht (Entscheidung vom 21.11.2026).
    /// Ausgenommen der Kontostand (`rippleBeiKlick`) und echte Knöpfe in der Leiste
    /// (Unterzeile, IBAN), die ihren Klick behalten, weil der innere gewinnt.
    /// Für Tastatur und VoiceOver als benannte Aktion.
    func balancebarWechsel(aktiv: Bool, weiter: @escaping () -> Void) -> some View {
        modifier(BalancebarWechsel(aktiv: aktiv, weiter: weiter))
    }

    /// Klick auf den Kontostand: der Ripple, sonst nichts. Der Ripple-Modifier bringt
    /// einen eigenen Klick für die ganze Karte mit; den verdeckt `balancebarWechsel`.
    func rippleBeiKlick() -> some View { modifier(RippleBeiKlick()) }

    @ViewBuilder
    fileprivate func klick(doppelt: (() -> Void)?, einfach: @escaping (CGPoint) -> Void) -> some View {
        let tipp = SpatialTapGesture(coordinateSpace: .named(RippleEffect.raum)).onEnded { einfach($0.location) }
        if let doppelt {
            gesture(TapGesture(count: 2).onEnded(doppelt).exclusively(before: tipp))
        } else {
            gesture(tipp)
        }
    }
}

private struct BalancebarWechsel: ViewModifier {
    let aktiv: Bool
    let weiter: () -> Void
    @Environment(\.balancebarDoppelklick) private var doppelklick

    func body(content: Content) -> some View {
        if aktiv {
            content
                .contentShape(Rectangle())
                .klick(doppelt: doppelklick) { _ in weiter() }
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: Text(L10n.t("Nächste Ansicht", "Next view")), weiter)
        } else {
            content
        }
    }
}

private struct RippleBeiKlick: ViewModifier {
    @Environment(\.rippleAusloeser) private var ausloeser
    @Environment(\.balancebarDoppelklick) private var doppelklick

    func body(content: Content) -> some View {
        if let ausloeser {
            content.contentShape(Rectangle()).klick(doppelt: doppelklick) { ausloeser($0) }
        } else {
            content
        }
    }
}

// MARK: - Formate

enum BalancebarFormat {
    private static let euro: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f
    }()
    private static let euroCent: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f
    }()

    /// „400" ohne Vorzeichen und Währung, für Summen, die schon sagen, wohin das Geld geht.
    static func betrag(_ wert: Double) -> String {
        euro.string(from: NSNumber(value: abs(wert))) ?? "\(Int(abs(wert)))"
    }

    /// „+660", „−650" (echtes Minuszeichen), ohne Währung.
    static func vorzeichen(_ betrag: Double, cent: Bool = false) -> String {
        let f = cent ? euroCent : euro
        let zahl = f.string(from: NSNumber(value: abs(betrag))) ?? "\(Int(abs(betrag)))"
        if (cent ? abs(betrag) < 0.005 : abs(betrag) < 0.5) { return zahl }
        return (betrag < 0 ? "\u{2212}" : "+") + zahl
    }

    static func monatKurz(_ monat: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: AppLanguage.resolved() == .de ? "de_DE" : "en_US")
        f.setLocalizedDateFormatFromTemplate("MMM")
        return f.string(from: monat).replacingOccurrences(of: ".", with: "")
    }

    static func tagMonat(_ datum: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "dd.MM."
        return f.string(from: datum)
    }
}

// MARK: - Ansicht 2: Einnahmen vs. Ausgaben

struct EinAusZone: View {
    /// `nil`: noch nicht gerechnet, die Zone bleibt leer.
    let monate: [EinAusMonat]?
    let groesse: BalancebarGroesse
    var alleKonten: Bool = false

    private var kompakt: Bool { groesse.kompakt }
    private var sekundaer: Color { Color(NSColor.secondaryLabelColor) }

    private var titel: String {
        if kompakt { return L10n.t("Ein / Aus", "In / Out") }
        return alleKonten
            ? L10n.t("Einnahmen vs. Ausgaben · alle Konten, ohne Umbuchungen",
                     "Income vs. spending · all accounts, without transfers")
            : L10n.t("Einnahmen vs. Ausgaben", "Income vs. spending")
    }

    /// Saldo des letzten **abgeschlossenen** Monats; der laufende sagt noch nichts.
    private var abgeschlossen: EinAusMonat? { monate?.last(where: { !$0.laufend }) }

    /// Platz für die Balken: Zone minus Titel, Monatskürzel und (groß) Saldozeile.
    private var balkenHoehe: CGFloat { groesse.zoneHoehe - (kompakt ? 34 : 50) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(titel)
                    .font(.system(size: kompakt ? 10 : 12, weight: .semibold))
                    .foregroundColor(sekundaer)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let m = abgeschlossen {
                    Text("\(BalancebarFormat.monatKurz(m.monat)). \(BalancebarFormat.vorzeichen(m.saldo))\(kompakt ? "" : " €")")
                        .font(.system(size: kompakt ? 10 : 12, weight: .semibold))
                        .foregroundColor(m.saldo >= 0 ? .incomeGreen : .expenseRed)
                        .lineLimit(1)
                }
            }
            if let monate, !monate.isEmpty {
                balken(monate)
            } else if monate != nil {
                Text(L10n.t("Noch keine Umsätze", "No transactions yet"))
                    .font(.system(size: 11))
                    .foregroundColor(sekundaer)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    private func balken(_ monate: [EinAusMonat]) -> some View {
        let hoechster = max(monate.map { max($0.einnahmen, $0.ausgaben) }.max() ?? 0, 1)
        let breite: CGFloat = kompakt ? 8 : 12
        return VStack(spacing: 2) {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(monate, id: \.monat) { m in
                    VStack(spacing: 2) {
                        if !kompakt {
                            Text(m.laufend ? L10n.t("läuft", "running") : BalancebarFormat.vorzeichen(m.saldo))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(m.laufend ? sekundaer : (m.saldo >= 0 ? .incomeGreen : .expenseRed))
                                .lineLimit(1)
                                .frame(height: 12)
                        }
                        HStack(alignment: .bottom, spacing: 2) {
                            balken(m.einnahmen, von: hoechster, breite: breite, farbe: .incomeGreen)
                            balken(m.ausgaben, von: hoechster, breite: breite,
                                   farbe: Color.expenseRed.opacity(m.laufend ? 0.4 : 1))
                        }
                        .frame(height: balkenHoehe, alignment: .bottom)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(vorlesetext(m)))
                }
            }
            Rectangle().fill(sekundaer.opacity(0.25)).frame(height: 1)
            HStack(spacing: 0) {
                ForEach(monate, id: \.monat) { m in
                    Text(BalancebarFormat.monatKurz(m.monat))
                        .font(.system(size: kompakt ? 9 : 10, weight: m.laufend ? .bold : .regular))
                        .foregroundColor(m.laufend ? Color(NSColor.labelColor) : sekundaer)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func balken(_ wert: Double, von hoechster: Double, breite: CGFloat, farbe: Color) -> some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(farbe)
            .frame(width: breite, height: max(1, balkenHoehe * CGFloat(wert / hoechster)))
    }

    private func vorlesetext(_ m: EinAusMonat) -> String {
        let ein = BalancebarFormat.vorzeichen(m.einnahmen)
        let aus = BalancebarFormat.vorzeichen(m.ausgaben)
        return L10n.t("\(BalancebarFormat.monatKurz(m.monat)): Einnahmen \(ein) Euro, Ausgaben \(aus) Euro",
                      "\(BalancebarFormat.monatKurz(m.monat)): income \(ein) euros, spending \(aus) euros")
    }
}

// MARK: - Ansicht 3: Bis zum Gehalt

struct BisGehaltZone: View {
    let daten: BisGehalt?
    let groesse: BalancebarGroesse
    var heute: Date = Date()

    private var kompakt: Bool { groesse.kompakt }
    private var sekundaer: Color { Color(NSColor.secondaryLabelColor) }
    private var primaer: Color { Color(NSColor.labelColor) }
    /// Das Geld ist fällig und noch nicht da (`Faelligkeit.gehalt`).
    private var wartet: Bool {
        daten.map { $0.gehaltErkannt && $0.gehaltAm <= Calendar.current.startOfDay(for: heute) } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Titel und Summe direkt hintereinander: Mit der Summe am rechten Rand las
            // man sie nicht als zusammengehörig (22.11.2026).
            (Text(titelLinks).foregroundColor(sekundaer)
             + Text(titelRechts.map { " · \($0)" } ?? "").foregroundColor(primaer))
                .font(.system(size: kompakt ? 10 : 12, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let daten, daten.gehaltErkannt {
                GeometryReader { geo in zeitleiste(daten, breite: geo.size.width, hoehe: geo.size.height) }
            } else if daten != nil {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("Kein regelmäßiger Geldeingang erkannt", "No regular income detected"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(primaer)
                    Text(L10n.t("„Gehaltseingang“ in den Kontoeinstellungen eintragen", "Set the income day in the account settings"))
                        .font(.system(size: 10))
                        .foregroundColor(sekundaer)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    var titelLinks: String {
        // „Geldeingang" statt „Gehalt": Nicht alle bekommen Gehalt, aber fast alle
        // regelmäßig Geld (Rente, Unterhalt, Honorar). Entscheidung vom 22.11.2026.
        guard let daten else { return L10n.t("Bis Geldeingang", "Until income") }
        if wartet {
            return kompakt ? L10n.t("Eingang fehlt noch", "Income not in yet") : L10n.t("Geldeingang noch nicht da", "Income not in yet")
        }
        if kompakt {
            // „Bis Geldeingang · −400 €" las sich wie der spätere Kontostand. Gemeint ist die
            // Summe, die bis dahin noch abgeht (UX-Audit 30.11.2026).
            guard daten.gehaltErkannt, daten.summe >= 0.5 else { return L10n.t("Bis Geldeingang", "Until income") }
            return L10n.t("Bis \(BalancebarFormat.tagMonat(daten.gehaltAm)) offen",
                          "Due by \(BalancebarFormat.tagMonat(daten.gehaltAm))")
        }
        return L10n.t("Bis zum Geldeingang am \(BalancebarFormat.tagMonat(daten.gehaltAm))",
                      "Until next income on \(BalancebarFormat.tagMonat(daten.gehaltAm))")
    }

    var titelRechts: String? {
        guard let daten, daten.gehaltErkannt else { return nil }
        if daten.summe < 0.5 {
            return daten.punkte.isEmpty ? L10n.t("Alles gebucht", "All paid") : L10n.t("Fixkosten gebucht", "Fixed costs paid")
        }
        // Neben „Eingang fehlt noch" läse sich die nackte Summe wie das fehlende Gehalt.
        if kompakt { return "\(BalancebarFormat.betrag(daten.summe)) €" + (wartet ? L10n.t(" offen", " due") : "") }
        let n = daten.anzahlKosten
        let wort = n == 1 ? L10n.t("Abbuchung", "payment") : L10n.t("Abbuchungen", "payments")
        return "\(n) \(wort) · \(BalancebarFormat.vorzeichen(-daten.summe, cent: true)) €"
    }

    private func x(_ datum: Date, breite: CGFloat, daten: BisGehalt) -> CGFloat {
        let start = Calendar.current.startOfDay(for: heute)
        let spanne = max(daten.gehaltAm.timeIntervalSince(start), 1)
        let anteil = min(max(datum.timeIntervalSince(start) / spanne, 0), 1)
        return 5 + CGFloat(anteil) * (breite - 10)
    }

    private func text(_ p: BisGehaltPunkt) -> String {
        kompakt ? BalancebarFormat.vorzeichen(-p.betrag) : "\(p.name) \(BalancebarFormat.vorzeichen(-p.betrag))"
    }

    @ViewBuilder
    private func zeitleiste(_ daten: BisGehalt, breite w: CGFloat, hoehe h: CGFloat) -> some View {
        let linie = kompakt ? h * 0.38 : h * 0.42
        let gehaltText = daten.gehalt.map { L10n.t("Eingang \(BalancebarFormat.vorzeichen($0))",
                                                   "Income \(BalancebarFormat.vorzeichen($0))") }
            ?? L10n.t("Eingang", "Income")
        let heuteText = L10n.t("heute", "today")
        let tagText = BalancebarFormat.tagMonat(daten.gehaltAm)
        let datumText = wartet ? L10n.t("fällig \(tagText)", "due \(tagText)") : tagText
        let schrift: CGFloat = kompakt ? 9 : 10
        let groesster = daten.punkte.filter { !$0.sparen }.max(by: { $0.betrag < $1.betrag })
        let kandidaten = daten.punkte.enumerated()
            .filter { kompakt ? $0.element == groesster : $0.element.betrag >= 100 }
            .map { BisGehaltBeschriftung.Kandidat(index: $0.offset, x: x($0.element.datum, breite: w, daten: daten),
                                                  breite: BisGehaltBeschriftung.textBreite(text($0.element), schrift: schrift),
                                                  betrag: $0.element.betrag) }
        let gesetzt = BisGehaltBeschriftung.setze(
            kandidaten, breite: w,
            belegtOben: kompakt ? [] : [w - BisGehaltBeschriftung.textBreite(gehaltText, schrift: 10) ... w],
            belegtUnten: [0 ... BisGehaltBeschriftung.textBreite(heuteText, schrift: 9, fett: true),
                          w - BisGehaltBeschriftung.textBreite(datumText, schrift: 9, fett: false) ... w])
        ZStack {
            Rectangle().fill(sekundaer.opacity(0.3))
                .frame(width: max(w - 10, 0), height: 1.5)
                .position(x: w / 2, y: linie)
            // „Heute" als senkrechter Strich, nicht als Punkt: Punkte sind Abbuchungen.
            Capsule().fill(primaer).frame(width: 2.5, height: 16).position(x: 2, y: linie)
            Circle().fill(Color.incomeGreen).frame(width: 10, height: 10).position(x: w - 5, y: linie)
            ForEach(Array(daten.punkte.enumerated()), id: \.offset) { _, p in
                let d: CGFloat = p.betrag >= 100 ? 10 : 6
                Circle()
                    .fill(p.sparen ? sekundaer : Color.expenseRed)
                    .frame(width: d, height: d)
                    .position(x: x(p.datum, breite: w, daten: daten), y: linie)
            }
            ForEach(gesetzt, id: \.index) { b in
                let p = daten.punkte[b.index]
                Text(text(p))
                    .font(.system(size: schrift, weight: .semibold))
                    .foregroundColor(p.sparen ? sekundaer : primaer)
                    .lineLimit(1)
                    .fixedSize()
                    .position(x: b.mitte, y: b.oben ? linie - 12 : linie + 12)
            }
            // „heute" links unten, Datum rechts unten, Gehalt (groß) rechts oben.
            Text(heuteText)
                .font(.system(size: 9, weight: .semibold)).foregroundColor(primaer)
                .frame(width: 60, alignment: .leading)
                .position(x: 30, y: linie + 12)
            Text(datumText)
                .font(.system(size: 9)).foregroundColor(sekundaer)
                .frame(width: 80, alignment: .trailing)
                .position(x: w - 40, y: linie + 12)
            if !kompakt {
                Text(gehaltText)
                    .font(.system(size: 10, weight: .semibold)).foregroundColor(.incomeGreen)
                    .frame(width: 140, alignment: .trailing)
                    .position(x: w - 70, y: linie - 12)
            } else {
                let n = daten.anzahlKosten
                Text(n == 0
                     ? L10n.t("Keine Abbuchungen offen", "Nothing due")
                     : L10n.t("\(n) Abbuchung\(n == 1 ? "" : "en") offen",
                              "\(n) payment\(n == 1 ? "" : "s") due"))
                    .font(.system(size: 9)).foregroundColor(sekundaer)
                    .lineLimit(1)
                    .position(x: w / 2, y: linie + 24)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(vorlesetext(daten)))
    }

    func vorlesetext(_ daten: BisGehalt) -> String {
        let posten = daten.punkte.map { "\($0.name) \(BalancebarFormat.vorzeichen($0.betrag)) Euro am \(BalancebarFormat.tagMonat($0.datum))" }
        let bis = wartet ? titelLinks + ": "
            : L10n.t("Bis zum Gehalt am \(BalancebarFormat.tagMonat(daten.gehaltAm)): ",
                     "Until payday on \(BalancebarFormat.tagMonat(daten.gehaltAm)): ")
        return bis + (posten.isEmpty ? L10n.t("nichts offen", "nothing due") : posten.joined(separator: ", "))
    }
}

// MARK: - Beschriftungen ohne Überlappung

/// Welche Posten auf der Zeitleiste einen Namen bekommen.
///
/// Liegen mehrere Abbuchungen nah beieinander (gemessen am 21.11.2026: zehn zwischen
/// dem 01. und 03.12.), überlappten die Namen. Jetzt gilt: Der größte Betrag zuerst,
/// erst oberhalb der Linie, sonst unterhalb; wo kein Platz mehr ist, bleibt nur der Punkt.
enum BisGehaltBeschriftung {
    struct Kandidat {
        let index: Int
        let x: CGFloat
        let breite: CGFloat
        let betrag: Double
    }
    struct Gesetzt: Equatable {
        let index: Int
        let mitte: CGFloat
        let oben: Bool
    }

    static func setze(_ kandidaten: [Kandidat], breite w: CGFloat,
                      belegtOben: [ClosedRange<CGFloat>], belegtUnten: [ClosedRange<CGFloat>],
                      abstand: CGFloat = 6) -> [Gesetzt] {
        var oben = belegtOben, unten = belegtUnten
        var ergebnis: [Gesetzt] = []
        for k in kandidaten.sorted(by: { $0.betrag > $1.betrag }) {
            guard k.breite <= w else { continue }
            let mitte = min(max(k.x, k.breite / 2), w - k.breite / 2)
            let bereich = (mitte - k.breite / 2 - abstand) ... (mitte + k.breite / 2 + abstand)
            if !oben.contains(where: { $0.overlaps(bereich) }) {
                oben.append(bereich)
                ergebnis.append(Gesetzt(index: k.index, mitte: mitte, oben: true))
            } else if !unten.contains(where: { $0.overlaps(bereich) }) {
                unten.append(bereich)
                ergebnis.append(Gesetzt(index: k.index, mitte: mitte, oben: false))
            }
        }
        return ergebnis
    }

    static func textBreite(_ s: String, schrift: CGFloat, fett: Bool = true) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: schrift, weight: fett ? .semibold : .regular)
        ]).width)
    }
}

