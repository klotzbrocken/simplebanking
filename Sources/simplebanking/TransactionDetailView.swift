import AppKit
import SwiftUI

// MARK: - Savings Bookmarks

enum SavingsBookmarks {
    private static let key = "savingsBookmarkedTransactions"

    /// Für die Monatssummen (`EinAusDaten.sparKennungen`). Marken von vor 2.0.8 zählen dort nicht: Ihr Schlüssel kann viele
    /// Buchungen treffen.
    static var alle: Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }

    static func isBookmarked(_ transactionId: String) -> Bool {
        let bookmarks = UserDefaults.standard.stringArray(forKey: key) ?? []
        return bookmarks.contains(transactionId)
    }

    /// Ist diese Buchung gemerkt — unter dem heutigen **oder** dem alten Schlüssel?
    ///
    /// Bis 2.0.7 hingen Sparmarken an `stableIdentifierAusBankdaten`. Seit dem Umstieg auf
    /// den Datenbankschlüssel wäre alles Gespeicherte sonst unsichtbar geworden. Neue
    /// Marken entstehen nur noch unter dem neuen Schlüssel; die alten bleiben lesbar und
    /// lassen sich abwählen.
    static func isBookmarked(_ transaction: TransactionsResponse.Transaction) -> Bool {
        let bookmarks = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        return bookmarks.contains(transaction.stableIdentifier)
            || bookmarks.contains(transaction.stableIdentifierAusBankdaten)
    }

    static func toggle(_ transactionId: String) {
        var bookmarks = UserDefaults.standard.stringArray(forKey: key) ?? []
        if let index = bookmarks.firstIndex(of: transactionId) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.append(transactionId)
        }
        UserDefaults.standard.set(bookmarks, forKey: key)
    }

    /// Umschalten über beide Schreibweisen: Beim Abwählen muss auch eine alte Marke
    /// verschwinden, sonst ließe sie sich nicht loswerden.
    static func toggle(_ transaction: TransactionsResponse.Transaction) {
        var bookmarks = UserDefaults.standard.stringArray(forKey: key) ?? []
        let neu = transaction.stableIdentifier
        let alt = transaction.stableIdentifierAusBankdaten
        if bookmarks.contains(neu) || bookmarks.contains(alt) {
            bookmarks.removeAll { $0 == neu || $0 == alt }
        } else {
            bookmarks.append(neu)
        }
        UserDefaults.standard.set(bookmarks, forKey: key)
    }

}

// MARK: - Transaction Detail View

struct TransactionDetailView: View {
    let transaction: TransactionsResponse.Transaction
    var bankId: String = "primary"
    var initialUserNote: String? = nil
    var isUnread: Bool = false
    var hasReminder: Bool = false
    var reminderId: String? = nil
    var onEnrichmentChanged: (() -> Void)? = nil

    // Local mutable state mirroring enrichment props — updated optimistically on user action
    @State private var localIsUnread: Bool = false
    @State private var localHasReminder: Bool = false
    @State private var localReminderId: String? = nil
    @State private var showReminderPicker: Bool = false
    @State private var reminderPickerDate: Date = {
        var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        c.day = (c.day ?? 1) + 1; c.hour = 9; c.minute = 0
        return Calendar.current.date(from: c) ?? Date()
    }()

    @AppStorage(MerchantResolver.pipelineEnabledKey) private var effectiveMerchantPipelineEnabled: Bool = true
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var logoService = MerchantLogoService.shared
    @Environment(\.displayScale) private var displayScale
    @State private var customLogo: NSImage? = nil
    @State private var isLogoDropTargeted: Bool = false
    @State private var isSavingsBookmarked: Bool = false
    /// Wann die App an die erwartete Erstattung erinnert.
    @State private var erinnertAm: Date?
    @State private var displayedMerchantInput: String = ""
    /// `nil`: keine Kartenzahlung, also kein Stift.
    @State private var haendlerlage: Haendlernamen.Lage?
    @State private var zeigtHaendlerEditor = false
    @State private var rulePatternInput: String = ""
    @State private var rulePatternScope: MerchantUserRule.MatchScope = .verwendungszweck
    @State private var merchantEditStatus: String = ""
    @State private var isApplyingMerchantChange: Bool = false
    @State private var selectedCategory: TransactionCategory = .sonstiges
    @State private var hasCategoryOverride: Bool = false
    /// Was gerade gilt. `transaction` hält noch den Stand vor dem Öffnen.
    @State private var geltendeKategorie: TransactionCategory?
    @State private var beleg: Kategoriebeleg = .erkannt
    /// Setzt eine Regel die Kategorie, gilt eine Wahl hier nur für diese Buchung.
    @State private var regel: AssignmentRule?
    /// `false`, wenn sich die Buchung keinem Händler zuordnen lässt.
    @State private var hatHaendler = false
    /// Gilt die nächste Wahl für alle Buchungen des Händlers?
    @State private var fuerAlle = true
    /// Was für den Händler gemerkt war, bevor sich hier etwas änderte.
    @State private var gemerktVorher: TransactionCategory?
    @State private var categoryEditStatus: String = ""
    @State private var categorySelectionReady: Bool = false
    @State private var recurringMark: String = ""
    /// Die Umsatzliste erfährt eine geänderte Kategorie erst beim Schließen. Ihre
    /// Meldung baut die Liste neu auf (`.id(themeRevision)`), und mit der Zeile ging
    /// das offene Detailfenster zu (gemeldet am 28.11.2026).
    @State private var kategorieGeaendert = false
    /// Auch andere Buchungen ordnen sich dann neu ein.
    @State private var andereBetroffen = false
    @State private var recurringStatus: String = ""
    @State private var showRulesManager: Bool = false
    // Enrichment state
    @State private var noteText: String = ""
    @State private var isSavingNote: Bool = false
    @State private var noteStatus: String = ""
    @State private var attachments: [AttachmentInfo] = []
    @State private var isDroppingFile: Bool = false
    @State private var attachmentError: String = ""
    @State private var isLoadingAttachments: Bool = false
    
