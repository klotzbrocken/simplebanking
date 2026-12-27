import AppKit
import SwiftUI
import Combine
import Foundation

// MARK: - Aufrunden („glatt“)
//
// Eine Regel: Die App zeigt nie mehr Geld an, als da ist. Jeder Kontostand wird auf den
// Schritt des Kontos abgerundet (Standard 5 €), Buchungen stehen in ganzen Euro da.
// Gespart wird nur über den Kontostand: Übertrag = Saldo − glatter Saldo. Es gibt keinen
// Startpunkt und kein Kassenbuch, der Übertrag ist der Zustand jetzt.
// Konzept: docs/konzepte/aufrunden-glatt.md

enum Glatt {

    static let schrittOptionen: [(label: String, cents: Int)] = [
        ("1 €", 100), ("2 €", 200), ("5 €", 500), ("10 €", 1000)
    ]
    static let standardSchritt = 500
    /// Eine Freigabe für ein paar Cent lohnt nicht.
    static let mindestUebertragCents = 100
    /// So lange gilt ein gesendeter Übertrag als unterwegs, falls die Buchung nie erscheint.
    static let unterwegsHoechstens: TimeInterval = 5 * 86_400

    // MARK: Rechnen

    static func cents(_ betrag: Double) -> Int { Int((betrag * 100).rounded()) }

    /// Auf den Schritt **ab**gerundet, auch im Minus: −123,40 wird −125.
    static func saldo(_ betrag: Double, schrittCents: Int) -> Double {
        guard schrittCents > 0 else { return betrag }
        let c = cents(betrag)
        let rest = ((c % schrittCents) + schrittCents) % schrittCents
        return Double(c - rest) / 100
    }

    /// Was über dem glatten Saldo liegt. Im Minus gibt es nichts zu sparen.
    static func uebertragCents(_ betrag: Double, schrittCents: Int) -> Int {
        guard betrag > 0, schrittCents > 0 else { return 0 }
        return cents(betrag) - cents(saldo(betrag, schrittCents: schrittCents))
    }

    /// Buchungen und Summen: ganze Euro, kaufmännisch. Hier wird nicht gespart, also
    /// keine Richtung; immer aufwärts verschöbe jede Summe.
    static func buchung(_ betrag: Double) -> Double {
        (betrag).rounded(.toNearestOrAwayFromZero)
    }

    // MARK: Übertrag anbieten

    enum Sperre: Equatable {
        case keinSparkonto, allesGlatt, unterwegs, imMinus, knappBisGehalt, zuKlein

        var text: String {
            switch self {
            case .keinSparkonto: L10n.t("Sparkonto festlegen …", "Set savings account …")
            case .allesGlatt: L10n.t("Alles glatt", "All even")
            case .unterwegs: L10n.t("Übertrag unterwegs", "Transfer on its way")
            case .imMinus: L10n.t("Konto im Minus", "Account overdrawn")
            case .knappBisGehalt: L10n.t("Bis zum Gehalt nichts frei", "Nothing free until payday")
            case .zuKlein: L10n.t("Unter 1 €", "Below €1")
            }
        }
    }

    enum Angebot: Equatable {
        case senden(cents: Int)
        case gesperrt(Sperre)
    }

    /// Ob und wie viel aufs Sparkonto geht. `saldo` ist der wirksame Saldo, ein
    /// unterwegs befindlicher Übertrag ist darin schon abgezogen.
    static func angebot(saldo: Double?, schrittCents: Int, sparIban: String?,
                        verfuegbar: Double? = nil, bisGehalt: Double? = nil,
                        unterwegs: Bool = false) -> Angebot {
        guard let iban = sparIban, !iban.isEmpty,
              (try? TransferRequest.validateIban(iban)) != nil else { return .gesperrt(.keinSparkonto) }
        if unterwegs { return .gesperrt(.unterwegs) }
        guard let saldo, saldo > 0 else { return .gesperrt(.imMinus) }
        if let bisGehalt, bisGehalt < 0 { return .gesperrt(.knappBisGehalt) }
        let c = uebertragCents(saldo, schrittCents: schrittCents)
        if c == 0 { return .gesperrt(.allesGlatt) }
        if let verfuegbar, cents(verfuegbar) - c < 0 { return .gesperrt(.imMinus) }
        if c < mindestUebertragCents { return .gesperrt(.zuKlein) }
        return .senden(cents: c)
    }

    // MARK: Zahltag glätten (Stufe 2)

