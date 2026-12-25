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
    // Kategorien, die die KI-Zuordnung mitbringt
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
        // Existing keys
        case "versicherungen": return .versicherungen
        case "wohnen_kredit":  return .wohnenKredit
        case "mobilitaet":     return .mobilitaet
        case "abos_digital":   return .abosDigital
        case "shopping":       return .shopping
        case "essen_alltag":   return .essenAlltag
        // AI keys
        case "gastronomie":    return .gastronomie
        case "sparen":         return .sparen
        case "freizeit":       return .freizeit
        case "gehalt":         return .gehalt
        case "gesundheit":     return .gesundheit
        case "umbuchung":      return .umbuchung
        case "einkaufen":      return .shopping
        case "transport":      return .mobilitaet
        case "versicherung":   return .versicherungen
        case "sonstiges":      return .sonstiges
        // Eine eigene Kategorie trägt keinen technischen Schlüssel — die KI bekommt
        // ihren Namen und schickt ihn zurück.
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

    private struct CategoriesFile: Decodable {
        let categories: [String: CategoryEntry]
    }

    private struct CategoryEntry: Decodable {
        let keywords: KeywordEntry
    }

    private struct KeywordEntry: Decodable {
        let generic: [String]?
        let merchants: [String]?
    }

    private struct Rule {
        let category: TransactionCategory
        /// Deutsche Wortstämme — Treffer am Wortanfang genügt, damit Komposita greifen
        /// („versicherung" → „Versicherungsbeitrag", „miete" → „Mietvertrag").
        let generic: [String]
        /// Markennamen — nur als ganzes Wort. Marken stehen im Verwendungszweck
        /// immer als eigenes Token, nie als Wortbestandteil.
        let merchants: [String]

        init(category: TransactionCategory, generic: [String], merchants: [String] = []) {
            self.category = category
            self.generic = generic
            self.merchants = merchants
        }

        /// Fallback-Regeln (ohne generic/merchant-Trennung) behalten das Wortstamm-Verhalten.
        init(category: TransactionCategory, keywords: [String]) {
            self.init(category: category, generic: keywords)
        }

        func matches(haystack: String) -> Bool {
            for keyword in generic where !keyword.isEmpty {
                // Kurze Stämme sind Abkürzungen, keine Kompositum-Wurzeln („gas", „kfz",
                // „auto", „abo") — sie brauchen dieselbe volle Wortgrenze wie Marken,
                // sonst wird „Gaststätte" zu Energiekosten und „automatisch" zu Mobilität.
                let hit = keyword.count <= 4
                    ? TransactionCategorizer.matchesAsWord(haystack, keyword)
                    : TransactionCategorizer.matchesAtWordStart(haystack, keyword)
                if hit { return true }
            }
            return trifftMarke(haystack)
        }

        func trifftMarke(_ haystack: String) -> Bool {
            merchants.contains { !$0.isEmpty && TransactionCategorizer.matchesAsWord(haystack, $0) }
        }
    }

    /// Kategorien, aus denen Geld zurückkommen kann, ohne dass es Einkommen ist.
    private static let erstattbar: Set<TransactionCategory> = [
        .shopping, .essenAlltag, .abosDigital, .gastronomie, .freizeit, .mobilitaet,
    ]

    /// Geld zurück von einem Händler (Amazon-Retoure) ist kein Einkommen: Es bekommt die
    /// Kategorie des Händlers. Nur über Marken, nicht über Wortstämme, und nie mit
    /// Lohn oder Gehalt im Text, damit das Gehalt eines Händlers Einkommen bleibt.
    static func erstattung(_ haystack: String) -> TransactionCategory? {
        guard !["lohn", "gehalt", "bezuege", "bezüge"].contains(where: { matchesAtWordStart(haystack, $0) }) else { return nil }
        return rules.first { erstattbar.contains($0.category) && $0.trifftMarke(haystack) }?.category
    }

    /// Treffer nur am WORTANFANG — Wortende bleibt offen (Komposita).
    static func matchesAtWordStart(_ haystack: String, _ needle: String) -> Bool {
        WordMatch.atWordStart(haystack, needle)
    }

    /// Treffer nur als GANZES WORT.
    ///
    /// Ersetzt das frühere blanke `contains`, an dem kurze Tokens mitten in längeren
    /// Wörtern zündeten. Real beobachtet: eine PayPal-Lastschrift mit Verwendungszweck
    /// „J.P. Morgan Mobility Payments Solutions" wurde als Baumarkt-Einkauf verbucht,
    /// weil „obi" in „M-obi-lity" steckt. Weil `normalize()` zusätzlich Diakritika
    /// faltet, traf „uber" auch jedes „Überweisung".
    static func matchesAsWord(_ haystack: String, _ needle: String) -> Bool {
        WordMatch.asWord(haystack, needle)
    }

    /// Reihenfolge **ist** Vorrang: Die erste zutreffende Regel gewinnt.
    ///
    /// `gesundheit` und `gastronomie` stehen vor `essen_alltag`, weil dort der Rückfall
    /// „kartenzahlung" liegt: Jede Sparkassen-Kartenzahlung trägt dieses Wort im
    /// Buchungstext und landete damit in „Essen & Alltag", auch die Apotheke und das
    /// Kino. Beide Kategorien gab es seit 2.1.0, nur erreichte sie keine Regel.
    private static let categoryOrder: [String] = [
        "versicherungen",
        "wohnen_kredit",
        "mobilitaet",
        "abos_digital",
        // Vor `shopping`, weil dort „bestellung" liegt: Eine Versandapotheke schreibt
        // „Bestellung 4711" in den Zweck und wurde damit zum Einkauf.
        "gesundheit",
        "gastronomie",
        "freizeit",
        "shopping",
        "essen_alltag",
    ]

    private static let rules: [Rule] = loadRules()

    static func preload() {
        _ = rules
    }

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
        let cadence = cadenceMap.map { AssignmentRules.cadence(for: transaction, map: $0) }
            ?? AssignmentRules.liveCadence(for: transaction)
        if let ruleCategory = AssignmentRules.firstCategory(for: RuleInput(transaction), cadence: cadence) {
            return ruleCategory
        }

        if let storedCategory = transaction.category,
           let parsedStored = TransactionCategory.from(displayName: storedCategory) {
            return parsedStored
        }

        return autoCategory(for: transaction)
    }

    /// Die Wahl im Umsatzdetail. Gespeichert wird sie nur, wenn ohne sie etwas anderes gälte.
    static func waehle(_ category: TransactionCategory, fuer transaction: TransactionsResponse.Transaction) {
        let txID = transaction.anreicherungsSchluessel
        let slotId = transaction.slotId ?? TransactionsDatabase.activeSlotId
        if category == ohneWahl(transaction) {
            removeOverride(txID: txID, slotId: slotId)
        } else {
            saveOverride(txID: txID, slotId: slotId, category: category)
        }
    }

    /// Was ohne eigene Wahl gälte: die Regeln, sonst die Automatik.
    static func ohneWahl(_ transaction: TransactionsResponse.Transaction) -> TransactionCategory {
        AssignmentRules.firstCategory(for: transaction) ?? autoCategory(for: transaction)
    }

    static func autoCategory(for transaction: TransactionsResponse.Transaction) -> TransactionCategory {
        let amount = transaction.parsedAmount
        let empfaenger = transaction.creditor?.name
        let absender = transaction.debtor?.name
        let verwendungszweck = (transaction.remittanceInformation ?? []).joined(separator: " ")
        let additionalInformation = transaction.additionalInformation
        let merchant = MerchantResolver.resolve(transaction: transaction).effectiveMerchant

        return classify(
            amount: amount,
            empfaenger: empfaenger,
            absender: absender,
            verwendungszweck: verwendungszweck,
            additionalInformation: additionalInformation,
            effectiveMerchant: merchant,
            // Die Gegenseite nach Vorzeichen, nicht die eigene: Sonst hielte die App
            // jede Ausgabe für eine Umbuchung auf das Konto, von dem sie abging.
            gegenseiteIban: amount < 0 ? transaction.creditor?.iban : transaction.debtor?.iban,
            istLastschrift: istLastschrift(bankTransactionCode: transaction.bankTransactionCode,
                                           additionalInformation: additionalInformation)
        )
    }

    static func category(
        txID: String,
        slotId: String = TransactionsDatabase.activeSlotId,
        amount: Double,
        empfaenger: String?,
        absender: String?,
        verwendungszweck: String?,
        additionalInformation: String?,
        effectiveMerchant: String?,
        gegenseiteIban: String? = nil,
        istLastschrift: Bool = false,
        empfaengerNamen: [String]? = nil
    ) -> TransactionCategory {
        // Slot-scoped Override-Lookup (Composite-Key seit v19) — sonst leakt
        // activeSlot-Override auf gleichfingerprint Tx in anderen Slots.
        if let override = overrideCategory(txID: txID, slotId: slotId) {
            return override
        }

        if let ruleCategory = AssignmentRules.firstCategory(for: RuleInput(
            amount: amount, empfaenger: empfaenger, absender: absender,
            verwendungszweck: verwendungszweck, additionalInformation: additionalInformation,
            endToEndId: nil, merchant: effectiveMerchant ?? "", empfaengerNamen: empfaengerNamen
        )) {
            return ruleCategory
        }

        return classify(
            amount: amount,
            empfaenger: empfaenger,
            absender: absender,
            verwendungszweck: verwendungszweck,
            additionalInformation: additionalInformation,
            effectiveMerchant: effectiveMerchant,
            gegenseiteIban: gegenseiteIban,
            istLastschrift: istLastschrift
        )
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
    /// Hand getroffen hat.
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
    static func istUmbuchung(amount: Double,
                             empfaenger: String?,
                             absender: String?,
                             gegenseiteIban: String?,
                             // **Kein Vorgabewert.** Genau der hat am 19.11.2026 den
                             // Dashboard-Filter still falsch gelassen: Er rief ohne das
                             // Merkmal auf, der Compiler schwieg, und die Kreditrate
                             // verschwand aus den Auswertungen, ohne dass irgendwo ein
                             // Fehler auftauchte.
                             istLastschrift: Bool) -> Bool {
        // Eine Lastschrift ist nie eine Umbuchung, auch wenn der Name passt.
        //
        // Bei einem Darlehen trägt die Bank den **Kontoinhaber** als Gläubiger ein:
        // „Rechnung Darl-Leist. …", Empfänger „Karl Mustermann", Gegen-IBAN das Darlehens-
        // konto. Über die Namensgleichheit wäre das eine Umbuchung, und die monatliche
        // Rate verschwände aus den Fixkosten. Geld zwischen eigenen Konten schiebt man
        // per Überweisung oder Dauerauftrag, nicht per Einzug.
        guard !istLastschrift else { return false }

        // Die Gegenseite hängt am Vorzeichen: Bei einer Ausgabe sind wir der Absender.
        let gegenseite = amount < 0 ? empfaenger : absender
        guard gegenseite != nil || gegenseiteIban != nil else { return false }
        return OwnPartyRegistry.istEigeneSeite(name: gegenseite, iban: gegenseiteIban, slotId: "")
    }

    /// Ist das ein Lastschrifteinzug? Die Banken sagen es verschieden.
    ///
    /// Sparkasse und ING schreiben es in den Buchungstext („FOLGELASTSCHRIFT"), C24
    /// liefert gar keinen Buchungstext, dafür den ISO-Code (`RDDT`, `ESDD`). Geprüft
    /// wird beides, weil keine Bank beides hat.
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
        return istUmbuchung(amount: tx.parsedAmount, empfaenger: tx.creditor?.name, absender: tx.debtor?.name,
                            gegenseiteIban: iban,
                            istLastschrift: istLastschrift(bankTransactionCode: tx.bankTransactionCode,
                                                           additionalInformation: tx.additionalInformation))
    }

    /// Ein Übertrag zwischen eigenen Konten, der in keine Auswertung gehört: weder
    /// Einnahme noch Ausgabe. Ein Abgang auf ein eigenes Konto **außerhalb** der App
    /// bleibt drin (`istAbgangNachAussen`).
    ///
    /// Gemeinsam genutzt von Dashboard und Balancebar (Einnahmen vs. Ausgaben), damit
    /// beide dieselben Buchungen auslassen.
    static func istInterneUmbuchung(_ tx: TransactionsResponse.Transaction) -> Bool {
        !istAbgangNachAussen(tx) && istUmbuchung(
            amount: tx.parsedAmount,
            empfaenger: tx.creditor?.name,
            absender: tx.debtor?.name,
            gegenseiteIban: tx.parsedAmount < 0 ? tx.creditor?.iban : tx.debtor?.iban,
            istLastschrift: istLastschrift(bankTransactionCode: tx.bankTransactionCode,
                                           additionalInformation: tx.additionalInformation))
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

    static func istLastschrift(bankTransactionCode: String?, additionalInformation: String?) -> Bool {
        let code = (bankTransactionCode ?? "").uppercased()
        if code.contains("RDDT") || code.contains("ESDD") || code.contains("DDT") { return true }
        let text = (additionalInformation ?? "").uppercased()
        return text.contains("LASTSCHRIFT") || text.contains("EINZUG")
    }

    private static func classify(
        amount: Double,
        empfaenger: String?,
        absender: String?,
        verwendungszweck: String?,
        additionalInformation: String?,
        effectiveMerchant: String?,
        gegenseiteIban: String? = nil,
        istLastschrift: Bool = false
    ) -> TransactionCategory {
        if istUmbuchung(amount: amount, empfaenger: empfaenger, absender: absender,
                        gegenseiteIban: gegenseiteIban, istLastschrift: istLastschrift) {
            return .umbuchung
        }

        let haystack = normalizedHaystack(
            empfaenger: empfaenger,
            absender: absender,
            verwendungszweck: verwendungszweck,
            additionalInformation: additionalInformation,
            effectiveMerchant: effectiveMerchant
        )

        if amount > 0 {
            return erstattung(haystack) ?? .einkommen
        }

        for rule in rules where rule.matches(haystack: haystack) {
            return rule.category
        }

        return .sonstiges
    }

    private static func normalizedHaystack(
        empfaenger: String?,
        absender: String?,
        verwendungszweck: String?,
        additionalInformation: String?,
        effectiveMerchant: String?
    ) -> String {
        let values: [String] = [
            empfaenger ?? "",
            absender ?? "",
            verwendungszweck ?? "",
            additionalInformation ?? "",
            effectiveMerchant ?? "",
        ]

        let combined = values
            .map(normalizeKeyword)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return combined
    }

    private static func loadRules() -> [Rule] {
        if let bundleURL = bundleCategoriesURL(),
           let loaded = loadRulesFromJSON(at: bundleURL) {
            AppLogger.log("Loaded category keywords from bundle categories_de.json", category: "Category")
            return loaded
        }

        if let appSupportURL = applicationSupportCategoriesURL(),
           let loaded = loadRulesFromJSON(at: appSupportURL) {
            AppLogger.log("Loaded category keywords from Application Support categories_de.json", category: "Category")
            return loaded
        }

        AppLogger.log("Category keywords fallback active", category: "Category", level: "WARN")
        return fallbackRules
    }

    private static func applicationSupportCategoriesURL() -> URL? {
        guard let credentialsURL = try? CredentialsStore.defaultURL() else { return nil }
        return credentialsURL.deletingLastPathComponent().appendingPathComponent("categories_de.json")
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
        // Testprozess, dessen `Bundle.main` der xctest-Runner ist — ohne diesen Zweig
        // fiele die Kategorisierung in Tests still auf `fallbackRules` zurück und
        // Regressionen im echten Keyword-Katalog blieben unentdeckt.
        return Bundle.module.url(forResource: "categories_de", withExtension: "json")
    }

    private static func loadRulesFromJSON(at url: URL) -> [Rule]? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CategoriesFile.self, from: data)
        else {
            return nil
        }

        var loadedRules: [Rule] = []

        for key in categoryOrder {
            guard let category = TransactionCategory.from(jsonKey: key),
                  let entry = decoded.categories[key]
            else {
                continue
            }

            // generic und merchants bleiben getrennt: Wortstämme dürfen in Komposita
            // greifen, Markennamen nur als ganzes Wort (siehe `Rule.matches`).
            let generic = (entry.keywords.generic ?? []).map(normalizeKeyword).filter { !$0.isEmpty }
            let merchants = (entry.keywords.merchants ?? []).map(normalizeKeyword).filter { !$0.isEmpty }

            guard !generic.isEmpty || !merchants.isEmpty else { continue }
            loadedRules.append(Rule(category: category,
                                    generic: Array(Set(generic)),
                                    merchants: Array(Set(merchants))))
        }

        return loadedRules.isEmpty ? nil : loadedRules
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

    private static func normalizeKeyword(_ keyword: String) -> String {
        keyword
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "de_DE"))
            .lowercased()
    }

    private static let fallbackRules: [Rule] = [
        Rule(category: .versicherungen, keywords: [
            "versicherung", "krankenvers", "haftpflicht", "huk-coburg", "allianz", "ergo", "axa", "debeka",
        ]),
        Rule(category: .wohnenKredit, keywords: [
            "miete", "hausgeld", "nebenkosten", "stadtwerke", "strom", "gas", "rundfunkbeitrag", "kreditrate", "sofortkredit",
            "darlehen", "darl-leist", "annuitaet", "annuität", "tilgung",
        ]),
        Rule(category: .mobilitaet, keywords: [
            "tankstelle", "tanken", "aral", "shell", "deutsche bahn", "db vertrieb", "park", "maut", "uber",
        ]),
        Rule(category: .abosDigital, keywords: [
            "netflix", "spotify", "apple services", "youtube", "prime", "adobe", "vodafone", "o2", "telekom", "chatgpt", "anthropic",
        ]),
        Rule(category: .shopping, keywords: [
            "amazon", "zalando", "ebay", "ikea", "mediamarkt", "saturn", "klarna",
        ]),
        // Vor essenAlltag, aus demselben Grund wie in `categoryOrder`.
        Rule(category: .gesundheit, keywords: [
            "apotheke", "arztpraxis", "zahnarzt", "krankenhaus", "klinikum", "physiotherapie", "sanitätshaus",
        ]),
        Rule(category: .gastronomie, keywords: [
            "restaurant", "gaststätte", "imbiss", "bistro", "pizzeria", "mcdonald", "burger king", "starbucks", "lieferando",
        ]),
        Rule(category: .freizeit, keywords: [
            "kino", "cinestar", "cineplex", "cinemaxx", "museum", "theater", "eventim", "fitnessstudio", "therme",
        ]),
        Rule(category: .essenAlltag, keywords: [
            "rewe", "edeka", "aldi", "lidl", "dm", "rossmann", "bäckerei", "metzgerei", "lebensmittel",
        ]),
    ]
}