    private static let inputDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let outputDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy"
        return formatter
    }()

    private func formatDate(_ dateStr: String?) -> String {
        guard let dateStr = dateStr else { return "–" }
        guard let date = Self.inputDateFormatter.date(from: dateStr) else { return dateStr }
        return Self.outputDateFormatter.string(from: date)
    }
    
    private func formatAmount() -> String {
        guard let amount = transaction.amount else { return "–" }
        let value = AmountParser.parse(amount.amount)
        let nf = NumberFormatter()
        nf.locale = Locale(identifier: "de_DE")
        nf.numberStyle = .currency
        nf.currencyCode = amount.currency
        return nf.string(from: NSNumber(value: value)) ?? "\(amount.amount) \(amount.currency)"
    }
    
    private var amountColor: Color {
        guard let amount = transaction.amount else { return .primary }
        let value = AmountParser.parse(amount.amount)
        return value < 0 ? Color(NSColor.systemRed) : Color(NSColor.systemGreen)
    }
    
    private var isOutgoing: Bool {
        guard let amount = transaction.amount else { return true }
        let value = AmountParser.parse(amount.amount)
        return value < 0
    }

    private var counterpartyName: String {
        if let eigener = Haendlernamen.name(transaction) { return eigener }
        if effectiveMerchantPipelineEnabled {
            let merchant = MerchantResolver.anzeigeName(transaction)
            if !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return merchant
            }
        }
        return isOutgoing
            ? (transaction.creditor?.name ?? transaction.debtor?.name ?? "–")
            : (transaction.debtor?.name ?? transaction.creditor?.name ?? "–")
    }

    /// Der Schlüssel, unter dem Notizen, Belege, Flags und Erinnerungen dieser Buchung
    /// liegen.
    ///
    /// Zuerst der Schlüssel der Datenbankzeile. Die Neuberechnung darunter gilt nur für
    /// Buchungen, die noch nicht aus der Datenbank kommen — sonst träfe sie bei zwei
    /// gleichen Buchungen immer die erste, und alles, was an der zweiten hängt, wäre
    /// unerreichbar.
    private var txFingerprint: String {
        transaction.anreicherungsSchluessel
    }

    private var txSlotId: String {
        transaction.slotId ?? TransactionsDatabase.activeSlotId
    }

    /// Demo-Daten sind erfunden, dort gibt es nichts zu merken.
    private func haendlerlageLesen() { haendlerlage = bankId == "primary" ? Haendlernamen.lage(transaction) : nil }

    private var empfaengerText: String {
        [transaction.creditor?.name, transaction.debtor?.name]
            .compactMap { $0 }.joined(separator: " ")
    }

    private var verwendungszweckText: String {
        ((transaction.remittanceInformation ?? []) + [transaction.additionalInformation])
            .compactMap { $0 }.joined(separator: " ")
    }

    private var normalizedMerchant: String {
        MerchantResolver.resolve(transaction: transaction).normalizedMerchant
    }

    private var logoKey: String {
        logoService.effectiveLogoKey(
            normalizedMerchant: normalizedMerchant,
            empfaenger: empfaengerText,
            verwendungszweck: verwendungszweckText
        )
    }

    private var merchantLogo: NSImage? {
        // 48 pt, in exakter Pixelzahl gerechnet — siehe `Logoskalierung`.
        logoService.anzeigebild(for: logoKey, kante: 48, skala: displayScale)
    }

    /// Anzeige-Logo: Custom (Händler-weit) > Service-Cache > nil (→ Kategorie-Icon)
    private var displayLogo: NSImage? { merchantLogo }

    private var hasCustomLogo: Bool { logoService.hasCustomLogo(forKey: logoKey) }

    private func loadCustomLogo() {
        // Merchant custom logos are loaded into MerchantLogoService at startup.
        // Per-txId legacy entries are kept for backward compat but no longer primary.
        let txId = txFingerprint
        Task.detached {
            guard let data = TransactionsDatabase.loadCustomLogo(txId: txId) else { return }
            // Migrate old per-txId logo to merchant-wide storage if not yet done
            let key = await MainActor.run { self.logoKey }
            if !TransactionsDatabase.loadAllMerchantCustomLogos().keys.contains(key) {
                await MainActor.run {
                    MerchantLogoService.shared.setCustomLogo(data: data, forKey: key)
                }
            }
        }
    }

    private func applyLogoURL(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        // Save merchant-wide (all transactions of this merchant get the logo)
        MerchantLogoService.shared.setCustomLogo(data: data, forKey: logoKey)
        // Keep per-txId entry for backward compat
        let txId = txFingerprint
        Task.detached { TransactionsDatabase.saveCustomLogo(txId: txId, data: data) }
    }

    private func deleteCustomLogo() {
        MerchantLogoService.shared.removeCustomLogo(forKey: logoKey)
        let txId = txFingerprint
        Task.detached { TransactionsDatabase.deleteCustomLogo(txId: txId) }
    }

    private func openLogoPicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .svg, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Logo für diesen Händler auswählen (gilt für alle Buchungen)"
        if panel.runModal() == .OK, let url = panel.url {
            applyLogoURL(url)
        }
    }

    private func handleLogoDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in applyLogoURL(url) }
                }
                return true
            }
        }
        return false
    }

    private func initializeCategorySelectionIfNeeded() {
        guard !categorySelectionReady else { return }
        kategorieLesen()
        regel = AssignmentRules.ersteRegel(for: transaction)
        hatHaendler = TransactionCategorizer.haendlerschluessel(transaction) != nil
        gemerktVorher = TransactionCategorizer.gemerkt(transaction)
        fuerAlle = !hasCategoryOverride
        recurringMark = Self.markierung(RecurringAssignments.current().assignment(for: recurringKey))
        categorySelectionReady = true
    }

    /// Mit dem Konto: Wahl und Regel hängen daran, und vom Abruf kommt keins mit.
    private var buchung: TransactionsResponse.Transaction {
        var tx = transaction
        tx.slotId = txSlotId
        return tx
    }

    private func kategorieLesen() {
        let e = TransactionCategorizer.einordnung(buchung)
        (selectedCategory, geltendeKategorie, beleg) = (e.kategorie, e.kategorie, e.beleg)
        hasCategoryOverride = TransactionCategorizer.hasOverride(txID: txFingerprint, slotId: txSlotId)
    }

    /// Führt eine Änderung aus und schreibt sie in die Zeile dieser Buchung. Alle anderen folgen beim Schließen.
    private func aendere(_ tat: (TransactionsResponse.Transaction) -> Void) {
        let vorher = TransactionCategorizer.gemerkt(buchung)
        tat(buchung)
        if TransactionCategorizer.gemerkt(buchung) != vorher { andereBetroffen = true }
        kategorieLesen()
        kategorieGeaendert = true
        categoryEditStatus = ""
        Task.detached { [txID = txFingerprint, konto = txSlotId, name = selectedCategory.displayName] in
            do {
                try TransactionsDatabase.updateKategorie(txID: txID, slotId: konto, kategorie: name)
            } catch {
                await MainActor.run { categoryEditStatus = "Kategorie konnte nicht gespeichert werden: \(error.localizedDescription)" }
            }
        }
    }

    private var giltFuerAlle: Bool { fuerAlle && hatHaendler && regel == nil }

    private func waehle(_ kategorie: TransactionCategory, vorher: TransactionCategory?) {
        aendere { TransactionCategorizer.waehle(kategorie, fuer: $0, immer: giltFuerAlle, vorher: vorher) }
    }

    private func applyCategorySelection(_ newCategory: TransactionCategory) {
        // Nichts tun, wenn nichts anders ist.
        //
        // **Warum das hier stehen muss.** `onAppear` setzt `selectedCategory` von
        // seinem Vorgabewert `.sonstiges` auf die wirkliche Kategorie der Buchung.
        // `onChange` feuert danach, und die Sperre `categorySelectionReady` ist zu
        // diesem Zeitpunkt längst `true` — das bloße **Öffnen** der Detailansicht
        // schrieb also einen Kategorie-Override und meldete
        // `TransactionCategoriesChanged`. Die Umsatzliste zeichnet darauf komplett
        // neu (`.id(themeRevision)`), die Zeile ist danach eine andere Ansicht, ihr
        // `showDetail` steht wieder auf `false` — und das Fenster schloss sich
        // sofort wieder. Gemeldet am 11.11.2026.
        //
        // Der stille Teil war der schlimmere: Jede angesehene Buchung bekam eine
        // **manuell gesetzte** Kategorie, die keine automatische Verbesserung mehr
        // überschreibt. Ansehen ist keine Entscheidung.
        guard newCategory != geltendeKategorie else { return }
        waehle(newCategory, vorher: gemerktVorher)
    }

    private func setzeFuerAlle(_ an: Bool) {
        fuerAlle = an
        // Gilt noch die Automatik, sagt der Haken nur, was die nächste Wahl trifft.
        guard hasCategoryOverride || beleg == .gemerkt else { return }
        // Stand dieselbe Kategorie schon vorher beim Händler, soll sie dort jetzt weg. Sonst täte der Haken nichts.
        waehle(selectedCategory, vorher: gemerktVorher == selectedCategory ? nil : gemerktVorher)
    }

    private func zuruecksetzen() {
        if !hasCategoryOverride { gemerktVorher = nil }
        aendere { TransactionCategorizer.zurueck($0) }
        fuerAlle = true
    }

    /// Die Kategorie, die gerade nur hier gilt, setzt künftig die Regel.
    private func regelAendern() {
        guard var neu = regel else { return }
        neu.setCategory = selectedCategory
        regel = neu
        andereBetroffen = true
        aendere { [neu] in
            AssignmentRules.update(neu)
            TransactionCategorizer.zurueck($0)
        }
        categoryEditStatus = "Regel geändert."
    }

    private func applyMerchantChange(successMessage: String) {
        isApplyingMerchantChange = true
        merchantEditStatus = "Aktualisiere gespeicherte Umsätze..."

        Task.detached {
            do {
                try TransactionsDatabase.refreshEffectiveMerchantData()
                NotificationCenter.default.post(name: Notification.Name("MerchantRulesChanged"), object: nil)
                let refreshedMerchant = MerchantResolver.resolve(transaction: transaction).effectiveMerchant
                await MainActor.run {
                    displayedMerchantInput = refreshedMerchant
                    haendlerlageLesen()
                    merchantEditStatus = successMessage
                    isApplyingMerchantChange = false
                }
            } catch {
                await MainActor.run {
                    merchantEditStatus = "Aktualisierung fehlgeschlagen: \(error.localizedDescription)"
                    isApplyingMerchantChange = false
                }
            }
        }
    }

    private func saveSingleOverride() {
        let merchant = displayedMerchantInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !merchant.isEmpty else {
            merchantEditStatus = "Bitte einen Empfänger angeben."
            return
        }
        MerchantResolver.saveOverride(txID: txFingerprint, slotId: txSlotId, merchant: merchant)
        applyMerchantChange(successMessage: "Korrektur für diese Buchung gespeichert.")
    }

    private func saveRule() {
        let merchant = displayedMerchantInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = rulePatternInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !merchant.isEmpty else {
            merchantEditStatus = "Bitte einen Empfänger angeben."
            return
        }
        guard !pattern.isEmpty else {
            merchantEditStatus = "Bitte ein Suchmuster für die Regel angeben."
            return
        }
        guard merchant.caseInsensitiveCompare(MerchantResolver.unknownMerchant) != .orderedSame else {
            merchantEditStatus = "\u{201E}Unbekannt\u{201C} ist kein Name – bitte den Empfänger eintragen."
            return
        }
        guard MerchantResolver.saveRule(pattern: pattern, merchant: merchant, scope: rulePatternScope, matchType: .contains) != nil else {
            merchantEditStatus = "Regel konnte nicht gespeichert werden."
            return
        }
        let scopeLabel = ruleScopeLabel(rulePatternScope)
        applyMerchantChange(successMessage: "Regel gespeichert (\(scopeLabel)) und auf Umsätze angewendet.")
    }

    private func ruleScopeLabel(_ scope: MerchantUserRule.MatchScope) -> String {
        switch scope {
        case .searchText:        return "Volltext"
        case .empfaenger:        return "Empfänger"
        case .verwendungszweck:  return "Verwendungszweck"
        case .endToEndId:        return "End-to-End-ID"
        }
    }

    // MARK: - Wiederkehrend markieren

    /// Kanonischer Recurring-Key dieser Buchung (gleiche Merchant-Basis wie beide Engines).
    private var recurringKey: String { FixedCostsAnalyzer.merchantName(for: transaction) }

    static let keinAbo = "__kein_abo"

    /// Die Markierung des Händlers, wie der Picker sie zeigt: Reiter, „Kein Abo" oder leer.
    static func markierung(_ a: RecurringAssignment) -> String {
        switch a.state {
        case .excluded:  return keinAbo
        case .confirmed: return a.tab ?? ""
        case .neutral:   return ""
        }
    }

    private func setRecurringMark(_ wert: String) {
        guard wert != recurringMark else { return }
        recurringMark = wert
        RecurringAssignments.current().setting(recurringKey) { a in
            switch wert {
            case "":           a.state = .neutral;   a.tab = nil
            case Self.keinAbo: a.state = .excluded;  a.tab = nil
            default:           a.state = .confirmed; a.tab = wert
            }
        }.save()
        switch wert {
        case "":           recurringStatus = "Wieder automatisch erkannt."
        case Self.keinAbo: recurringStatus = "Kein Abo, keine Fixkosten."
        default:           recurringStatus = "Unter \(wert) eingetragen."
        }
    }

    private func removeSingleOverride() {
        let removedOverride = MerchantResolver.removeOverride(txID: txFingerprint, slotId: txSlotId)
        if removedOverride {
            applyMerchantChange(successMessage: "Buchungs-Override entfernt.")
            return
        }

        merchantEditStatus = MerchantResolver.firstMatchingRule(transaction) == nil
            ? "Für diese Buchung ist kein Override gespeichert."
            : "Der Name kommt aus einer Händler-Regel für alle Buchungen. Du findest sie unter „Regeln verwalten“."
    }
    
    private func saveNote() {
        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        isSavingNote = true
        let capturedTxID = txFingerprint
        let capturedSlotId = txSlotId
        let capturedBankId = bankId
        Task.detached {
            try? TransactionsDatabase.saveNote(txID: capturedTxID, slotId: capturedSlotId, note: trimmed.isEmpty ? nil : trimmed, bankId: capturedBankId)
            await MainActor.run {
                isSavingNote = false
                noteStatus = trimmed.isEmpty ? "Notiz gelöscht." : "Notiz gespeichert."
                onEnrichmentChanged?()
            }
        }
    }

    private func loadAttachments() {
        isLoadingAttachments = true
        let capturedTxID = txFingerprint
        let capturedSlotId = txSlotId
        let capturedBankId = bankId
        Task.detached {
            let atts = (try? TransactionsDatabase.loadAttachments(txID: capturedTxID, slotId: capturedSlotId, bankId: capturedBankId)) ?? []
            await MainActor.run {
                attachments = atts
                isLoadingAttachments = false
            }
        }
    }

    private func deleteAttachment(_ att: AttachmentInfo) {
        let capturedTxID = txFingerprint
        let capturedSlotId = txSlotId
        let capturedBankId = bankId
        Task.detached {
            try? TransactionsDatabase.deleteAttachment(id: att.id, txID: capturedTxID, slotId: capturedSlotId, bankId: capturedBankId)
            await MainActor.run {
                attachments.removeAll { $0.id == att.id }
                onEnrichmentChanged?()
            }
        }
    }

    private func openAttachment(_ att: AttachmentInfo) {
        guard let fileURL = try? TransactionsDatabase.resolveAttachmentURL(txID: txFingerprint, slotId: txSlotId, bankId: bankId, filename: att.filename) else { return }
        NSWorkspace.shared.open(fileURL)
    }

    private func openAttachmentFolder() {
        guard let dir = try? TransactionsDatabase.attachmentsDirectory(txID: txFingerprint, slotId: txSlotId, bankId: bankId) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard attachments.count < 3 else {
            attachmentError = "Maximal 3 Anhänge pro Buchung erlaubt."
            return false
        }
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in
                        do {
                            let att = try TransactionsDatabase.addAttachment(txID: txFingerprint, slotId: txSlotId, bankId: bankId, sourceURL: url)
                            attachments.append(att)
                            attachmentError = ""
                            onEnrichmentChanged?()
                        } catch {
                            attachmentError = error.localizedDescription
                        }
                    }
                }
                handled = true
                if attachments.count >= 3 { break }
            }
        }
        return handled
    }

    nonisolated static func formatPurposeCode(_ code: String?) -> String {
        guard let code = code else { return "–" }
        // Common PSD2 purpose codes
        let codes: [String: String] = [
            "RINP": "Dauerauftrag",
            "SALA": "Gehalt",
            "PENS": "Rente",
            "SSBE": "Sozialleistung",
            "TAXS": "Steuer",
            "VATX": "Mehrwertsteuer",
            "GOVT": "Behördenzahlung",
            "LOAN": "Darlehen",
            "RENT": "Miete",
            "SUPP": "Lieferant",
            "CASH": "Bargeld",
            "CCRD": "Kreditkarte",
            "DCRD": "Debitkarte",
            "OTHR": "Sonstiges"
        ]
        return codes[code] ?? code
    }
    
    private func erinnerungLesen() {
        erinnertAm = Erstattungswunsch.alle[Erstattungswunsch.schluessel(transaction)].map(Erstattungswunsch.erinnern)
    }

    private func formatDate(_ d: Date) -> String { Self.outputDateFormatter.string(from: d) }

    /// Eine Zeile zum An- und Abwählen, nur für Ausgaben.
    private func merkknopf(_ titel: String, _ dazu: String, symbol: String, an: Bool, _ aktion: @escaping () -> Void) -> some View {
        Button(action: aktion) {
            HStack(spacing: 12) {
                Image(systemName: an ? symbol + ".fill" : symbol)
                    .font(.system(size: 18))
                    .foregroundColor(an ? .cyan : .secondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(titel)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.primary)
                    Text(dazu)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Spacer()

                if an {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.cyan)
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(an ? Color.cyan.opacity(0.1) : Color.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(an ? Color.cyan.opacity(0.3) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityAddTraits(an ? .isSelected : [])
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Buchungsdetails")
                    .font(.system(size: 20, weight: .bold))
                Spacer()
                // Unread indicator — always visible, toggleable
                Button(action: { toggleUnread() }) {
                    Image(systemName: localIsUnread ? "circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundColor(localIsUnread ? .accentColor : .secondary.opacity(0.5))
                }
                .buttonStyle(PlainButtonStyle())
                .help(localIsUnread ? "Als gelesen markieren" : "Als ungelesen markieren")
                // Reminder indicator
                Button(action: {
                    if localHasReminder {
                        removeDetailReminder()
                    } else {
                        showReminderPicker = true
                    }
                }) {
                    Image(systemName: localHasReminder ? "bell.fill" : "bell")
                        .font(.system(size: 16))
                        .foregroundColor(localHasReminder ? .orange : .secondary)
                }
                .buttonStyle(PlainButtonStyle())
                .help(localHasReminder ? "Erinnerung entfernen" : "Erinnerung setzen")
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 16)
            
            ScrollView {
                VStack(spacing: 16) {
                    // Betrag-Kachel mit Logo / Kategorie-Icon
                    HStack(spacing: 16) {
                        // Logo-Bereich: Klick = Dateiauswahl, Drag & Drop = eigenes Logo.
                        // Button statt .onTapGesture — letzteres hat in einer ScrollView
                        // bei manchen Layout-Konstellationen flackernde Hit-Tests; Button
                        // mit .contentShape(Rectangle()) ist die robuste macOS-Variante.
                        Button(action: { openLogoPicker() }) {
                            ZStack {
                                if let logo = displayLogo {
                                    Image(nsImage: logo)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 48, height: 48)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        .shadow(color: .black.opacity(0.15), radius: 3, x: 0, y: 2)
                                } else {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color.secondary.opacity(0.12))
                                        .frame(width: 48, height: 48)
                                        .overlay(
                                            Image(systemName: selectedCategory.icon)
                                                .font(.system(size: 22))
                                                .foregroundColor(.secondary)
                                        )
                                }
                                // Drop-Highlight
                                if isLogoDropTargeted {
                                    RoundedRectangle(cornerRadius: 12)
                                        .strokeBorder(Color.accentColor, lineWidth: 2)
                                        .frame(width: 48, height: 48)
                                        .background(
                                            RoundedRectangle(cornerRadius: 12)
                                                .fill(Color.accentColor.opacity(0.15))
                                        )
                                }
                            }
                            .frame(width: 48, height: 48)
                            .contentShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help("Klick oder Drag & Drop für eigenes Logo")
                        .onDrop(of: ["public.file-url"], isTargeted: $isLogoDropTargeted) { providers in
                            handleLogoDrop(providers)
                        }
                        .overlay(alignment: .topTrailing) {
                            if hasCustomLogo {
                                Button(action: { deleteCustomLogo() }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 14))
                                        .foregroundColor(.white)
                                        .background(Circle().fill(Color.sbRedStrong).padding(2))
                                }
                                .buttonStyle(PlainButtonStyle())
                                .offset(x: 6, y: -6)
                                .help("Benutzerdefiniertes Logo löschen")
                            }
                        }

                        Text(formatAmount())
                            .font(.system(size: 36, weight: .bold))
                            .foregroundColor(amountColor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.cardBackground)
                    )
                    .onAppear {
                        MerchantLogoService.shared.preload(normalizedMerchant: logoKey)
                        loadCustomLogo()
                    }
                    
                    // Details Card
                    VStack(alignment: .leading, spacing: 16) {
                        // 1) Begünstigter/Zahlungspflichtiger (komplett)
                        // Bei Ausgabe: creditor ist Empfänger, bei Eingang: debtor ist Absender
                        HStack(alignment: .top) {
                            DetailRow(
                                label: isOutgoing ? "Begünstigter" : "Zahlungspflichtiger",
                                value: haendlerlage?.name ?? counterpartyName
                            )
                            if haendlerlage != nil {
                                Spacer()
                                Button("Händlernamen ändern", systemImage: "pencil") { zeigtHaendlerEditor = true }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                                    .help("Händlernamen ändern")
                            }
                        }
                        
                        Divider()
                        
                        // 2) Buchungstag und Valutadatum
                        HStack(spacing: 20) {
                            DetailColumn(label: "Buchungstag", value: formatDate(transaction.bookingDate))
                            DetailColumn(label: "Valutadatum", value: formatDate(transaction.valueDate))
                        }
                        
                        Divider()
                        
                        // 3) Verwendungszweck
                        DetailRow(
                            label: "Verwendungszweck",
                            value: (transaction.remittanceInformation ?? []).joined(separator: " ")
                        )
                        
                        Divider()
                        
                        // 4) Buchungstext — in voller Breite. Die Kategorie stand
                        // hier ein zweites Mal und nahm ihm den Platz; geändert wird
                        // sie jetzt dort, wo sie hingehört: in ihrer eigenen Karte.
                        DetailRow(
                            label: "Buchungstext",
                            value: transaction.additionalInformation ?? "–"
                        )

                        if let purposeCode = transaction.purposeCode,
                           !purposeCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Bankcode: \(Self.formatPurposeCode(purposeCode))")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }

                        if let feld = Wero.fundstelle(transaction) {
                            Text(L10n.t("Bezahlt mit Wero · Fundstelle: \(feld.name)",
                                        "Paid with Wero · found in: \(feld.name)"))
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                        
                        Divider()
                        
                        // 5) IBAN und BIC (SWIFT-Code)
                        // Bei Ausgabe: creditor (Empfänger), bei Eingang: debtor (Absender)
                        // IBAN in voller Breite und einzeilig — in der halben Spalte brach
                        // sie um und ließ sich nur markieren, nicht kopieren. Der leere
                        // String statt „—" sorgt dafür, dass ohne IBAN kein Kopierknopf steht.
                        DetailRow(
                            label: "IBAN",
                            value: isOutgoing
                                ? (transaction.creditor?.iban ?? transaction.debtor?.iban ?? "")
                                : (transaction.debtor?.iban ?? transaction.creditor?.iban ?? ""),
                            singleLine: true
                        )
                        DetailRow(
                            label: "BIC (SWIFT)",
                            value: isOutgoing
                                ? (transaction.creditor?.bic ?? transaction.debtor?.bic ?? "")
                                : (transaction.debtor?.bic ?? transaction.creditor?.bic ?? ""),
                            singleLine: true
                        )

                        Divider()

                        // Eingeklappt: Wer wissen will, woher ein Name kommt, sieht hier,
                        // was die Bank wirklich geliefert hat (Wunsch vom 27.11.2026).
                        DisclosureGroup {
                            Text(transaction.rohdatensatz)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 6)
                        } label: {
                            HStack(spacing: 6) {
                                Text(L10n.t("Rohdatensatz", "Raw record"))
                                KopierKnopf(text: transaction.rohdatensatz)
                            }
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.cardBackground)
                    )

                    // Kategorie und Abo-Zuordnung in einer Karte, je eine Zeile mit
                    // Bezeichnung links und Auswahl rechts (überarbeitet am 28.11.2026).
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Text("Kategorie")
                                .font(.system(size: 13))
                            // Der Weg zu den eigenen Kategorien — dort, wo man
                            // kategorisiert. Ein Menü kann keinen Eintrag mit Aktion
                            // tragen, also steht er daneben.
                            Button {
                                dismiss()
                                NotificationCenter.default.post(
                                    name: .kategorienVerwalten, object: nil)
                            } label: {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(.secondary)
                            .help(L10n.t("Eigene Kategorien anlegen und umbenennen",
                                         "Add and rename your own categories"))
                            .accessibilityLabel(Text(L10n.t(
                                "Eigene Kategorien verwalten",
                                "Manage your own categories")))
                            Spacer()
                            if beleg.fraglich {
                                let hinweis = L10n.t("Die App ist sich nicht sicher", "The app is not sure")
                                Image(systemName: "questionmark.circle")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                    .help(hinweis)
                                    .accessibilityLabel(Text(hinweis))
                            }
                            Picker("", selection: $selectedCategory) {
                                ForEach(TransactionCategory.allCases, id: \.self) { category in
                                    Label(category.displayName, systemImage: category.icon)
                                        .tag(category)
                                }
                            }
                            .pickerStyle(MenuPickerStyle())
                            .labelsHidden()
                            .fixedSize()
                        }

                        reichweiteDerWahl

                        if !categoryEditStatus.isEmpty {
                            Text(categoryEditStatus)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }

                        Divider()

                        HStack(spacing: 8) {
                            Text("Abos & Verträge")
                                .font(.system(size: 13))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { recurringMark },
                                set: setRecurringMark
                            )) {
                                Text("Automatisch").tag("")
                                Text("Abo").tag(SubscriptionTab.abos.rawValue)
                                Text("Vertrag").tag(SubscriptionTab.vertraege.rawValue)
                                Text("Sparen").tag(SubscriptionTab.sparen.rawValue)
                                Text("Verbindlichkeit").tag(SubscriptionTab.verbindlichkeiten.rawValue)
                                Divider()
                                Text("Kein Abo").tag(Self.keinAbo)
                            }
                            .pickerStyle(MenuPickerStyle())
                            .labelsHidden()
                            .fixedSize()
                        }

                        HStack(alignment: .firstTextBaseline) {
                            Text(recurringStatus.isEmpty
                                 ? "Gilt für alle Buchungen dieses Händlers."
                                 : recurringStatus)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("Regeln verwalten…") { showRulesManager = true }
                                .buttonStyle(.plain)
                                .font(.system(size: 12))
                                .foregroundColor(.sbBlueMid)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.cardBackground)
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        Text(haendlerlage == nil ? "Angezeigter Empfänger" : "Regel für alle Konten")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.secondary)

                        TextField("Empfänger", text: $displayedMerchantInput)
                            .textFieldStyle(RoundedBorderTextFieldStyle())

                        HStack(spacing: 8) {
                            TextField("Regel-Pattern (contains)", text: $rulePatternInput)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .disabled(!effectiveMerchantPipelineEnabled)
                            Picker("", selection: $rulePatternScope) {
                                Text("Verwendungszweck").tag(MerchantUserRule.MatchScope.verwendungszweck)
                                Text("Empfänger").tag(MerchantUserRule.MatchScope.empfaenger)
                                Text("End-to-End-ID").tag(MerchantUserRule.MatchScope.endToEndId)
                                Text("Volltext").tag(MerchantUserRule.MatchScope.searchText)
                            }
                            .labelsHidden()
                            .frame(width: 150)
                            .disabled(!effectiveMerchantPipelineEnabled)
                        }

                        HStack(spacing: 8) {
                            // Bei Kartenzahlungen macht das der Stift, ohne Kategorie und Abos zu berühren.
                            if haendlerlage == nil {
                                Button("Nur diese Buchung korrigieren") {
                                    saveSingleOverride()
                                }
                                .buttonStyle(.borderedProminent)
                            }

                            Button("Als Regel speichern") {
                                saveRule()
                            }
                            .buttonStyle(.bordered)
                            .disabled(!effectiveMerchantPipelineEnabled)

                            Button("Override entfernen") {
                                removeSingleOverride()
                            }
                            .buttonStyle(.bordered)
                        }

                        if isApplyingMerchantChange {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Wende Änderungen an...")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }

                        if !merchantEditStatus.isEmpty {
                            Text(merchantEditStatus)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }

                        if !effectiveMerchantPipelineEnabled {
                            Text("Hinweis: Die Intermediär-Auflösung ist deaktiviert. Regeln werden erst im aktivierten Modus angewendet.")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.cardBackground)
                    )
                    
                    // Notiz
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "pencil.line")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Text("Notiz")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.secondary)
                            Spacer()
                            if isSavingNote {
                                ProgressView().controlSize(.small)
                            }
                        }

                        TextEditor(text: $noteText)
                            .font(.system(size: 13))
                            .frame(minHeight: 60, maxHeight: 120)
                            .scrollContentBackground(.hidden)
                            .background(Color(NSColor.textBackgroundColor).opacity(0.5))
                            .cornerRadius(6)

                        HStack {
                            if !noteStatus.isEmpty {
                                Text(noteStatus)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Speichern") { saveNote() }
                                .buttonStyle(.borderedProminent)
                                .disabled(isSavingNote)
                        }
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardBackground))

                    // Anhänge
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "paperclip")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Text("Anhänge")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("\(attachments.count)/3")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            if !attachments.isEmpty {
                                Button(action: openAttachmentFolder) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 12))
                                }
                                .buttonStyle(PlainButtonStyle())
                                .foregroundColor(.secondary)
                                .help("Anhang-Ordner öffnen")
                            }
                        }

                        if attachments.isEmpty && !isLoadingAttachments {
                            Text("Datei hierher ziehen (PDF, Bild) – max. 3 Dateien, 3 MB")
                                .font(.system(size: 12))
                                .foregroundColor(Color(NSColor.placeholderTextColor))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .multilineTextAlignment(.center)
                        } else {
                            ForEach(attachments) { att in
                                HStack(spacing: 8) {
                                    Image(systemName: att.mimeType == "application/pdf" ? "doc.fill" : "photo.fill")
                                        .font(.system(size: 14))
                                        .foregroundColor(.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(att.filename)
                                            .font(.system(size: 12))
                                            .lineLimit(1)
                                        Text(ByteCountFormatter.string(fromByteCount: att.fileSize, countStyle: .file))
                                            .font(.system(size: 10))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button(action: { openAttachment(att) }) {
                                        Image(systemName: "eye")
                                            .font(.system(size: 12))
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                    .foregroundColor(.secondary)
                                    Button(action: { deleteAttachment(att) }) {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12))
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                    .foregroundColor(Color(NSColor.systemRed))
                                }
                                .padding(.vertical, 4)
                            }
                        }

                        if !attachmentError.isEmpty {
                            Text(attachmentError)
                                .font(.system(size: 11))
                                .foregroundColor(Color(NSColor.systemOrange))
                        }
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(isDroppingFile ? Color.themeAccent.opacity(0.08) : Color.cardBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(isDroppingFile ? Color.themeAccent : Color.clear, lineWidth: 1.5)
                            )
                    )
                    .onDrop(of: ["public.file-url"], isTargeted: $isDroppingFile, perform: handleDrop)

                    if isOutgoing {
                        if !transaction.istVorgemerkt {
                            merkknopf(L10n.t("Erstattung erwartet", "Refund expected"),
                                      erinnertAm.map { L10n.t("Kommt bis \(formatDate($0)) kein Geld, erinnert dich die Glocke",
                                                              "If no money arrives by \(formatDate($0)), the bell reminds you") }
                                          ?? L10n.t("Zum Beispiel nach einer Rücksendung", "For example after returning something"),
                                      symbol: "shippingbox", an: erinnertAm != nil) {
                                Erstattungswunsch.setze(transaction, erinnertAm == nil)
                                erinnerungLesen()
                            }
                        }
                        merkknopf(isSavingsBookmarked ? "Als Sparrate markiert" : "Als Sparrate markieren", "Zählt als Gespartes, nicht als Ausgabe",
                                  symbol: "bookmark", an: isSavingsBookmarked) {
                            SavingsBookmarks.toggle(transaction)
                            isSavingsBookmarked.toggle()
                            NotificationCenter.default.post(name: Eigenkategorien.aenderungsmeldung, object: nil)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .frame(width: 420, height: 560)
        .background(Color.panelBackground)
        .onAppear {
            // Sync local enrichment state from passed props
            localIsUnread = isUnread
            localHasReminder = hasReminder
            localReminderId = reminderId
            isSavingsBookmarked = SavingsBookmarks.isBookmarked(transaction)
            erinnerungLesen()
            displayedMerchantInput = counterpartyName
            haendlerlageLesen()
            // Muster UND Bereich vorbelegen. Nur das Muster zu setzen half nicht: Der
            // Bereich stand fest auf „Verwendungszweck", während der Rückfall den
            // Empfängernamen vorschlägt — die Regel hätte nie getroffen.
            let vorschlag = MerchantResolver.regelVorschlag(fuer: transaction)
            rulePatternInput = vorschlag.muster
            rulePatternScope = vorschlag.bereich
            initializeCategorySelectionIfNeeded()
            noteText = initialUserNote ?? ""
            loadAttachments()
        }
        .onReceive(NotificationCenter.default.publisher(for: .haendlernamenGeaendert)) { _ in
            haendlerlageLesen()
        }
        .onChange(of: selectedCategory) { newCategory in
            guard categorySelectionReady else { return }
            applyCategorySelection(newCategory)
        }
        .onDisappear {
            guard kategorieGeaendert else { return }
            NotificationCenter.default.post(name: Eigenkategorien.aenderungsmeldung, object: nil)
            if andereBetroffen { AssignmentRules.aendern {} }
        }
        .sheet(isPresented: $showReminderPicker) {
            ReminderPickerSheet(
                date: $reminderPickerDate,
                onConfirm: { date in
                    showReminderPicker = false
                    createDetailReminder(dueDate: date)
                },
                onCancel: { showReminderPicker = false }
            )
        }
        .sheet(isPresented: $zeigtHaendlerEditor) {
            if let haendlerlage {
                HaendlerEditor(buchung: transaction, konto: txSlotId,
                               kontoTitel: MultibankingStore.shared.slots.first { $0.id == txSlotId }
                                   .map { $0.nickname?.nilIfEmpty ?? $0.displayName } ?? "Dieses Konto",
                               lage: haendlerlage)
            }
        }
        .sheet(isPresented: $showRulesManager) {
            RulesManagerView(transactions: [transaction])
        }
    }

    /// Für wen die Kategorie gilt, und der Weg zurück.
    @ViewBuilder private var reichweiteDerWahl: some View {
        if regel != nil {
            HStack(spacing: 8) {
                Text(hasCategoryOverride ? L10n.t("Nur für diese Buchung geändert.", "Changed for this booking only.")
                                         : L10n.t("Kommt aus einer deiner Regeln.", "Set by one of your rules."))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Spacer()
                if hasCategoryOverride {
                    Button(L10n.t("Zurück zur Regel", "Back to the rule"), action: zuruecksetzen).controlSize(.small)
                    Button(L10n.t("Regel ändern", "Change the rule"), action: regelAendern)
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .help(L10n.t("Die Regel setzt dann überall \(selectedCategory.displayName).", "The rule then sets \(selectedCategory.displayName) everywhere."))
                }
            }
        } else if hatHaendler || hasCategoryOverride || beleg.fraglich {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if hatHaendler {
                    let name = counterpartyName
                    Toggle(isOn: Binding(get: { fuerAlle }, set: setzeFuerAlle)) {
                        Text(transaction.zahlungsart == .bargeld ? L10n.t("Für alle Bargeldabhebungen", "For all cash withdrawals")
                             : L10n.t("Für alle Buchungen von \(name)", "For all bookings from \(name)"))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .toggleStyle(.checkbox)
                }
                Spacer()
                if hasCategoryOverride || beleg == .gemerkt {
                    Button(L10n.t("Zurück zur Automatik", "Back to automatic"), action: zuruecksetzen).controlSize(.small).fixedSize()
                } else if beleg.fraglich {
                    // Sonst bliebe das Fragezeichen auch dann, wenn die Vermutung richtig ist.
                    Button(L10n.t("Stimmt so", "That's right")) { waehle(selectedCategory, vorher: gemerktVorher) }.controlSize(.small).fixedSize()
                }
            }
        }
    }

    // MARK: - Enrichment actions (executed locally in detail view)

    private func toggleUnread() {
        localIsUnread.toggle()
        let txID = txFingerprint
        try? TransactionsDatabase.setUnread(txID: txID, slotId: txSlotId, bankId: bankId, value: localIsUnread)
        onEnrichmentChanged?()
    }

    private func createDetailReminder(dueDate: Date) {
        let txID = txFingerprint
        let slotId = txSlotId
        let resolution = MerchantResolver.resolve(transaction: transaction)
        let merchant = resolution.effectiveMerchant
        let amountStr = formatAmount()
        let title = "\(merchant) \(amountStr)".trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let id = try await ReminderService.shared.createReminder(title: title, dueDate: dueDate)
                // DB-write rückwärtskompensieren wenn er fehlschlägt — sonst hätten
                // wir einen orphaned EventKit-Reminder, den die App nicht kennt
                // (User sieht ihn in Reminders.app, aber nicht in simplebanking).
                do {
                    try TransactionsDatabase.setReminderId(txID: txID, slotId: slotId, bankId: bankId, reminderId: id)
                    await MainActor.run {
                        localReminderId = id
                        localHasReminder = true
                        onEnrichmentChanged?()
                    }
                } catch {
                    AppLogger.log("Reminder DB write failed, rolling back EventKit reminder: \(error.localizedDescription)",
                                  category: "Reminder", level: "ERROR")
                    await ReminderService.shared.deleteReminder(id: id)
                }
            } catch {
                AppLogger.log("Reminder create failed: \(error.localizedDescription)",
                              category: "Reminder", level: "WARN")
            }
        }
    }

    private func removeDetailReminder() {
        let txID = txFingerprint
        let slotId = txSlotId
        let capturedId = localReminderId
        localReminderId = nil
        localHasReminder = false
        Task {
            if let id = capturedId {
                await ReminderService.shared.deleteReminder(id: id)
            }
            // DB-clear darf fehlschlagen (z.B. DB locked) — pruneStaleReminders()
            // beim nächsten App-Start räumt orphaned reminder_ek_id-Werte ohne
            // existierenden EventKit-Reminder auf. Aber wir loggen den Fehler
            // statt ihn ganz zu schlucken.
            do {
                try TransactionsDatabase.setReminderId(txID: txID, slotId: slotId, bankId: bankId, reminderId: nil)
            } catch {
                AppLogger.log("Reminder DB clear failed (pruneStale heilt beim nächsten Start): \(error.localizedDescription)",
                              category: "Reminder", level: "WARN")
            }
            await MainActor.run { onEnrichmentChanged?() }
        }
    }
}

