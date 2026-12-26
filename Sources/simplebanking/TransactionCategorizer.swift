import Foundation

/// Eine Kategorie: eine der 14 eingebauten oder eine selbst angelegte.
///
/// War bis 2.1.0 ein `enum` — und damit vom Nutzer nicht erweiterbar. Jetzt eine
/// Struktur, deren eingebaute Werte dieselben `rawValue`s tragen wie die alten Fälle.
/// Das ist kein Umbau, sondern die Öffnung eines geschlossenen Typs: Die Kategorie ist
/// an **jeder** Speicherstelle längst eine Zeichenkette (Datenbank-Spalte `kategorie`,
/// Override in den UserDefaults, `setCategory` einer Regel), nur im Programm war sie
/// geschlossen. Siehe `Eigenkategorien`.
///
/// Zwei Dinge, die beim Ändern hier zu beachten sind:
/// - `switch` über `.einkommen` funktioniert weiter (Ausdrucksmuster über `Equatable`),
///   braucht aber ein `default` — eine Struktur kennt keine Vollständigkeit. Genau das
///   ist der Preis: Wer eine neue eingebaute Kategorie ergänzt, bekommt **keinen**
///   Compilerfehler an den Stellen, die sie behandeln müssten. Die drei Stellen mit
///   fester Zuordnung sind `icon`, `BTXMosaic.style(for:)` und `categoryEmoji`.
/// - `Codable` ist von Hand geschrieben und kodiert **einen nackten String**, genau wie
///   das `enum` vorher. Eine synthetisierte Fassung schriebe `{"rawValue": …}` — und
///   damit wäre die Kategorie jeder gespeicherten Zuordnungsregel still verloren.
struct TransactionCategory: Hashable, Codable, CaseIterable, Sendable {

    /// Identität **und** Speicherform.
    let rawValue: String

    init(rawValue: String) { self.rawValue = rawValue }

    // MARK: - Die eingebauten

    static let einkommen      = TransactionCategory(rawValue: "Einkommen")
    static let essenAlltag    = TransactionCategory(rawValue: "Essen & Alltag")
    static let abosDigital    = TransactionCategory(rawValue: "Abos & Digital")
    static let shopping       = TransactionCategory(rawValue: "Shopping")
    static let versicherungen = TransactionCategory(rawValue: "Versicherungen")
    static let mobilitaet     = TransactionCategory(rawValue: "Mobilitaet")
    static let wohnenKredit   = TransactionCategory(rawValue: "Wohnen & Kredit")
    static let sonstiges      = TransactionCategory(rawValue: "Sonstiges")
    static let gastronomie    = TransactionCategory(rawValue: "Gastronomie")
    static let sparen         = TransactionCategory(rawValue: "Sparen")
    static let freizeit       = TransactionCategory(rawValue: "Freizeit")
    static let gehalt         = TransactionCategory(rawValue: "Gehalt")
    static let gesundheit     = TransactionCategory(rawValue: "Gesundheit")
    static let umbuchung      = TransactionCategory(rawValue: "Umbuchungen")

    static let eingebaute: [TransactionCategory] = [
        .einkommen, .essenAlltag, .abosDigital, .shopping, .versicherungen,
        .mobilitaet, .wohnenKredit, .sonstiges, .gastronomie, .sparen,
        .freizeit, .gehalt, .gesundheit, .umbuchung
    ]

    /// Eingebaute zuerst, dann die eigenen — das ist die Reihenfolge jedes Auswahlmenüs.
    static var allCases: [TransactionCategory] {
        eingebaute + Eigenkategorien.alle.map { TransactionCategory(rawValue: $0.name) }
    }

    var istEigene: Bool { !Self.eingebaute.contains(self) }

    /// Gibt es diese Kategorie noch?
    ///
    /// Eine gelöschte eigene Kategorie kann in einer Zuordnungsregel oder in einem
    /// Override stehen bleiben. Zugeordnet werden darf sie dann nicht mehr — sonst
    /// zeigte die Umsatzliste eine Kategorie, die in keinem Auswahlmenü vorkommt.
    var istBekannt: Bool {
        !istEigene || Eigenkategorien.alle.contains { $0.name == rawValue }
    }

