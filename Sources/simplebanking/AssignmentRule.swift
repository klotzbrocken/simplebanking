import Foundation
import os

// MARK: - Conditions

/// Which part of a transaction a condition looks at.
enum RuleField: String, Codable, CaseIterable {
    case merchant, empfaenger, absender, verwendungszweck, searchText, endToEndId, amount, direction, interval

    var label: String {
        switch self {
        case .merchant:         return "Händler"
        case .empfaenger:       return "Empfänger"
        case .absender:         return "Absender"
        case .verwendungszweck: return "Zweck"
        case .searchText:       return "Volltext"
        case .endToEndId:       return "E2E-ID"
        case .amount:           return "Betrag"
        case .direction:        return "Buchungsart"
        case .interval:         return "Intervall"
        }
    }

    var icon: String {
        switch self {
        case .merchant:         return "tag"
        case .empfaenger:       return "person"
        case .absender:         return "person.crop.square"
        case .verwendungszweck: return "text.alignleft"
        case .searchText:       return "magnifyingglass"
        case .endToEndId:       return "number"
        case .amount:           return "eurosign"
        case .direction:        return "arrow.left.arrow.right"
        case .interval:         return "repeat"
        }
    }

    var isAmount: Bool { self == .amount }

    /// Feste Auswahl (statt Freitext) für Aufzählungs-Felder.
    var fixedOptions: [String]? {
        switch self {
        case .direction: return ["Zahlung", "Eingang"]
        case .interval:  return [PaymentFrequency.monthly.rawValue, PaymentFrequency.quarterly.rawValue, PaymentFrequency.yearly.rawValue]
        default:         return nil
        }
    }
}

enum RuleOperator: String, Codable, CaseIterable {
    case contains, notContains, equals, notEquals      // text
    case amountEquals, amountGreater, amountLess        // amount (on abs(parsedAmount))

    var label: String {
        switch self {
        case .contains:      return "enthält"
        case .notContains:   return "enthält nicht"
        case .equals:        return "ist"
        case .notEquals:     return "ist nicht"
        case .amountEquals:  return "= Betrag"
        case .amountGreater: return "> Betrag"
        case .amountLess:    return "< Betrag"
        }
    }

    var isAmount: Bool {
        switch self {
        case .amountEquals, .amountGreater, .amountLess: return true
        default: return false
        }
    }

    static func options(for field: RuleField) -> [RuleOperator] {
        switch field {
        case .amount:              return [.amountEquals, .amountGreater, .amountLess]
        case .direction:           return [.equals, .notEquals]
        case .interval:            return [.equals]
        default:                   return [.contains, .notContains, .equals, .notEquals]
        }
    }
}

/// Verknüpfung der Bedingungen.
enum RuleConjunction: String, Codable { case all, any }

struct RuleCondition: Codable, Equatable, Identifiable {
    var id = UUID()
    var field: RuleField = .searchText
    var op: RuleOperator = .contains
    var value: String = ""
    /// Wie diese Bedingung an die VORHERIGE knüpft (UND/ODER). Bei der ersten Bedingung ignoriert.
    var joiner: RuleConjunction = .all

    enum CodingKeys: String, CodingKey { case field, op, value, joiner }  // id is transient
}

extension RuleCondition {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        field = try c.decodeIfPresent(RuleField.self, forKey: .field) ?? .searchText
        op = try c.decodeIfPresent(RuleOperator.self, forKey: .op) ?? .contains
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        joiner = try c.decodeIfPresent(RuleConjunction.self, forKey: .joiner) ?? .all
    }
}

/// Recurring action — what to mark matching merchants as. `.exclude` = „ist nicht" (kein Abo/Fixkost).
enum RecurringAction: String, Codable, CaseIterable {
    case abo, vertrag, verbindlichkeit, sparen, exclude

    var label: String {
        switch self {
        case .abo:            return "Abo"
        case .vertrag:        return "Vertrag"
        case .verbindlichkeit: return "Fixkost"
        case .sparen:         return "Sparen"
        case .exclude:        return "ist nicht (ausschließen)"
        }
    }

    var tab: SubscriptionTab? {
        switch self {
        case .abo:            return .abos
        case .vertrag:        return .vertraege
        case .verbindlichkeit: return .verbindlichkeiten
        case .sparen:         return .sparen
        case .exclude:        return nil
        }
    }
}