    /// Am Zahltag einmal auf 50 € glätten: Eine Freigabe im Monat bringt mehr als viele kleine.
    static let zahltagRasterCents = 5_000
    /// So lange nach dem Gehaltseingang gilt „Zahltag" (die Buchung kommt oft erst am Folgetag).
    static let zahltagTage = 2

    struct Zahltag: Equatable {
        /// Saldo danach, glatt auf 50 €.
        let ziel: Double
        let cents: Int
        /// Tag des Gehaltseingangs (yyyy-MM-dd), damit pro Gehalt nur einmal geglättet wird.
        let eingang: String
    }

    /// Angebot „Auf 4.100 € glätten" oder `nil`. Dieselben Schutzregeln wie der Übertrag,
    /// und „bis zum Gehalt" muss danach noch reichen.
    static func zahltag(saldo: Double?, schrittCents: Int, verfuegbar: Double?, bisGehalt: Double?,
                        gehaltEingang: Date?, schonGeglaettet: String?, heute: Date = Date(),
                        kalender: Calendar = .current) -> Zahltag? {
        guard let saldo, saldo > 0, let eingang = gehaltEingang else { return nil }
        let tage = kalender.dateComponents([.day], from: kalender.startOfDay(for: eingang),
                                           to: kalender.startOfDay(for: heute)).day ?? -1
        let tagText = tag(eingang)
        guard (0...zahltagTage).contains(tage), schonGeglaettet != tagText else { return nil }
        let c = uebertragCents(saldo, schrittCents: zahltagRasterCents)
        // Bringt es nicht mehr als der normale Übertrag, reicht der.
        guard c >= mindestUebertragCents, c > uebertragCents(saldo, schrittCents: schrittCents) else { return nil }
        if let verfuegbar, cents(verfuegbar) - c < 0 { return nil }
        if let bisGehalt, cents(bisGehalt) - c < 0 { return nil }
        return Zahltag(ziel: Self.saldo(saldo, schrittCents: zahltagRasterCents), cents: c, eingang: tagText)
    }

    private static func zahltagSchluessel(_ slotId: String) -> String { "simplebanking.glatt.zahltag.\(slotId)" }