    /// Der Name ab Werk. Bleibt als Vergleichsform erhalten, auch wenn der Nutzer die
    /// Kategorie umbenennt — sonst fände `from(displayName:)` eine schon gespeicherte
    /// „Mobilität" nicht mehr.
    var werkseitigerName: String {
        self == .mobilitaet ? "Mobilität" : rawValue
    }

    var displayName: String {
        if istEigene { return rawValue }
        return Eigenkategorien.umbenennungen[rawValue] ?? werkseitigerName
    }

    var istUmbenannt: Bool {
        !istEigene && Eigenkategorien.umbenennungen[rawValue] != nil
    }

    var icon: String {
        if istEigene { return Eigenkategorien.symbol(fuer: rawValue) ?? "tag" }
        switch self {
        case .einkommen:     return "briefcase"
        case .essenAlltag:   return "fork.knife"
        case .abosDigital:   return "play.rectangle"
        case .shopping:      return "cart"
        case .versicherungen: return "shield"
        case .mobilitaet:    return "car"
        case .wohnenKredit:  return "house"
        case .sonstiges:     return "square.grid.2x2"
        case .gastronomie:   return "fork.knife"
        case .sparen:        return "chart.line.uptrend.xyaxis"
        case .freizeit:      return "sportscourt"
        case .gehalt:        return "eurosign.circle"
        case .gesundheit:    return "cross.case"
        case .umbuchung:     return "arrow.triangle.2.circlepath"
        default:             return "tag"
        }
    }

    // MARK: - Speicherform

    init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var behaelter = encoder.singleValueContainer()
        try behaelter.encode(rawValue)
    }

    // MARK: - Aus Text

    static func from(jsonKey: String) -> TransactionCategory? {
        switch jsonKey {
        case "versicherungen": return .versicherungen
        case "wohnen_kredit":  return .wohnenKredit
        case "mobilitaet":     return .mobilitaet
        case "abos_digital":   return .abosDigital
        case "shopping":       return .shopping
        case "essen_alltag":   return .essenAlltag
        case "gastronomie":    return .gastronomie
        case "sparen":         return .sparen
        case "freizeit":       return .freizeit
        case "gehalt":         return .gehalt
        case "gesundheit":     return .gesundheit
        case "umbuchung":      return .umbuchung
        case "sonstiges":      return .sonstiges
        case "einkommen":      return .einkommen
        // Eine eigene Kategorie trägt keinen technischen Schlüssel.
        default:               return from(displayName: jsonKey)
        }
    }

    /// Findet die Kategorie zu einer gespeicherten Bezeichnung.
    ///
    /// Geprüft werden `rawValue`, werkseitiger Name **und** der aktuelle Anzeigename:
    /// In der Datenbank können Bezeichnungen aus allen drei Zuständen liegen, weil sie
    /// beim Schreiben jeweils aktuell war.
    static func from(displayName: String) -> TransactionCategory? {
        let ziel = Kategorienamen.normalisiert(displayName)
        guard !ziel.isEmpty else { return nil }
        for kategorie in allCases {
            if Kategorienamen.normalisiert(kategorie.rawValue) == ziel
                || Kategorienamen.normalisiert(kategorie.werkseitigerName) == ziel
                || Kategorienamen.normalisiert(kategorie.displayName) == ziel {
                return kategorie
            }
        }
        return nil
    }
}


enum TransactionCategorizer {
    static let overridesStorageKey = "transactionCategoryOverrides"

    /// Im Testlauf eine Wegwerf-Domain statt der echten — dasselbe Muster wie bei
    /// `Eigenkategorien.defaults` und `MultibankingStore.defaults`. Bis hierher lief
    /// jeder Test, der einen Override schreibt, in die echten Zuordnungen des
    /// Nutzers; gemerkt hätte man es erst an einer Buchung, die plötzlich in der
    /// falschen Kategorie steht.
    /// `nonisolated(unsafe)`, weil dieser Laden aus jedem Faden gelesen wird und
    /// `UserDefaults` selbst fadensicher ist — nur der Compiler weiß das nicht.
    nonisolated(unsafe) static let defaults: UserDefaults = {
        let name = "simplebanking.tests.zuordnungen"
        if NSClassFromString("XCTestCase") != nil, let sandkasten = UserDefaults(suiteName: name) {
            sandkasten.removePersistentDomain(forName: name)
            return sandkasten
        }
        return .standard
    }()