// MARK: - Rule

/// A multi-condition assignment rule: „Wenn <Bedingungen, UND-verknüpft> dann <Kategorie und/oder
/// Recurring-Markierung>". Replaces the old single-condition `CategoryRule`.
struct AssignmentRule: Codable, Identifiable {
    let id: UUID
    var enabled: Bool
    var priority: Int
    var conditions: [RuleCondition]
    var setCategory: TransactionCategory?
    var recurring: RecurringAction?
    let createdAt: Date
    var updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, enabled, priority, conditions, setCategory, recurring, createdAt, updatedAt
    }

    /// Conditions folded left-to-right using each condition's `joiner` (kein Operator-Vorrang:
    /// „A UND B ODER C" = (A∧B)∨C). Empty list never matches. `cadence` = detected frequency of the
    /// merchant (for `.interval`); `nil` in the live categorizer → interval conditions non-blocking.
    func matches(_ tx: TransactionsResponse.Transaction, cadence: PaymentFrequency? = nil) -> Bool {
        matches(RuleInput(tx), cadence: cadence)
    }

    func matches(_ input: RuleInput, cadence: PaymentFrequency? = nil) -> Bool {
        guard let first = conditions.first else { return false }
        var result = AssignmentRules.evaluate(first, input, cadence: cadence)
        for c in conditions.dropFirst() {
            let e = AssignmentRules.evaluate(c, input, cadence: cadence)
            result = (c.joiner == .all) ? (result && e) : (result || e)
        }
        return result
    }

    /// Human-readable one-liner for the manager list.
    var summary: String {
        var conds = ""
        for (i, c) in conditions.enumerated() {
            if i > 0 { conds += c.joiner == .all ? " UND " : " ODER " }
            conds += "\(c.field.label) \(c.op.label) \(c.value)"
        }
        var actions: [String] = []
        if let cat = setCategory { actions.append(cat.displayName) }
        if let r = recurring { actions.append(r.label) }
        let actionStr = actions.isEmpty ? "–" : actions.joined(separator: " + ")
        return "Wenn \(conds.isEmpty ? "–" : conds) → \(actionStr)"
    }
}

// Decode-tolerant: ältere gespeicherte Regeln haben kein `conjunction`-Feld. In einer Extension,
// damit der synthetisierte Memberwise-Init erhalten bleibt.
extension AssignmentRule {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        priority = try c.decode(Int.self, forKey: .priority)
        conditions = try c.decode([RuleCondition].self, forKey: .conditions)
        setCategory = try c.decodeIfPresent(TransactionCategory.self, forKey: .setCategory)
        recurring = try c.decodeIfPresent(RecurringAction.self, forKey: .recurring)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}

// MARK: - Rule input (decoupled from Transaction so both code paths can match)

struct RuleInput {
    let amount: Double          // abs value
    let isExpense: Bool         // sign of the original amount (Zahlung vs. Eingang)
    let empfaenger: String
    let absender: String
    let verwendungszweck: String
    let additionalInformation: String
    let endToEndId: String
    let merchant: String        // aufgelöster Händlername (MerchantResolver / Händler-Regeln)
    /// Siehe `MerchantResolver.gegenseitenNamen`: Hinter dem Kartenabwickler steht der Laden.
    let empfaengerNamen: [String]

    init(amount: Double, empfaenger: String?, absender: String?, verwendungszweck: String?,
         additionalInformation: String?, endToEndId: String?, merchant: String = "",
         empfaengerNamen: [String]? = nil) {
        self.empfaengerNamen = empfaengerNamen ?? [empfaenger ?? ""]
        self.amount = abs(amount)
        self.isExpense = amount < 0
        self.empfaenger = empfaenger ?? ""
        self.absender = absender ?? ""
        self.verwendungszweck = verwendungszweck ?? ""
        self.additionalInformation = additionalInformation ?? ""
        self.endToEndId = endToEndId ?? ""
        self.merchant = merchant
    }