    static func geglaettet(slotId: String, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: zahltagSchluessel(slotId))
    }

    static func merkeGeglaettet(_ eingang: String, slotId: String, defaults: UserDefaults = .standard) {
        defaults.set(eingang, forKey: zahltagSchluessel(slotId))
    }

    // MARK: Unterwegs (Doppelsperre)

    /// Ein gesendeter Übertrag, dessen Buchung noch nicht gebucht in der Liste steht.
    /// Solange zählt er als abgezogen: Anzeige und Angebot rechnen mit ihm.
    struct Unterwegs: Codable, Equatable {
        let cents: Int
        let iban: String
        let zeit: Date
    }

    static func istErledigt(_ u: Unterwegs, buchungen: [TransactionsResponse.Transaction],
                            jetzt: Date = Date()) -> Bool {
        if jetzt.timeIntervalSince(u.zeit) > unterwegsHoechstens { return true }
        let ab = tag(u.zeit)
        let ziel = TransferRequest.normalizeIban(u.iban)
        return buchungen.contains { tx in
            guard tx.status == "booked", let datum = tx.bookingDate, datum >= ab,
                  let iban = tx.creditor?.iban, TransferRequest.normalizeIban(iban) == ziel else { return false }
            return cents(tx.parsedAmount) == -u.cents
        }
    }

    private static func schluessel(_ slotId: String) -> String { "simplebanking.glatt.unterwegs.\(slotId)" }

    static func unterwegs(slotId: String, defaults: UserDefaults = .standard) -> Unterwegs? {
        guard let data = defaults.data(forKey: schluessel(slotId)) else { return nil }
        return try? JSONDecoder().decode(Unterwegs.self, from: data)
    }

    static func merke(_ u: Unterwegs?, slotId: String, defaults: UserDefaults = .standard) {
        if let u, let data = try? JSONEncoder().encode(u) {
            defaults.set(data, forKey: schluessel(slotId))
        } else {
            defaults.removeObject(forKey: schluessel(slotId))
        }
    }

    // MARK: Je Konto

    /// Schritt des Kontos, `nil` wenn Aufrunden dort aus ist oder nicht passt
    /// (Belegkonten, PayPal, Fremdwährung).
    static func schritt(slot: BankSlot?) -> Int? {
        guard let slot, !slot.isReceiptSlot, !slot.isPayPal,
              (slot.currency ?? "EUR").uppercased() == "EUR" else { return nil }
        let s = BankSlotSettingsStore.load(slotId: slot.id)
        guard s.roundupEnabled, s.glattSchrittCents > 0 else { return nil }
        return s.glattSchrittCents
    }

    @MainActor static func schritt(slotId: String) -> Int? {
        schritt(slot: MultibankingStore.shared.slots.first { $0.id == slotId })
    }

    /// Angebot für das Senden-Menü des aktiven Kontos, `nil` wenn Aufrunden dort aus ist.
    /// Räumt nebenbei einen erledigten Übertrag ab.
    @MainActor
    static func angebot(slot: BankSlot?, saldo: Double?, buchungen: [TransactionsResponse.Transaction],
                        nochOffen: Double?) -> Angebot? {
        guard let slot, let s = schritt(slot: slot) else { return nil }
        var u = unterwegs(slotId: slot.id)
        if let x = u, istErledigt(x, buchungen: buchungen) { merke(nil, slotId: slot.id); u = nil }
        let wirksam = saldo.map { $0 - Double(u?.cents ?? 0) / 100 }
        let verfuegbar = wirksam.map {
            AvailableBalance.compute(adjustedBooked: $0, pendingTx: buchungen, enthalten: AvailableBalance.enthalten(buchungen, slotId: slot.id))
        }
        let cfg = BankSlotSettingsStore.load(slotId: slot.id)
        let bisGehalt: Double? = { guard let w = wirksam, let n = nochOffen else { return nil }; return w - n - Double(cfg.pufferCent) / 100 }()
        return angebot(saldo: wirksam, schrittCents: s,
                       sparIban: cfg.savingsAccountIban,
                       verfuegbar: verfuegbar, bisGehalt: bisGehalt, unterwegs: u != nil)
    }

    /// Zahltag-Angebot des aktiven Kontos. Ruht, solange ein Übertrag unterwegs ist.
    @MainActor
    static func zahltag(slot: BankSlot?, saldo: Double?, buchungen: [TransactionsResponse.Transaction],
                        nochOffen: Double?, heute: Date = Date()) -> Zahltag? {
        guard let slot, let s = schritt(slot: slot), unterwegs(slotId: slot.id) == nil else { return nil }
        let cfg = BankSlotSettingsStore.load(slotId: slot.id)
        guard let iban = cfg.savingsAccountIban, (try? TransferRequest.validateIban(iban)) != nil else { return nil }
        let verfuegbar = saldo.map {
            AvailableBalance.compute(adjustedBooked: $0, pendingTx: buchungen, enthalten: AvailableBalance.enthalten(buchungen, slotId: slot.id))
        }
        let bisGehalt: Double? = { guard let w = saldo, let n = nochOffen else { return nil }; return w - n - Double(cfg.pufferCent) / 100 }()
        return zahltag(saldo: saldo, schrittCents: s, verfuegbar: verfuegbar, bisGehalt: bisGehalt,
                       gehaltEingang: AppDelegate.mostRecentSalaryArrival(in: buchungen, today: heute),
                       schonGeglaettet: geglaettet(slotId: slot.id), heute: heute)
    }

    /// Saldo eines Kontos für Menüleiste, Summen und Widget.
    @MainActor static func anzeigeSaldo(_ betrag: Double, slotId: String) -> Double {
        guard let s = schritt(slotId: slotId) else { return betrag }
        let offen = unterwegs(slotId: slotId).map { Double($0.cents) / 100 } ?? 0
        return saldo(betrag - offen, schrittCents: s)
    }

    /// Kontostand, wie die App ihn zeigt. `nil`, wenn nie einer geholt wurde.
    @MainActor static func anzeigeSaldo(_ konto: BankSlot) -> Double? {
        (UserDefaults.standard.object(forKey: "simplebanking.cachedBalance.\(konto.id)") as? Double)
            .map { anzeigeSaldo($0, slotId: konto.id) }
    }

    /// Alle Konten zusammen, je Währung: eine Rechnung für Menüleiste, Flyout, Umsatzliste und Seitenleiste.
    /// Belegkonten (REWE, dm, Amazon) fehlen, in ihrem Saldo-Speicher steht der letzte Einkauf.
    @MainActor static func summe(_ konten: [BankSlot], saldo: (BankSlot) -> Double? = { Glatt.anzeigeSaldo($0) }) -> [String: Double] {
        konten.filter { !$0.isReceiptSlot }.reduce(into: [:]) { summe, konto in
            if let betrag = saldo(konto) { summe[konto.currency ?? "EUR", default: 0] += betrag }
        }
    }

    /// Gesparte Summe aus der Umsatzhistorie: Überweisungen ans Sparkonto mit „Aufrunden“
    /// im Zweck. Die Bank ist das Kassenbuch.
    static func gespart(buchungen: [TransactionsResponse.Transaction], sparIban: String)
        -> (cents: Int, seit: String?) {
        let ziel = TransferRequest.normalizeIban(sparIban)
        guard !ziel.isEmpty else { return (0, nil) }
        var summe = 0
        var erste: String?
        for tx in buchungen where tx.status == "booked" {
            guard let iban = tx.creditor?.iban, TransferRequest.normalizeIban(iban) == ziel,
                  (tx.remittanceInformation ?? []).joined(separator: " ")
                    .localizedCaseInsensitiveContains("Aufrunden") else { continue }
            let c = -cents(tx.parsedAmount)
            guard c > 0 else { continue }
            summe += c
            if let d = tx.bookingDate, erste.map({ d < $0 }) ?? true { erste = d }
        }
        return (summe, erste)
    }

    /// Gleiche Bankleitzahl: deutsche IBAN, Stellen 5 bis 12.
    static func gleicheBank(_ a: String?, _ b: String?) -> Bool {
        let x = TransferRequest.normalizeIban(a ?? ""), y = TransferRequest.normalizeIban(b ?? "")
        guard x.hasPrefix("DE"), y.hasPrefix("DE"), x.count == 22, y.count == 22 else { return false }
        return x.dropFirst(4).prefix(8) == y.dropFirst(4).prefix(8)
    }

    // MARK: Text

    private static let ganzzahl: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        f.minimumFractionDigits = 0
        f.roundingMode = .halfUp
        return f
    }()

    /// „3.880 €“, „-125 €“.
    static func text(_ betrag: Double) -> String {
        let zahl = ganzzahl.string(from: NSNumber(value: abs(betrag))) ?? "0"
        return (betrag < 0 ? "-" : "") + zahl + " €"
    }

    /// Aus Cent. Das Zeichen rutscht nie allein in die nächste Zeile.
    static func euro(_ cent: Int) -> String { text(Double(cent) / 100).replacingOccurrences(of: " ", with: "\u{A0}") }

    static func euroCent(_ cents: Int) -> String {
        String(format: "%.2f €", Double(cents) / 100).replacingOccurrences(of: ".", with: ",")
    }

    static func tag(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}

