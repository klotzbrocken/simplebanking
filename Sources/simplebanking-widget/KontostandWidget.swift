import AppIntents
import SwiftUI
import WidgetKit
import WidgetDaten

// MARK: - Kontostand-Widget
//
// Liest nur die Datei, die die App in den gemeinsamen Ordner legt (`WidgetDaten`). Kein
// Netz, keine Bank, keine Zugangsdaten. Neu gezeichnet wird, wenn die App einen neuen
// Saldo meldet (`WidgetCenter.reloadAllTimelines`), sonst nie.
//
// Gebaut wird es als Executable mit `-e _NSExtensionMain` (Package.swift). Ohne diesen
// Einstiegspunkt startet es, stürzt aber sofort ab und erscheint nie in der Auswahl.
// Die Kontoauswahl ist ein App Intent; dessen Metadaten erzeugt build-app.sh.

// MARK: - Kontoauswahl

struct KontoWahl: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Konto"
    static let defaultQuery = KontoAbfrage()
    static let alle = KontoWahl(id: "alle", name: "Alle Konten")

    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct KontoAbfrage: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [KontoWahl] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [KontoWahl] {
        [.alle] + (WidgetDaten.lesen()?.konten ?? []).map { KontoWahl(id: $0.id, name: $0.name) }
    }
    func defaultResult() async -> KontoWahl? { .alle }
}

struct KontoEinstellung: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Konto"
    static let description = IntentDescription("Alle Konten zusammen oder ein einzelnes.")
    @Parameter(title: "Konto") var konto: KontoWahl?
}

// MARK: - Zeitleiste

struct Eintrag: TimelineEntry {
    let date: Date
    let daten: WidgetSchnappschuss?
    /// Slot-ID des gewählten Kontos; nil oder unbekannt heißt alle.
    let auswahl: String?
}

private let beispiel = WidgetSchnappschuss(
    konten: [.init(id: "a", name: "Girokonto", saldo: 2480, waehrung: "EUR", farbe: "2254F0", stimmung: .gut),
             .init(id: "b", name: "Tagesgeld", saldo: 8150, waehrung: "EUR", farbe: "1E7B5C", stimmung: .sehrGut)],
    stand: .now)

struct Lieferant: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Eintrag {
        Eintrag(date: .now, daten: beispiel, auswahl: nil)
    }
    func snapshot(for c: KontoEinstellung, in context: Context) async -> Eintrag {
        let d = WidgetDaten.lesen()
        return Eintrag(date: .now, daten: context.isPreview && d == nil ? beispiel : d, auswahl: c.konto?.id)
    }
    func timeline(for c: KontoEinstellung, in context: Context) async -> Timeline<Eintrag> {
        Timeline(entries: [Eintrag(date: .now, daten: WidgetDaten.lesen(), auswahl: c.konto?.id)], policy: .never)
    }
}

// MARK: - Ansicht

private func betrag(_ wert: Double, _ waehrung: String) -> String {
    wert.formatted(.currency(code: waehrung).precision(.fractionLength(0)))
}

private func hex(_ h: String?) -> Color? {
    guard let h, let n = UInt32(h.replacingOccurrences(of: "#", with: ""), radix: 16) else { return nil }
    return Color(red: Double((n >> 16) & 0xFF) / 255, green: Double((n >> 8) & 0xFF) / 255,
                 blue: Double(n & 0xFF) / 255)
}

/// Money-Heat wie im Flyout: Verlauf und Betragsfarbe nach Kontostand.
struct Wasch {
    let oben: Color, unten: Color, betrag: Color

    init?(_ s: WidgetSchnappschuss.Stimmung?, dunkel: Bool) {
        guard let s else { return nil }
        if dunkel, let c = hex(s.tonDunkel) {
            (oben, unten, betrag) = (c.opacity(0.22), c.opacity(0.07), c)
        } else {
            let w = s.waschHell
            (oben, unten, betrag) = (hex(w.oben) ?? .clear, hex(w.unten) ?? .clear, hex(w.betrag) ?? .primary)
        }
    }

    var verlauf: LinearGradient {
        LinearGradient(colors: [oben, unten], startPoint: .topTrailing, endPoint: .bottomLeading)
    }
}