    init(_ tx: TransactionsResponse.Transaction) {
        self.init(amount: tx.parsedAmount,
                  empfaenger: tx.creditor?.name,
                  absender: tx.debtor?.name,
                  verwendungszweck: (tx.remittanceInformation ?? []).joined(separator: " "),
                  additionalInformation: tx.additionalInformation,
                  endToEndId: tx.endToEndId,
                  merchant: MerchantResolver.resolve(transaction: tx).effectiveMerchant,
                  empfaengerNamen: MerchantResolver.gegenseitenNamen(tx))
    }

    func text(for field: RuleField) -> String {
        switch field {
        case .merchant:         return merchant
        case .empfaenger:       return empfaenger
        case .absender:         return absender
        case .verwendungszweck: return [verwendungszweck, additionalInformation].filter { !$0.isEmpty }.joined(separator: " ")
        case .endToEndId:       return endToEndId
        case .searchText:       return [merchant, empfaenger, absender, verwendungszweck, additionalInformation, endToEndId].filter { !$0.isEmpty }.joined(separator: " ")
        case .amount, .direction, .interval: return ""
        }
    }
}

// MARK: - Store + engine

enum AssignmentRules {
    static let storageKey = "assignmentRules.v1"
    private static let migratedFlagKey = "assignmentRules.migratedFromCategoryRules"

    // Persistence

    static func all() -> [AssignmentRule] {
        migrateFromCategoryRulesIfNeeded()
        return einzeln().compactMap(\.regel)
    }

    /// Jede Regel für sich: Eine aus einer neueren Version darf die anderen nicht mitreißen.
    private struct Einzeln: Decodable {
        let regel: AssignmentRule?
        init(from decoder: Decoder) { regel = try? AssignmentRule(from: decoder) }
    }

    /// Gefragt wird für jede Buchung, gelesen nur, wenn sich etwas geändert hat.
    private static func einzeln() -> [Einzeln] {
        let daten = UserDefaults.standard.data(forKey: storageKey)
        return gelesen.withLock {
            if $0.daten != daten { $0 = (daten, daten.flatMap { try? JSONDecoder().decode([Einzeln].self, from: $0) } ?? []) }
            return $0.regeln
        }
    }
    private static let gelesen = OSAllocatedUnfairLock(initialState: (daten: Data?.none, regeln: [Einzeln]()))