// MARK: - Zustand für die Ansichten

/// Ob das aktive Konto glatt angezeigt wird, und ob gerade ⌥ gehalten wird (dann exakt).
@MainActor
final class GlattAnsicht: ObservableObject {

    static let shared = GlattAnsicht()

    /// Schritt des aktiven Kontos, `nil` = aus.
    private(set) var schrittCents: Int?
    @Published private(set) var exakt = false

    /// Glatt zeichnen? Aus, solange ⌥ gehalten wird.
    var aktiv: Bool { schrittCents != nil && !exakt }

    private var abos: Set<AnyCancellable> = []
    private var monitor: Any?

    private init() {
        NotificationCenter.default.publisher(for: .slotSettingsChanged)
            .sink { [weak self] _ in self?.aktualisieren() }
            .store(in: &abos)
        MultibankingStore.shared.$activeIndex
            .sink { [weak self] _ in DispatchQueue.main.async { self?.aktualisieren() } }
            .store(in: &abos)
        // Nur lokal: Ein globaler Monitor für Tasten braucht die Bedienungshilfen-Freigabe.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let gehalten = e.modifierFlags.contains(.option)
            if self?.exakt != gehalten { self?.exakt = gehalten }
            return e
        }
        aktualisieren()
    }

    /// Auch nach einem Übertrag: Die Ansichten lesen „unterwegs" beim Zeichnen.
    func aktualisieren() {
        objectWillChange.send()
        schrittCents = Glatt.schritt(slot: MultibankingStore.shared.activeSlot)
    }

    /// Saldo des aktiven Kontos zum Zeichnen.
    func saldo(_ betrag: Double?) -> Double? {
        guard let betrag, aktiv, let s = schrittCents,
              let id = MultibankingStore.shared.activeSlot?.id else { return betrag }
        let offen = Glatt.unterwegs(slotId: id).map { Double($0.cents) / 100 } ?? 0
        return Glatt.saldo(betrag - offen, schrittCents: s)
    }

    /// Saldotext oder `original`, wenn aus.
    func saldoText(_ betrag: Double?, original: String) -> String {
        guard aktiv, let wert = saldo(betrag) else { return original }
        return Glatt.text(wert)
    }
}