struct KontostandAnsicht: View {
    @Environment(\.widgetFamily) private var familie
    @Environment(\.colorScheme) private var schema
    let eintrag: Eintrag
    /// Nur für Vorschaubilder außerhalb von WidgetKit; dort ist die Umgebung nicht setzbar.
    var groesse: WidgetFamily?

    private var g: WidgetFamily { groesse ?? familie }
    private var einzel: WidgetSchnappschuss.Konto? {
        eintrag.daten?.konten.first { $0.id == eintrag.auswahl }
    }
    private func wasch(_ k: WidgetSchnappschuss.Konto) -> Wasch? { Wasch(k.stimmung, dunkel: schema == .dark) }

    var body: some View {
        if let d = eintrag.daten, !d.konten.isEmpty {
            if let k = einzel { einzeln(k, stand: d.stand) } else { alle(d) }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "eurosign.circle").font(.title2).foregroundStyle(.secondary)
                Text("Kontostand").font(.headline)
                Text("In simplebanking unter Einstellungen → Verhalten einschalten.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Ein Konto: ganze Fläche in seiner Money-Heat. Alle Konten: neutral, die Zeilen färben sich.
    var hintergrund: some View {
        ZStack {
            Rectangle().fill(.background)
            if let k = einzel, let w = wasch(k) { w.verlauf }
        }
    }

    // MARK: Ein Konto

    @ViewBuilder
    private func einzeln(_ k: WidgetSchnappschuss.Konto, stand: Date?) -> some View {
        let w = wasch(k)
        let gross: CGFloat = g == .systemSmall ? 34 : g == .systemMedium ? 46 : 62
        let saldo = Text(betrag(k.saldo, k.waehrung))
            .font(.system(size: gross, weight: .bold, design: .rounded))
            .foregroundStyle(w?.betrag ?? (k.saldo < 0 ? .red : .primary))
            .minimumScaleFactor(0.4).lineLimit(1)
            .privacySensitive()
        let stimmung = Text(k.stimmung?.text ?? "")
            .font(.system(size: g == .systemSmall ? 12 : g == .systemMedium ? 14 : 17, weight: .medium))
            .foregroundStyle(.secondary).lineLimit(1)
        let emoji = Text(k.stimmung?.emoji ?? "")

        switch g {
        case .systemSmall:
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .top) {
                    kopf(k, logo: 22, schrift: 13)
                    Spacer(minLength: 4)
                    emoji.font(.system(size: 24))
                }
                Spacer(minLength: 0)
                saldo
                stimmung
                Spacer(minLength: 0)
                standzeile(stand)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    kopf(k, logo: 24, schrift: 14)
                    Spacer(minLength: 0)
                    saldo
                    stimmung
                    Spacer(minLength: 0)
                    standzeile(stand)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                emoji.font(.system(size: 64))
            }
        default:
            VStack(spacing: 6) {
                HStack { kopf(k, logo: 30, schrift: 16); Spacer() }
                Spacer(minLength: 0)
                emoji.font(.system(size: 96))
                saldo
                stimmung
                Spacer(minLength: 0)
                HStack { standzeile(stand); Spacer() }
            }
        }
    }

    // MARK: Alle Konten