    /// Die Stichworte, in beiden Apps gleich. Ohne sie gelten nur noch Gehalt, Umbuchung und Kartenzahlung.
    private static let regeln: Kategorieregeln = {
        let daten = bundleCategoriesURL().flatMap { try? Data(contentsOf: $0) }
        guard let regeln = daten.flatMap(Kategorieregeln.init) else {
            AppLogger.log("categories_de.json missing or unreadable", category: "Category", level: "ERROR")
            return Kategorieregeln()
        }
        return regeln
    }()

    static func preload() {
        _ = regeln
    }

    static func vertragsart(_ b: Regelbuchung) -> Vertragsart { regeln.vertragsart(b) }

    /// `cadenceMap` (optional): wenn gesetzt, wird die Intervall-Regel-Cadence EXPLIZIT aus
    /// dieser Karte berechnet (timing-unabhängig, z.B. beim Suchindex-Build) statt aus dem
    /// globalen Live-Cache. `nil` → bisheriges Verhalten (globaler `liveCadence`).
    static func category(for transaction: TransactionsResponse.Transaction,
                         cadenceMap: [String: PaymentFrequency]? = nil) -> TransactionCategory {
        // Derselbe Schlüssel wie beim Speichern: Zwei gleiche Buchungen liegen unter `fp` und `fp#2`.
        let txID = transaction.anreicherungsSchluessel
        // transaction.slotId ist von DB-load gesetzt (unified-mode), sonst nil
        // → fallback auf activeSlotId. Beide gibt slot-korrekten Override-Lookup —
        // sonst leakt activeSlot-Override auf identische Tx in anderen Slots.
        let slotId = transaction.slotId ?? TransactionsDatabase.activeSlotId
        if let override = overrideCategory(txID: txID, slotId: slotId) {
            return override
        }

        // Reusable user assignment rules win over the stored/auto category (explicit intent),
        // but not over the per-transaction override above. Cadence explizit (Index) oder global.
        if let ruleCategory = AssignmentRules.firstCategory(for: transaction, cadenceMap: cadenceMap) {
            return ruleCategory
        }

        if let storedCategory = transaction.category,
           let parsedStored = TransactionCategory.from(displayName: storedCategory) {
            return parsedStored
        }

        return ohneRegel(transaction, mitHaendler(transaction)).kategorie
    }

    /// Was gilt und worauf es sich stützt. Eine Regel zählt wie eine eigene Wahl.
    struct Einordnung: Equatable, Sendable { let kategorie: TransactionCategory; let beleg: Kategoriebeleg }

    /// Eigene Wahl, Regeln, gemerkte Händler, Automatik. Fragt nicht, was in der Datenbank steht, sonst bliebe Altes für immer.
    static func einordnung(_ transaction: TransactionsResponse.Transaction) -> Einordnung {
        einordnung(transaction, mitHaendler(transaction))
    }

    private static func einordnung(_ transaction: TransactionsResponse.Transaction, _ b: Regelbuchung) -> Einordnung {
        let wahl = overrideCategory(txID: transaction.anreicherungsSchluessel, slotId: transaction.slotId ?? TransactionsDatabase.activeSlotId)
            ?? AssignmentRules.firstCategory(for: transaction)
        return wahl.map { Einordnung(kategorie: $0, beleg: .gewaehlt) } ?? ohneRegel(transaction, b)
    }

    /// Für die Spalte in der Datenbank, die CLI und MCP lesen.
    static func neu(_ transaction: TransactionsResponse.Transaction) -> TransactionCategory { einordnung(transaction).kategorie }

    private static func ohneRegel(_ transaction: TransactionsResponse.Transaction, _ b: Regelbuchung) -> Einordnung {
        let e = regeln.einordnen(b, eigen: istEigeneSeite(b))
        if let k = gemerkt(transaction, b, sicher: !e.beleg.fraglich) { return Einordnung(kategorie: k, beleg: .gemerkt) }
        if e.beleg.fraglich, let k = kiVermutung(b) { return Einordnung(kategorie: k, beleg: .vermutet) }
        return Einordnung(kategorie: TransactionCategory.from(jsonKey: e.kategorie) ?? .sonstiges, beleg: e.beleg)
    }