private struct DetailRow: View {
    let label: String
    let value: String
    /// Kennungen wie IBAN und BIC bleiben auf einer Zeile: Ziffern in fester Breite,
    /// bei Platznot leicht verkleinert statt umgebrochen.
    var singleLine: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            HStack(spacing: 6) {
                Text(value.isEmpty ? "–" : value)
                    .font(singleLine ? .system(size: 14).monospacedDigit() : .system(size: 14))
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .lineLimit(singleLine ? 1 : nil)
                    .minimumScaleFactor(singleLine ? 0.8 : 1)
                if !value.isEmpty {
                    KopierKnopf(text: value)
                }
            }
        }
    }
}

/// Kopiert `text` und zeigt kurz einen Haken.
private struct KopierKnopf: View {
    let text: String
    @State private var copyHovered: Bool = false
    @State private var showCopiedToast: Bool = false

    var body: some View {
        Button(action: copyToPasteboard) {
            Image(systemName: showCopiedToast ? "checkmark.circle.fill" : "doc.on.doc")
                .font(.system(size: 11))
                .foregroundColor(showCopiedToast ? .green : (copyHovered ? .accentColor : .secondary))
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { copyHovered = $0 }
        .help("Kopieren")
    }

    private func copyToPasteboard() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        showCopiedToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            showCopiedToast = false
        }
    }
}

private struct DetailColumn: View {
    let label: String
    let value: String
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Text(value.isEmpty ? "–" : value)
                .font(.system(size: 14))
                .foregroundColor(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