    @ViewBuilder
    private func alle(_ d: WidgetSchnappschuss) -> some View {
        switch g {
        case .systemSmall:
            let zeilen = d.konten.count <= 3 ? 3 : 2
            VStack(alignment: .leading, spacing: 0) {
                titel("Alle Konten")
                summen(d.summen, gross: 28)
                Spacer(minLength: 4)
                VStack(spacing: 3) {
                    ForEach(Array(d.konten.prefix(zeilen).enumerated()), id: \.offset) { _, k in
                        karte(k, logo: 16, schrift: 12, mitName: false).frame(height: 22)
                    }
                    rest(d.konten.count - zeilen, schrift: 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            let zeilen = d.konten.count <= 4 ? 4 : 3
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    titel("Alle Konten")
                    summen(d.summen, gross: 28)
                    Spacer(minLength: 0)
                    standzeile(d.stand)
                }
                .frame(width: 100, alignment: .leading)
                VStack(spacing: 4) {
                    ForEach(Array(d.konten.prefix(zeilen).enumerated()), id: \.offset) { _, k in
                        karte(k, logo: 20, schrift: 12.5, mitName: true).frame(maxHeight: 36)
                    }
                    rest(d.konten.count - zeilen, schrift: 11)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        default:
            let zeilen = d.konten.count <= 6 ? 6 : 5
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    titel("Alle Konten")
                    Spacer()
                    standzeile(d.stand)
                }
                summen(d.summen, gross: 46)
                    .padding(.bottom, 10)
                VStack(spacing: 6) {
                    ForEach(Array(d.konten.prefix(zeilen).enumerated()), id: \.offset) { _, k in
                        karte(k, logo: 32, schrift: 16, mitName: true, mitStimmung: true).frame(maxHeight: 62)
                    }
                    rest(d.konten.count - zeilen, schrift: 12)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Bausteine

    private func titel(_ t: String) -> some View {
        Text(t).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
    }

    private func kopf(_ k: WidgetSchnappschuss.Konto, logo: CGFloat, schrift: CGFloat) -> some View {
        HStack(spacing: 6) {
            logobild(k, seite: logo)
            Text(k.name).font(.system(size: schrift, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    /// Banklogo aus dem gemeinsamen Ordner, sonst der Anfangsbuchstabe auf der Bankfarbe.
    @ViewBuilder
    private func logobild(_ k: WidgetSchnappschuss.Konto, seite: CGFloat) -> some View {
        let form = RoundedRectangle(cornerRadius: seite * 0.24, style: .continuous)
        if let name = k.logo, let url = WidgetDaten.logoURL(name), let bild = NSImage(contentsOf: url) {
            Image(nsImage: bild).resizable().scaledToFit()
                .frame(width: seite, height: seite)
                .clipShape(form)
        } else {
            Text(String(k.name.prefix(1)).uppercased())
                .font(.system(size: seite * 0.55, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: seite, height: seite)
                .background(form.fill(hex(k.farbe) ?? .gray))
        }
    }

    @ViewBuilder
    private func summen(_ summen: [WidgetSchnappschuss.Summe], gross: CGFloat) -> some View {
        ForEach(Array(summen.prefix(2).enumerated()), id: \.offset) { i, s in
            Text(betrag(s.betrag, s.waehrung))
                .font(.system(size: i == 0 ? gross : gross * 0.5, weight: i == 0 ? .bold : .semibold,
                              design: .rounded))
                .foregroundStyle(s.betrag < 0 ? Color.red : Color.primary)
                .minimumScaleFactor(0.4).lineLimit(1)
                .privacySensitive()
        }
    }

    /// Eine Kontozeile als Karte in der Money-Heat des Kontos.
    private func karte(_ k: WidgetSchnappschuss.Konto, logo: CGFloat, schrift: CGFloat, mitName: Bool,
                       mitStimmung: Bool = false) -> some View {
        let w = wasch(k)
        return HStack(spacing: 7) {
            logobild(k, seite: logo)
            if mitName {
                VStack(alignment: .leading, spacing: 0) {
                    Text(k.name).font(.system(size: schrift, weight: .medium)).lineLimit(1)
                    if mitStimmung, let st = k.stimmung {
                        Text(st.text).font(.system(size: schrift * 0.75)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 2)
            Text(betrag(k.saldo, k.waehrung))
                .font(.system(size: schrift, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(w?.betrag ?? (k.saldo < 0 ? .red : .primary))
                .lineLimit(1).minimumScaleFactor(0.7)
                .privacySensitive()
            Text(k.stimmung?.emoji ?? " ").font(.system(size: schrift))
        }
        .padding(.horizontal, mitName ? 8 : 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(w.map { AnyShapeStyle($0.verlauf) } ?? AnyShapeStyle(.fill.tertiary)))
    }

    @ViewBuilder
    private func rest(_ anzahl: Int, schrift: CGFloat) -> some View {
        if anzahl > 0 {
            Text("+\(anzahl) weitere").font(.system(size: schrift)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func standzeile(_ s: Date?) -> some View {
        if let s {
            Text("Stand \(s.formatted(.dateTime.day().month(.twoDigits).hour().minute()))")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

struct KontostandWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetDaten.art, intent: KontoEinstellung.self, provider: Lieferant()) { e in
            let ansicht = KontostandAnsicht(eintrag: e)
            ansicht.containerBackground(for: .widget) { ansicht.hintergrund }
        }
        .configurationDisplayName("Kontostand")
        .description("Alle Konten oder eines, mit Money-Mood. Die Zahlen bleiben auf diesem Mac.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct SimplebankingWidgets: WidgetBundle {
    var body: some Widget { KontostandWidget() }
}