    /// Was die gemeinsamen Regeln sagen, mit dem Beleg dazu.
    static func automatik(_ transaction: TransactionsResponse.Transaction) -> Kategorieregeln.Ergebnis {
        let buchung = mitHaendler(transaction)
        return regeln.einordnen(buchung, eigen: istEigeneSeite(buchung))
    }

    private static func mitHaendler(_ transaction: TransactionsResponse.Transaction, ohneNutzer: Bool = false) -> Regelbuchung {
        var buchung = transaction.regelbuchung
        let name = MerchantResolver.resolve(transaction: transaction, ohneNutzer: ohneNutzer).effectiveMerchant
        // „Unbekannt“ ist kein Händler: Eine Antwort gälte sonst für alle, die die App nicht lesen kann.
        buchung.name = name == MerchantResolver.unknownMerchant ? nil : name
        return buchung
    }

    // MARK: - Gemerkte Händler

    /// Die erfundenen Händler der Demo sollen echte Buchungen nicht einordnen, darum liegen sie getrennt.
    private static let gemerktSchluessel = "gemerkteKategorien", ohneAntwortSchluessel = "haendlerOhneAntwort"
    private static var ablage: String { UserDefaults.standard.bool(forKey: "demoMode") ? ".demo" : "" }

    /// Je Schlüssel eines Händlers (`Haendlerschluessel`) der `rawValue` seiner Kategorie.
    private(set) static var gemerkte: [String: String] {
        get { defaults.dictionary(forKey: gemerktSchluessel + ablage) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: gemerktSchluessel + ablage) }
    }

    /// Händler, bei denen der Nutzer es selbst nicht weiß. Danach fragt „Zehn Händler“ nie wieder.
    static var ohneAntwort: Set<String> {
        get { Set(defaults.stringArray(forKey: ohneAntwortSchluessel + ablage) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: ohneAntwortSchluessel + ablage) }
    }

    /// Was zu diesem Händler gemerkt ist, auch wenn für diese eine Buchung etwas anderes gewählt ist.
    static func gemerkt(_ transaction: TransactionsResponse.Transaction) -> TransactionCategory? {
        let b = mitHaendler(transaction)
        return gemerkt(transaction, b, sicher: !regeln.einordnen(b, eigen: istEigeneSeite(b)).beleg.fraglich)
    }

    private static func gemerkt(_ transaction: TransactionsResponse.Transaction, _ b: Regelbuchung, sicher: Bool) -> TransactionCategory? {
        let alle = gemerkte
        guard !alle.isEmpty else { return nil }
        if let k = alle.gemerkt(Haendlerschluessel(b), sicher: sicher) { return TransactionCategory.from(displayName: k) }
        // Hat der Nutzer den Händler danach umbenannt, steht er noch unter dem alten Namen.
        let vorher = mitHaendler(transaction, ohneNutzer: true)
        return vorher.name == b.name ? nil : alle.gemerkt(Haendlerschluessel(vorher), sicher: sicher).flatMap(TransactionCategory.from(displayName:))
    }

    /// `nil`, wenn sich die Buchung keinem Händler zuordnen lässt. Dann gilt jede Wahl nur für sie.
    static func haendlerschluessel(_ transaction: TransactionsResponse.Transaction) -> String? { Haendlerschluessel(mitHaendler(transaction)).name }

    /// Für alle Buchungen des Händlers, auch die künftigen. `nil` vergisst ihn.
    static func merke(_ category: TransactionCategory?, fuer transaction: TransactionsResponse.Transaction) {
        var alle = gemerkte
        alle.merke(category?.rawValue, Haendlerschluessel(mitHaendler(transaction)))
        if category == nil { alle.merke(nil, Haendlerschluessel(mitHaendler(transaction, ohneNutzer: true))) }
        gemerkte = alle
    }

    static func vergiss(haendler: String) {
        var alle = gemerkte
        alle.vergiss(haendler)
        gemerkte = alle
    }

    /// Die Wahl im Umsatzdetail. Mit `immer` gilt sie für alle Buchungen des Händlers, sonst nur für diese, und für seine anderen
    /// gilt `vorher`: was vor der ersten Änderung gemerkt war. Ein versehentliches „für alle“ kostet so keine frühere Wahl.
    static func waehle(_ category: TransactionCategory, fuer transaction: TransactionsResponse.Transaction, immer: Bool, vorher: TransactionCategory?) {
        let txID = transaction.anreicherungsSchluessel
        let slotId = transaction.slotId ?? TransactionsDatabase.activeSlotId
        // Was die Automatik ohnehin sicher weiß, muss sich die App nicht merken.
        let a = automatik(transaction), sicher = a.beleg.fraglich ? nil : TransactionCategory.from(jsonKey: a.kategorie)
        let neu = immer ? (category == sicher ? nil : category) : vorher
        if neu != gemerkt(transaction) { merke(neu, fuer: transaction) }
        removeOverride(txID: txID, slotId: slotId)
        // Gespeichert nur, was ohne die Wahl anders wäre. Eine bestätigte Vermutung ist auch eine Wahl.
        let sonst = einordnung(transaction)
        if sonst.kategorie != category || sonst.beleg.fraglich { saveOverride(txID: txID, slotId: slotId, category: category) }
    }

    /// Nimmt die Wahl für diese Buchung zurück. Gibt es keine, vergisst die App den Händler.
    static func zurueck(_ transaction: TransactionsResponse.Transaction) {
        if !removeOverride(txID: transaction.anreicherungsSchluessel, slotId: transaction.slotId ?? TransactionsDatabase.activeSlotId) {
            merke(nil, fuer: transaction)
        }
    }

    // MARK: - Vermutungen der KI

    private static let kiSchluessel = "kiKategorien"

    /// Je Schlüssel eines Händlers, was der KI-Anbieter dazu sagte (`AICategorizationService`), leer für „unbekannt“.
    private(set) static var kiVermutungen: [String: String] {
        get { defaults.dictionary(forKey: kiSchluessel + ablage) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: kiSchluessel + ablage) }
    }

    /// Gilt nur, solange der Nutzer die KI eingeschaltet hat.
    private static func kiVermutung(_ b: Regelbuchung) -> TransactionCategory? {
        guard UserDefaults.standard.bool(forKey: AICategorizationService.enabledKey) else { return nil }
        return kiVermutungen.gemerkt(Haendlerschluessel(b), sicher: false).flatMap(TransactionCategory.from(displayName:))
    }

    static func merkeKI(_ antworten: [(Regelbuchung, String)]) {
        var alle = kiVermutungen
        for (b, kategorie) in antworten { alle.merke(kategorie, Haendlerschluessel(b)) }
        kiVermutungen = alle
    }

    /// Händler ohne sichere Kategorie, nach denen die App die KI noch nicht gefragt hat, je mit einer Ausgabe. Bargeld sagt auch ihr nichts.
    static func offenFuerKI(_ transactions: [TransactionsResponse.Transaction]) -> [Regelbuchung] {
        let schon = kiVermutungen
        var dabei: Set = [Haendlerschluessel.bargeld]
        return transactions.filter { $0.parsedAmount < 0 }.compactMap { tx in
            let b = mitHaendler(tx), s = Haendlerschluessel(b)
            guard let name = s.name, !dabei.contains(name), schon.gemerkt(s, sicher: false) == nil, einordnung(tx, b).beleg.fraglich else { return nil }
            dabei.insert(name)
            return b
        }
    }

    // MARK: - Zehn Händler

    /// Eine `Fragerunde.Frage` in den Begriffen dieser App.
    struct Haendlerfrage: Identifiable, Sendable {
        let id: String
        /// Die jüngste Buchung ohne sichere Kategorie, und wie viele es sind.
        let buchung: TransactionsResponse.Transaction, anzahl: Int
        let vorschlaege: [TransactionCategory]

        enum Antwort: Equatable { case kategorie(TransactionCategory), unbekannt }
    }

    /// Löst jeden Händler auf, darum nur abseits der Oberfläche.
    static func offeneHaendler(_ transactions: [TransactionsResponse.Transaction]) -> [Haendlerfrage] {
        let ab = transactions.filter { $0.parsedAmount < 0 }
        let ausgaben = ab.map { tx in
            let b = mitHaendler(tx), e = einordnung(tx, b)
            return Fragerunde.Ausgabe(buchung: b, kategorie: e.kategorie.rawValue, fraglich: e.beleg.fraglich)
        }
        return Fragerunde.fragen(ausgaben, ohne: ohneAntwort, liste: { TransactionCategory.from(jsonKey: $0)?.rawValue ?? $0 }).map { f in
            let ki = kiVermutung(ausgaben[f.buchungen[0]].buchung), sonst = f.vorschlaege.compactMap(TransactionCategory.from(displayName:)).filter { $0 != ki }
            return Haendlerfrage(id: f.haendler, buchung: ab[f.buchungen[0]], anzahl: f.buchungen.count, vorschlaege: Array(([ki].compactMap(\.self) + sonst).prefix(3)))
        }
    }

    /// `nil` nimmt die Antwort zurück.
    static func antworte(_ f: Haendlerfrage, _ a: Haendlerfrage.Antwort?) {
        if case .kategorie(let k)? = a { merke(k, fuer: f.buchung) } else { merke(nil, fuer: f.buchung) }
        if a == .unbekannt { ohneAntwort.insert(f.id) } else if ohneAntwort.contains(f.id) { ohneAntwort.remove(f.id) }
    }

    /// Override-Storage seit Migration v19 mit Composite-Key `slotId|txID` —
    /// derselbe Fingerprint kann in mehreren Slots existieren (z.B. interne
    /// Transfers zwischen eigenen Konten), und ein Override in einem Slot darf
    /// nicht den anderen Slot überschreiben. Legacy-Einträge (nur txID-Key)
    /// werden im Read-Path noch unterstützt, neue Writes nur composite.
    ///
    /// `slotId` Default = `TransactionsDatabase.activeSlotId` für Convenience —
    /// entspricht dem Pattern in restlichem DB-Code. UI-callsites sollten
    /// explizit `slotId` durchreichen wenn der Kontext bekannt ist.
    static func saveOverride(txID: String, slotId: String = TransactionsDatabase.activeSlotId,
                             category: TransactionCategory) {
        let key = compositeOverrideKey(slotId: slotId, txID: txID)
        guard !key.isEmpty else { return }

        var overrides = transactionOverrides()
        overrides[key] = category.rawValue
        // Beim Schreiben den alten legacy-Key (nur txID) aufräumen, falls er
        // existierte — vermeidet Drift zwischen alter und neuer Speicherform.
        let legacy = legacyOverrideKey(txID: txID)
        if !legacy.isEmpty { overrides.removeValue(forKey: legacy) }
        persistOverrides(overrides)
    }

    /// Viele Overrides mit **einem** Lese- und einem Schreibvorgang.
    ///
    /// `saveOverride` liest und schreibt je Aufruf das ganze Wörterbuch; bei einem
    /// Umsteiger mit 50.000 Buchungen ist das quadratisch und dauert Minuten, in
    /// denen der Einrichtungsassistent steht. Gleiche Aufräumregel wie dort: der
    /// alte Nur-txID-Schlüssel fliegt mit raus, sonst driften alte und neue
    /// Speicherform auseinander.
    static func saveOverrides(_ zuordnungen: [(txID: String, slotId: String,
                                               category: TransactionCategory)]) {
        guard !zuordnungen.isEmpty else { return }
        var overrides = transactionOverrides()
        var geaendert = false
        for (txID, slotId, category) in zuordnungen {
            let key = compositeOverrideKey(slotId: slotId, txID: txID)
            guard !key.isEmpty else { continue }
            overrides[key] = category.rawValue
            let legacy = legacyOverrideKey(txID: txID)
            if !legacy.isEmpty { overrides.removeValue(forKey: legacy) }
            geaendert = true
        }
        if geaendert { persistOverrides(overrides) }
    }

    @discardableResult
    static func removeOverride(txID: String,
                               slotId: String = TransactionsDatabase.activeSlotId) -> Bool {
        let composite = compositeOverrideKey(slotId: slotId, txID: txID)
        let legacy = legacyOverrideKey(txID: txID)
        guard !composite.isEmpty || !legacy.isEmpty else { return false }

        var overrides = transactionOverrides()
        var removed = false
        if !composite.isEmpty, overrides.removeValue(forKey: composite) != nil { removed = true }
        if !legacy.isEmpty, overrides.removeValue(forKey: legacy) != nil { removed = true }
        persistOverrides(overrides)
        return removed
    }

    static func hasOverride(txID: String,
                            slotId: String = TransactionsDatabase.activeSlotId) -> Bool {
        overrideCategory(txID: txID, slotId: slotId) != nil
    }

    static func overrideCategory(txID: String,
                                 slotId: String = TransactionsDatabase.activeSlotId) -> TransactionCategory? {
        let overrides = transactionOverrides()
        // Bevorzugt: composite-Key (slot-scoped, korrekt seit v19)
        let composite = compositeOverrideKey(slotId: slotId, txID: txID)
        if !composite.isEmpty, let rawValue = overrides[composite] {
            return TransactionCategory.from(displayName: rawValue)
        }
        // Legacy-Fallback: alter Key war nur txID. Wird beim nächsten saveOverride
        // automatisch zur composite-Form migriert.
        let legacy = legacyOverrideKey(txID: txID)
        if !legacy.isEmpty, let rawValue = overrides[legacy] {
            return TransactionCategory.from(displayName: rawValue)
        }
        return nil
    }

    /// Zieht alle Overrides von einem Kategorienamen auf einen anderen um — Gegenstück
    /// zu `TransactionsDatabase.kategorieUmbenennen`. Der Override ist die stärkste
    /// Zuordnung (er schlägt Regeln und gespeicherte Bezeichnung); ihn beim Umbenennen
    /// liegen zu lassen hieße, genau die Zuordnungen zu verlieren, die der Nutzer von
    /// Hand getroffen hat. Dasselbe gilt für die gemerkten Händler, auch die der Demo.
    static func overridesUmbenennen(von alt: String, nach neu: String) {
        let ziel = Kategorienamen.normalisiert(alt)
        guard !ziel.isEmpty, alt != neu else { return }
        var overrides = transactionOverrides()
        var geaendert = false
        for (schluessel, wert) in overrides where Kategorienamen.normalisiert(wert) == ziel {
            overrides[schluessel] = neu
            geaendert = true
        }
        if geaendert { persistOverrides(overrides) }
        for ort in [gemerktSchluessel, kiSchluessel].flatMap({ [$0, $0 + ".demo"] }) {
            guard let alle = defaults.dictionary(forKey: ort) as? [String: String] else { continue }
            defaults.set(alle.mapValues { Kategorienamen.normalisiert($0) == ziel ? neu : $0 }, forKey: ort)
        }
    }

    private static func compositeOverrideKey(slotId: String, txID: String) -> String {
        let sid = slotId.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let tid = txID.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !tid.isEmpty else { return "" }
        return "\(sid)|\(tid)"
    }

    private static func legacyOverrideKey(txID: String) -> String {
        txID.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Geld, das zwischen zwei eigenen Konten wandert.
    ///
    /// **Steht vor allem anderen, auch vor „Eingang heißt Einkommen".** Sonst zählt der
    /// Übertrag auf der einen Seite als Einnahme und auf der anderen als Ausgabe, und
    /// beide Zahlen sind falsch.
    ///
    /// Die Prüfung läuft über `OwnPartyRegistry`, also über IBAN **und** Kontoinhaber.
    /// Beide Wege werden gebraucht: Mal steht nur die eigene IBAN da (die Gegenseite
    /// nennt oft keinen oder einen verkürzten Namen), mal nur der eigene Name (Konten
    /// bei Banken, die gar nicht in der App stehen).
    ///
    /// Ein Einzug ist nie eine Umbuchung, auch wenn der Name passt: Beim Darlehen trägt die
    /// Bank den **Kontoinhaber** als Gläubiger ein, und die Rate verschwände aus den Fixkosten.
    static func istUmbuchung(_ buchung: Regelbuchung) -> Bool {
        istEigeneSeite(buchung) && !Zahlungsart(buchung).istEinzug
    }

    private static func istEigeneSeite(_ b: Regelbuchung) -> Bool {
        (b.gegenseite != nil || b.iban != nil) && OwnPartyRegistry.istEigeneSeite(name: b.gegenseite, iban: b.iban, slotId: "")
    }

    /// Ein Ausgang auf ein eigenes Konto **außerhalb** der App: Broker, Tagesgeld bei
    /// einer anderen Bank, aber auch die eigene Kreditkarte. Das Geld verlässt den Blick
    /// der App, also bleibt es in den Auswertungen; vorher filterte das Dashboard es als
    /// Übertrag weg, und weder eine Sparrate an BISON noch das Begleichen der Kreditkarte
    /// kam irgendwo vor.
    ///
    /// Ob es angelegt oder verbraucht ist, entscheidet der Health Score
    /// (`MMIViewModel.computeComponents`): Auf diesem Weg geht Geld an die eigene
    /// Kreditkarte ebenso wie an einen Broker.
    ///
    /// Zwischen Konten **in** der App bleibt ein Übertrag neutral, sonst wäre das
    /// Haushaltsgeld auf dem zweiten Girokonto eine Ausgabe. Ohne Gegen-IBAN lässt sich
    /// das nicht unterscheiden, dann bleibt es neutral.
    static func istAbgangNachAussen(_ tx: TransactionsResponse.Transaction) -> Bool {
        guard tx.parsedAmount < 0,
              let iban = tx.creditor?.iban?.filter({ !$0.isWhitespace }), !iban.isEmpty,
              !OwnPartyRegistry.istEigeneSeite(name: nil, iban: iban, slotId: "")
        else { return false }
        return istUmbuchung(tx.regelbuchung)
    }

    /// Ein Übertrag zwischen eigenen Konten, der in keine Auswertung gehört: weder
    /// Einnahme noch Ausgabe. Ein Abgang auf ein eigenes Konto **außerhalb** der App
    /// bleibt drin (`istAbgangNachAussen`).
    ///
    /// Gemeinsam genutzt von Dashboard und Balancebar (Einnahmen vs. Ausgaben), damit
    /// beide dieselben Buchungen auslassen.
    static func istInterneUmbuchung(_ tx: TransactionsResponse.Transaction) -> Bool {
        !istAbgangNachAussen(tx) && istUmbuchung(tx.regelbuchung)
    }

    /// Geparkt: ein Abgang auf ein eigenes Konto außerhalb der App, dessen Ziel eine
    /// Spar- oder Anlagemarke ist (BISON, quirion, Trade Republic …). Kein Konsum.
    /// Alles andere dorthin ist verbraucht: Die eigene Kreditkarte zu begleichen ist
    /// Konsum, kein Sparen.
    static func istGeparkt(_ tx: TransactionsResponse.Transaction) -> Bool {
        istAbgangNachAussen(tx)
            && FixedCostsAnalyzer.categoryForMerchant(
                MerchantResolver.resolve(transaction: tx).effectiveMerchant) == .finance
    }

    private static func bundleCategoriesURL() -> URL? {
        if let mainURL = Bundle.main.url(forResource: "categories_de", withExtension: "json") {
            return mainURL
        }

        if let resourceURL = Bundle.main.resourceURL?.appendingPathComponent("categories_de.json"),
           FileManager.default.fileExists(atPath: resourceURL.path) {
            return resourceURL
        }

        // SPM-Resource-Bundle. Im App-Bundle greift schon `Bundle.main`; hier zählt der
        // Testprozess, dessen `Bundle.main` der xctest-Runner ist.
        return Bundle.module.url(forResource: "categories_de", withExtension: "json")
    }

    private static func persistOverrides(_ overrides: [String: String]) {
        let defaults = Self.defaults
        if let data = try? JSONEncoder().encode(overrides) {
            defaults.set(data, forKey: overridesStorageKey)
        }
    }

    private static func transactionOverrides() -> [String: String] {
        let defaults = Self.defaults
        guard let data = defaults.data(forKey: overridesStorageKey),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data)
        else {
            return [:]
        }
        return decoded
    }
}

extension TransactionsResponse.Transaction {
    /// Für die Regeln, die sich beide Apps teilen. `name` bleibt leer: Den Händler aufzulösen kostet, das tut nur, wer ihn braucht.
    var regelbuchung: Regelbuchung {
        let betrag = parsedAmount, seite = betrag < 0 ? creditor : debtor
        let tag = (bookingDate ?? valueDate ?? "").prefix(10).split(separator: "-").compactMap { Int($0) }
        return Regelbuchung(
            cent: Int(exactly: (betrag * 100).rounded()) ?? 0,
            datum: tag.count == 3 ? Calendar.current.date(from: DateComponents(year: tag[0], month: tag[1], day: tag[2])) : nil,
            gegenseite: seite?.fullName ?? seite?.name, iban: seite?.iban,
            zweck: remittanceInformation?.joined(separator: " "), buchungstext: additionalInformation,
            code: bankTransactionCode, zweckcode: purposeCode, glaeubigerID: creditorId, mandat: mandateId, referenz: endToEndId)
    }

    var zahlungsart: Zahlungsart { Zahlungsart(regelbuchung) }
}