    static func save(_ rules: [AssignmentRule]) {
        guard var data = try? JSONEncoder().encode(rules) else { return }
        // Was diese Version nicht lesen kann, bleibt liegen, bis eine es wieder versteht.
        let roh = UserDefaults.standard.data(forKey: storageKey)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] } ?? []
        let fremd = zip(roh, einzeln()).filter { $0.1.regel == nil }.map(\.0)
        if !fremd.isEmpty, let neu = try? JSONSerialization.jsonObject(with: data) as? [Any],
           let alles = try? JSONSerialization.data(withJSONObject: neu + fremd) { data = alles }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    @discardableResult
    static func add(_ rule: AssignmentRule) -> AssignmentRule {
        let (rules, gespeichert) = einfuegen(rule, in: all())
        save(rules)
        return gespeichert
    }

    /// Eine Regel mit denselben Bedingungen ersetzt ihre Vorgängerin an deren Platz,
    /// statt eine zweite anzuhängen. Sonst legt jeder Klick in den Buchungsdetails eine
    /// weitere an: Gemeldet am 28.11.2026 mit 25 gleichen Regeln für einen Händler.
    /// Von zweien gewänne ohnehin die ältere, und die neue täte sichtbar nichts.
    static func einfuegen(_ rule: AssignmentRule, in rules: [AssignmentRule]) -> ([AssignmentRule], AssignmentRule) {
        func schluessel(_ r: AssignmentRule) -> [String] {
            r.conditions.map { c in
                [c.field.rawValue, c.op.rawValue, c.joiner.rawValue,
                 c.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()].joined(separator: "|")
            }
        }
        var rules = rules
        guard let i = rules.firstIndex(where: { schluessel($0) == schluessel(rule) }) else {
            rules.append(rule)
            return (rules, rule)
        }
        // Was die neue nicht setzt, behält die alte (Kategorie-Regel aus den Details
        // trägt keine Abo-Aktion und soll eine vorhandene nicht löschen).
        let alt = rules[i]
        let neu = AssignmentRule(id: alt.id, enabled: true, priority: alt.priority,
                                 conditions: rule.conditions,
                                 setCategory: rule.setCategory ?? alt.setCategory,
                                 recurring: rule.recurring ?? alt.recurring,
                                 createdAt: alt.createdAt, updatedAt: rule.updatedAt)
        rules[i] = neu
        return (rules, neu)
    }

    /// Zieht die Kategorie aller Regeln auf einen neuen Namen um — gebraucht, wenn eine
    /// eigene Kategorie umbenannt wird. Eine Regel, die auf einen Namen zeigt, den es
    /// nicht mehr gibt, greift weiter, setzt aber eine Kategorie, die nirgends
    /// auftaucht; der Nutzer sieht dann eine Regel, die nichts tut.
    static func kategorieUmbenennen(von alt: String, nach neu: String) {
        let ziel = Kategorienamen.normalisiert(alt)
        guard !ziel.isEmpty, alt != neu else { return }
        var regeln = all()
        var geaendert = false
        for index in regeln.indices {
            guard let kategorie = regeln[index].setCategory,
                  Kategorienamen.normalisiert(kategorie.rawValue) == ziel else { continue }
            regeln[index].setCategory = TransactionCategory(rawValue: neu)
            geaendert = true
        }
        if geaendert { save(regeln) }
    }

    @discardableResult
    static func remove(id: UUID) -> Bool {
        var rules = all()
        let before = rules.count
        rules.removeAll { $0.id == id }
        guard rules.count != before else { return false }
        save(rules)
        return true
    }

    static func update(_ rule: AssignmentRule, now: Date = Date()) {
        var rules = all()
        guard let idx = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        var updated = rule
        updated.updatedAt = now
        rules[idx] = updated
        save(rules)
    }

    static func make(conditions: [RuleCondition],
                     setCategory: TransactionCategory?,
                     recurring: RecurringAction?,
                     priority: Int = 100,
                     now: Date = Date()) -> AssignmentRule {
        AssignmentRule(id: UUID(), enabled: true, priority: priority,
                       conditions: conditions,
                       setCategory: setCategory, recurring: recurring,
                       createdAt: now, updatedAt: now)
    }

    // Matching

    static func evaluate(_ c: RuleCondition, _ input: RuleInput, cadence: PaymentFrequency? = nil) -> Bool {
        switch c.field {
        case .amount:
            guard let target = Double(c.value.replacingOccurrences(of: ",", with: ".")) else { return false }
            switch c.op {
            case .amountEquals:  return abs(input.amount - target) < 0.005
            case .amountGreater: return input.amount > target
            case .amountLess:    return input.amount < target
            default:             return false
            }

        case .direction:
            // Wert „Zahlung" = Ausgabe, „Eingang" = Gutschrift.
            let wantsExpense = normalize(c.value) == normalize("Zahlung")
            let isMatch = (input.isExpense == wantsExpense)
            return c.op == .notEquals ? !isMatch : isMatch

        case .interval:
            // Braucht die erkannte Frequenz des Händlers. Ohne Cadence (z.B. Live-
            // Kategorisierung ohne Abo-Kontext) lässt sich die Bedingung NICHT erfüllen
            // → false. Sonst würde eine Regel „monatlich → Kategorie X" praktisch jede
            // Buchung kategorisieren. Cadence-tragende Pfade (Abo-Kontext) bleiben gültig.
            guard let cadence else { return false }
            return normalize(cadence.rawValue) == normalize(c.value)

        default:
            let target = normalize(c.value)
            guard !target.isEmpty else { return false }
            let texte = (c.field == .empfaenger ? input.empfaengerNamen : [input.text(for: c.field)]).map(normalize)
            switch c.op {
            case .contains:    return texte.contains { $0.contains(target) }
            case .notContains: return !texte.contains { $0.contains(target) }
            case .equals:      return texte.contains(target)
            case .notEquals:   return !texte.contains(target)
            default:           return false
            }
        }
    }

    private static func normalize(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "de_DE"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Consumers

    /// First enabled rule (priority then createdAt) that matches and assigns a category.
    ///
    /// Eine Regel auf eine **gelöschte** eigene Kategorie zählt nicht mehr: Sonst
    /// stünde in der Umsatzliste ein Kategoriename, den kein Auswahlmenü mehr kennt —
    /// und der Bestätigungsdialog beim Löschen sagt zu, dass die Buchungen auf die
    /// automatische Zuordnung zurückfallen. Die Regel selbst bleibt stehen; wer die
    /// Kategorie wieder anlegt, hat beides zurück.
    ///
    /// Ohne `cadenceMap` zieht sie die Händler-Cadence aus dem Live-Cache, sodass `.interval`-
    /// Regeln auch automatisch (nicht nur beim manuellen Anwenden) greifen.
    static func firstCategory(for tx: TransactionsResponse.Transaction, rules: [AssignmentRule]? = nil,
                              cadenceMap: [String: PaymentFrequency]? = nil) -> TransactionCategory? {
        ersteRegel(for: tx, rules: rules, cadenceMap: cadenceMap)?.setCategory
    }

    /// Die Regel, die für diese Buchung die Kategorie setzt.
    static func ersteRegel(for tx: TransactionsResponse.Transaction, rules: [AssignmentRule]? = nil,
                           cadenceMap: [String: PaymentFrequency]? = nil) -> AssignmentRule? {
        let regeln = sorted(rules ?? all())
        guard !regeln.isEmpty else { return nil }
        let input = RuleInput(tx), rhythmus = cadenceMap.map { cadence(for: tx, map: $0) } ?? liveCadence(for: tx)
        return regeln.first { ($0.setCategory?.istBekannt ?? false) && $0.matches(input, cadence: rhythmus) }
    }

    // MARK: - Live-Cadence-Cache (für `.interval`-Regeln im Live-Kategorisierer)
    //
    // Nach jedem Transaktions-Rebuild via `setLiveCadence(_:)` befüllt
    // (TransactionsViewModel.scheduleIndexRebuild, off-main). Leerer Cache ⇒
    // `liveCadence == nil` ⇒ altes, sicheres Verhalten (interval non-blocking).
    // Lock-geschützt, da Schreiber (MainActor) und Leser (Kategorisierung auf
    // diversen Threads) konkurrieren.
    nonisolated(unsafe) private static var _liveCadenceMap: [String: PaymentFrequency] = [:]
    private static let liveCadenceLock = NSLock()

    /// Überschreibt den Live-Cadence-Cache (canonical merchant → Frequenz).
    static func setLiveCadence(_ map: [String: PaymentFrequency]) {
        liveCadenceLock.lock(); _liveCadenceMap = map; liveCadenceLock.unlock()
    }

    /// Cadence des Händlers dieser Tx aus dem Live-Cache (oder `nil`).
    static func liveCadence(for tx: TransactionsResponse.Transaction) -> PaymentFrequency? {
        let key = RecurringAssignments.canonicalKey(FixedCostsAnalyzer.merchantName(for: tx))
        liveCadenceLock.lock(); defer { liveCadenceLock.unlock() }
        return _liveCadenceMap[key]
    }

    /// Map merchant (canonical) → detected frequency, for `.interval` conditions.
    static func cadenceMap(for txs: [TransactionsResponse.Transaction]) -> [String: PaymentFrequency] {
        var map: [String: PaymentFrequency] = [:]
        for p in FixedCostsAnalyzer.analyze(transactions: txs) {
            map[RecurringAssignments.canonicalKey(p.groupKey)] = p.frequency
        }
        return map
    }

    static func cadence(for tx: TransactionsResponse.Transaction, map: [String: PaymentFrequency]) -> PaymentFrequency? {
        map[RecurringAssignments.canonicalKey(FixedCostsAnalyzer.merchantName(for: tx))]
    }

    static func matchingTransactions(_ rule: AssignmentRule, in txs: [TransactionsResponse.Transaction],
                                     cadenceMap: [String: PaymentFrequency]? = nil) -> [TransactionsResponse.Transaction] {
        let map = cadenceMap ?? self.cadenceMap(for: txs)
        return txs.filter { rule.matches($0, cadence: cadence(for: $0, map: map)) }
    }

    /// Applies a rule's recurring action to every matching transaction's merchant (one write).
    /// Persistent because `RecurringAssignments` is keyed by merchant → future bookings inherit it.
    static func applyRecurring(_ rule: AssignmentRule, to txs: [TransactionsResponse.Transaction]) {
        guard let action = rule.recurring else { return }
        let map = cadenceMap(for: txs)
        var store = RecurringAssignments.current()
        for tx in txs where rule.matches(tx, cadence: cadence(for: tx, map: map)) {
            let key = FixedCostsAnalyzer.merchantName(for: tx)
            store = store.setting(key) { a in
                if action == .exclude {
                    a.state = .excluded
                    a.tab = nil
                } else {
                    a.state = .confirmed
                    a.tab = action.tab?.rawValue
                }
            }
        }
        store.save()
    }

    /// Wendet eine Regel auf vorhandene Buchungen an und liefert die Zahl der Treffer.
    ///
    /// Die Kategorie braucht dafür nichts, sie gilt, solange es die Regel gibt. Bis 2.5.2 schrieb
    /// dieser Weg Einzelwerte, und die überlebten jede spätere Änderung der Regel.
    static func anwenden(_ rule: AssignmentRule, auf txs: [TransactionsResponse.Transaction]) -> Int {
        let treffer = matchingTransactions(rule, in: txs)
        applyRecurring(rule, to: treffer)
        return treffer.count
    }

    /// Für jede Änderung aus der Oberfläche. Die Kategorie-Spalte trägt noch, was die Regeln bisher
    /// sagten, und gewänne gegen die Automatik: Eine gelöschte Regel wirkte weiter.
    /// shortcut: Regeln mit „Rhythmus“ erreichen die Spalte nicht, die App rechnet sie live. Nachziehen, wenn `sb` oder MCP sie brauchen.
    @discardableResult
    static func aendern(_ tat: () -> Void) -> Task<Void, Never> {
        tat()
        return Task.detached {
            do {
                try TransactionsDatabase.refreshTransactionCategories()
            } catch {
                AppLogger.log("Neu einordnen: \(error.localizedDescription)", category: "Category", level: "WARN")
            }
            await MainActor.run { NotificationCenter.default.post(name: Eigenkategorien.aenderungsmeldung, object: nil) }
        }
    }

    private static func sorted(_ rules: [AssignmentRule]) -> [AssignmentRule] {
        rules.filter { $0.enabled }
            .sorted { $0.priority == $1.priority ? $0.createdAt < $1.createdAt : $0.priority < $1.priority }
    }

    // Migration from the old single-condition CategoryRule store

    static func migrateFromCategoryRulesIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migratedFlagKey) else { return }
        defer { defaults.set(true, forKey: migratedFlagKey) }

        guard let data = defaults.data(forKey: "categoryUserRules"),
              let legacy = try? JSONDecoder().decode([LegacyCategoryRule].self, from: data),
              !legacy.isEmpty else { return }

        var existing = einzeln().compactMap(\.regel)

        for old in legacy {
            let cond = RuleCondition(field: legacyField(old.matchScope),
                                     op: legacyOp(old.matchType),
                                     value: old.pattern)
            existing.append(AssignmentRule(
                id: old.id, enabled: old.enabled, priority: old.priority,
                conditions: [cond], setCategory: old.category, recurring: nil,
                createdAt: old.createdAt, updatedAt: old.updatedAt
            ))
        }
        save(existing)
    }

    private static func legacyField(_ scope: String) -> RuleField {
        switch scope {
        case "empfaenger":       return .empfaenger
        case "verwendungszweck": return .verwendungszweck
        case "end_to_end_id":    return .endToEndId
        default:                 return .searchText
        }
    }
    private static func legacyOp(_ type: String) -> RuleOperator {
        switch type {
        case "equals": return .equals
        case "regex":  return .contains   // regex nicht mehr unterstützt → als contains migrieren
        default:       return .contains
        }
    }

    /// Decodes the old `CategoryRule` shape just for migration.
    private struct LegacyCategoryRule: Codable {
        let id: UUID
        var enabled: Bool
        var priority: Int
        var matchScope: String
        var matchType: String
        var pattern: String
        var category: TransactionCategory
        let createdAt: Date
        var updatedAt: Date
    }
}

// MARK: - Taxonomy bridge

/// Maps the 9-case recurring taxonomy onto the 14-case per-transaction taxonomy.
extension PaymentCategory {
}