// MARK: - Symbol neben dem Saldo

/// Zeigt, dass Aufrunden an ist. Klick: exakter Saldo, Übertrag, Ausschalten.
struct GlattSymbol: View {
    /// Exakter Saldo des aktiven Kontos.
    let saldo: Double?
    var farbe: Color = .secondary

    @ObservedObject private var glatt = GlattAnsicht.shared
    @State private var offen = false

    var body: some View {
        if let schritt = glatt.schrittCents {
            Button { offen.toggle() } label: {
                // Leise: ein Strich mit Pfeil darauf, „auf glatt abgerundet". Der Saldo
                // ist die Hauptsache, das Zeichen nur der Hinweis auf den Modus.
                Image(systemName: ThemeChrome.symbol(for: .savings))
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(farbe)
                    .opacity(glatt.exakt ? 0.3 : 0.7)
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("Aufrunden ist an. ⌥ gedrückt halten zeigt alles exakt.",
                         "Round-up is on. Hold ⌥ to see exact amounts."))
            .beschriftet(L10n.t("Aufrunden an, abgerundet auf \(schritt / 100) €",
                                "Round-up on, rounded down to €\(schritt / 100)"))
            .popover(isPresented: $offen, arrowEdge: .bottom) { inhalt(schritt) }
        }
    }

    private func inhalt(_ schritt: Int) -> some View {
        let uebertrag = saldo.map { Glatt.uebertragCents($0, schrittCents: schritt) } ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("Aufrunden ist an. Der Kontostand ist auf \(schritt / 100) € abgerundet.",
                        "Round-up is on. The balance is rounded down to €\(schritt / 100)."))
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            if let saldo {
                zeile(L10n.t("Exakt", "Exact"), Glatt.euroCent(Glatt.cents(saldo)))
                zeile(L10n.t("Übertrag", "Transfer"), Glatt.euroCent(uebertrag))
            }
            Button(L10n.t("Ausschalten", "Turn off")) {
                offen = false
                guard let id = MultibankingStore.shared.activeSlot?.id else { return }
                var s = BankSlotSettingsStore.load(slotId: id)
                s.roundupEnabled = false
                BankSlotSettingsStore.save(s, slotId: id)
                NotificationCenter.default.post(name: .slotSettingsChanged, object: nil)
            }
        }
        .padding(12)
        .frame(width: 240, alignment: .leading)
    }

    private func zeile(_ titel: String, _ wert: String) -> some View {
        HStack {
            Text(titel).foregroundColor(.secondary)
            Spacer()
            Text(wert).monospacedDigit()
        }
        .font(.system(size: 12))
    }
}

// MARK: - Eintrag im Senden-Menü

/// „Übertrag aufs Sparkonto 1,22 €", oder grau mit dem Grund, warum gerade nicht.
struct GlattMenueEintrag: View {
    let angebot: Glatt.Angebot
    var zahltag: Glatt.Zahltag? = nil
    let senden: () -> Void
    var glaetten: () -> Void = {}
    let sparkonto: () -> Void

    var body: some View {
        eintrag
        if let z = zahltag {
            Button(L10n.t("Auf \(Glatt.text(z.ziel)) glätten  \(Glatt.euroCent(z.cents))",
                          "Even out to \(Glatt.text(z.ziel))  \(Glatt.euroCent(z.cents))"), action: glaetten)
        }
    }

    @ViewBuilder
    private var eintrag: some View {
        switch angebot {
        case .senden(let c):
            Button(L10n.t("Übertrag aufs Sparkonto  \(Glatt.euroCent(c))",
                          "Transfer to savings  \(Glatt.euroCent(c))"), action: senden)
        case .gesperrt(.keinSparkonto):
            Button(Glatt.Sperre.keinSparkonto.text, action: sparkonto)
        case .gesperrt(let grund):
            Button(L10n.t("Übertrag: \(grund.text)", "Transfer: \(grund.text)")) {}
                .disabled(true)
        }
    }
}
