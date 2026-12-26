import SwiftUI
import AppKit
import enum RoutexModels.PaymentProduct

// MARK: - TransferSheet (linearer Flow, kein Picker)
//
// Spec-Referenz: ~/Downloads/design_handoff_geld_senden_v3 / dialog-v3.jsx,
// recipient-v3.jsx. Kernprinzipien aus dem Handoff:
//
//  1. Ein Modell, kein Switch: Name + IBAN sind IMMER beide Felder, kein
//     Mode-Toggle, kein Selected-Card-State.
//  2. Historie ist still: Empfänger-Historie nur als Autocomplete am Namens-
//     feld. Keine Listen, Chips, Tabs, Favoriten-UI.
//  3. Linearer Fluss: Source → Empfänger → Betrag → Zweck → Senden.
//     Nachgelagerte Felder sind disabled bis Vorbedingung erfüllt.
//  4. Keine Schritte/Wizard. Bestätigung nur als finaler Sicherheitsschritt
//     im Footer (idle → confirm → sent).
//
// Aussehen seit 2.5.3: so groß wie die schmale Umsatzliste, „Ausführung" eingeklappt.
//
// Public API unverändert (`requestMasterPassword`, `onClose`).
//
// Phase-Enum behält weiter `.sending`, `.failed`, `.mayHaveBeenExecuted`
// für den echten Bank-Flow — sind im Spec nicht aufgeführt, aber notwendig
// um YaxiService-Outcomes zu rendern.

@MainActor
struct TransferSheet: View {
    let requestMasterPassword: () -> String?
    let onClose: () -> Void
    /// Optional — wird vom Source-Picker bei Multibanking gerufen, damit
    /// der globale Bank-Switch (Refresh + Slot-Kontext) korrekt durchläuft.
    /// nil = no-op (Single-Bank-Setup).
    var onSwitchSlot: ((Int) -> Void)? = nil
    /// Optionaler Prefill aus externen Quellen (z.B. MCP-Tool prepare_transfer).
    /// Wenn gesetzt, werden Form-Felder beim Mount aus der Validated-Request
    /// belegt und ein Assistant-Badge im Header gezeigt.
    var prefill: TransferRequest? = nil
    /// Quelle des Prefills, z.B. "mcp" — bestimmt den Badge-Text.
    var prefillSource: String? = nil
    /// Aufrunden-Auszahlung: Betrag + Quellkonto sind festgeschrieben (entspricht exakt
    /// der Spartopf-Summe und dem Spar-Slot) — Betragsfeld und Konto-Picker sind gesperrt.
    private var isRoundupPrefill: Bool { prefillSource == "roundup" }
    /// Optionaler Callback bei erfolgreich ausgeführter Überweisung (`outcome.ok`).
    /// Wird z.B. vom Aufrunden-Flow genutzt, um die ausgezahlten Pots zu finalisieren.
    /// Greift NICHT bei `.mayHaveBeenExecuted` oder `.failed`.
    var onTransferSucceeded: ((TransferRequest) -> Void)? = nil
    /// Im Umsatzfenster neben der Seitenleiste statt im eigenen Fenster: Dort ist mehr
    /// Platz, das Formular steht dann in der Mitte statt sich auseinanderzuziehen.
    var eingebettet: Bool = false
    /// „Terminüberweisung" aus der Seitenleiste: „Ausführung" geht gleich mit Termin auf.
    /// Sonst wäre der Unterschied zum Eintrag darüber unsichtbar.
    var startTermin: Bool = false
    /// Vorlage aus der Seitenleiste. Belegt dieselben Felder wie ein Klick auf eine
    /// Vorlage im Quick-Send-Drawer, also die Rohwerte und keinen geprüften Auftrag.
    var vorlage: QuickSendFavorite? = nil

    @ObservedObject private var bankingStore = MultibankingStore.shared

    @AppStorage("demoMode") private var demoMode: Bool = false
    /// Sendeverzögerung in Sekunden (0 = aus). Setting in `behaviorSettings`.
    @AppStorage("transferDelaySeconds") private var transferDelaySeconds: Int = 5

    // MARK: - State

    @State private var name: String = ""
    @State private var iban: String = ""
    @State private var ibanTouched: Bool = false
    @State private var amountInput: String = ""
    @State private var purpose: String = ""
    @State private var phase: Phase = .idle
    @State private var bodyError: String? = nil
    /// Was die Bank zur Freigabe sagt, solange sie auf die TAN-App wartet.
    @State private var freigabeHinweis: String? = nil
    /// Beim Eintritt in `.confirm` eingefrorenes Quellkonto. Vor dem Bankaufruf wird
    /// geprüft, dass es noch dem aktiven Slot entspricht — verhindert, dass eine unter
    /// Konto A bestätigte Überweisung von Konto B ausgeführt wird (Slot-Wechsel im Hintergrund).
    @State private var confirmedSourceSlotId: String? = nil

    /// Vollständig geparste Zwischenablage/OCR-Daten (Name, IBAN, Betrag, Zweck).
    @State private var clipboardParsed: TransferClipboardParser.Parsed? = nil
    @State private var isDropTargeted = false
    @State private var isScanningDocument = false
    /// Aus einer gedroppten Rechnung (Lastenheft simplesend 5.3 bis 5.6). Die Seiten bleiben für die
    /// Rückfrage nach einer abgelehnten Lastschrift (S31), die die Erkennung neu laufen lässt.
    @State private var rechnung: Rechnungserkennung.Rechnung? = nil
    @State private var rechnungsSeiten: [Rechnungserkennung.Seite] = []
    @State private var documentScanFailed = false

    // Sendeverzögerung
    @State private var delayRemaining: Int = 0
    @State private var delayTask: Task<Void, Never>? = nil
    /// Der laufende Sendevorgang — nur dafür da, ihn beenden zu können.
    @State private var sendTask: Task<Void, Never>?

    // Empfänger informieren (Mail-Quittung)
    @State private var informRecipient: Bool = false
    /// An versucht Echtzeit und weicht auf die normale Überweisung aus, aus versucht sie gar
    /// nicht erst. Bewusst nicht gespeichert: Das gilt je Überweisung, nicht als Einstellung.
    @State private var echtzeit = true
    @State private var ausfuehrungOffen = false
    @State private var recipientEmail: String = ""

    // Scheduling
    @State private var scheduledDate: Date? = nil
    @State private var showSchedulePicker: Bool = false
    @State private var customDateValue: Date = Date()

    // Autocomplete
    @State private var allRecipients: [TransferRecipientCandidate] = []
    @State private var acHighlightIndex: Int = 0
    /// Mit Escape geschlossen; die nächste Eingabe öffnet die Liste wieder.
    @State private var trefferZu = false
    /// Form-Felder mit Tab-Reihenfolge. Wird von `@FocusState` für
    /// automatisches Tab-Cycling genutzt — SwiftUI navigiert in der
    /// Reihenfolge der `equals:`-Bindings durch die TextFields.
    private enum TransferField: Hashable {
        case name, iban, amount, purpose, email
    }
    @FocusState private var focusField: TransferField?

    // Bool-Bridges für bestehende Lese-/Schreibstellen — vermeidet 20+ Diff-
    // Hunks. Read = Vergleich, Write = setzen/clearen des Enum-Slots.
    private var nameFocused: Bool {
        get { focusField == .name }
        nonmutating set { focusField = newValue ? .name : (focusField == .name ? nil : focusField) }
    }
    // Async Bank-Preview (Routex/YAXI-Lookup für IBANs, die nicht in der
    // statischen BLZ-Tabelle stehen). Sync `BankLogoAssets.find(byIBAN:)`
    // gewinnt wenn vorhanden — sonst debounced async via previewBank().
    @State private var previewedRecipientBank: DiscoveredBank? = nil
    @State private var previewBankTask: Task<Void, Never>? = nil
    @State private var previewedForIban: String = ""

    enum Phase: Equatable {
        case idle
        case confirm
        /// Countdown-Phase: User hat „Bestätigen" geklickt, aber Send wird
        /// erst nach `transferDelaySeconds` ausgelöst. User kann während
        /// der Delay abbrechen → zurück zu `.confirm`. 0s setzt direkt zu
        /// `.sending` ohne diese Phase zu durchlaufen.
        case delaying
        case sending
        case sent
        case mayHaveBeenExecuted(String)
        /// Der Nutzer hat das Warten auf die Freigabe beendet.
        ///
        /// Bewusst ein eigener Zustand und nicht `.failed`: Nichts ist fehlgeschlagen. Der
        /// Auftrag liegt bei der Bank und wartet; wer ihn später in der Banking-App
        /// freigibt, löst ihn aus. Ein „Abgebrochen" wäre an dieser Stelle eine Lüge.
        case warteBeendet
        case failed(String)
    }

    // MARK: - Derived

    private var slot: BankSlot? { MultibankingStore.shared.activeSlot }
    private var slotId: String { slot?.id ?? "legacy" }

    /// Roher gecachter Saldo oder `nil`, wenn für den Slot noch keiner vorliegt
    /// (frisch eingerichtet, noch kein Fetch). Wichtig für die Hard-Limit-Logik:
    /// ohne bekannten Saldo darf NICHT blockiert werden (sonst wäre jede
    /// Überweisung gesperrt), mit bekanntem Saldo schon — auch bei Rahmen ≤ 0.
    private var cachedBalanceRaw: Double? {
        UserDefaults.standard.object(forKey: "simplebanking.cachedBalance.\(slotId)") as? Double
    }

    /// Danach, Puffer und Dispo in Cent. `nil` ohne bekannten Saldo.
    private var spielraum: Spielraum? {
        guard balanceKnown else { return nil }
        let cfg = BankSlotSettingsStore.load(slotId: slotId)
        return Spielraum(stand: Spielraum.cent(availableBalance), dispo: max(0, cfg.dispoLimit) * 100, puffer: max(0, cfg.pufferCent))
    }

    /// Hinweis zu Puffer oder Dispo, sonst wenn das Geld danach nicht mehr bis zum Gehalt reicht. Über dem Rahmen
    /// spricht `hinweis`.
    private var spielraumHinweis: String? {
        guard phase == .idle, amountValue > 0, !amountExceedsDispoLimit, let s = spielraum else { return nil }
        let cent = Spielraum.cent(amountValue)
        return Spielraum.hinweis(s.lage(cent)) { formatEUR(Decimal($0) / 100) + " €" }
            ?? ReichweiteStand.shared.lagen[slotId]?.danach(cent, am: scheduledDate)
    }

    /// Liegt ein gecachter Saldo vor? Gate für die Hard-Limit-Prüfung.
    private var balanceKnown: Bool { cachedBalanceRaw != nil }

    private var availableBalance: Decimal {
        guard let raw = cachedBalanceRaw else { return 0 }
        return Decimal(raw)
    }

    /// Per-Slot-Dispolimit aus den BankSlotSettings. 0 = kein Dispo
    /// konfiguriert, dann wird die Dispo-Zeile im Saldo-Block ausgeblendet.
    private var dispoLimit: Decimal {
        let cfg = BankSlotSettingsStore.load(slotId: slotId)
        return Decimal(cfg.dispoLimit)
    }

    /// Maximal mögliche Überweisung inklusive Dispo. Saldo + Dispo.
    private var availableInclDispo: Decimal {
        availableBalance + dispoLimit
    }

    /// Derselbe Parser wie in simplesend, nicht ein zweiter.
    ///
    /// Hier stand eine eigene Fassung, die **jeden Punkt löschte** und sich damit auf
    /// `sanitizeDecimal` verließ, das bei jedem Tastendruck Punkte zu Kommas macht.
    /// Solange nur getippt wird, stimmt das. Gesetzt wird `amountInput` aber auch von
    /// außen — aus einem GiroCode, einer gelesenen Rechnung, einer Vorlage. Käme von
    /// dort je „10.50", wären daraus 1050 € geworden, ohne dass es irgendwo auffällt.
    /// `sanitizeAmountInput` entscheidet dagegen am Muster, ob ein Trenner Tausender
    /// oder Dezimale meint, und hat Tests dafür.
    private var amountValue: Decimal {
        QuickSendFormatting.amountDecimal(
            QuickSendFormatting.sanitizeAmountInput(amountInput)) ?? 0
    }

    /// Echte Hard-Limit-Überschreitung — auch der Dispo reicht nicht.
    /// Sperrt den Senden-Button. Gilt NUR bei bekanntem Saldo (`balanceKnown`):
    /// dann blockiert jeder Betrag über `availableInclDispo`, auch wenn der
    /// verfügbare Rahmen 0 oder negativ ist (z.B. Saldo −500 € + Dispo 500 €).
    /// Ohne bekannten Saldo greift die Grenze nicht (kein Fehl-Block).
    private var amountExceedsDispoLimit: Bool {
        balanceKnown && amountValue > availableInclDispo
    }

    private var ibanClean: String {
        iban.replacingOccurrences(of: " ", with: "").uppercased()
    }

    private var ibanIsValid: Bool {
        guard !ibanClean.isEmpty else { return false }
        return (try? TransferRequest.validateIban(ibanClean)) != nil
    }

    private var ibanShowError: Bool {
        ibanTouched && ibanClean.count >= 6 && !ibanIsValid
    }

    private var ibanBrand: BankLogoAssets.BankBrand? {
        guard ibanClean.count >= 12 else { return nil }
        return BankLogoAssets.find(byIBAN: ibanClean)
    }

    /// Sync wins, sonst der async-Preview als Brand-Mapping. Brauchen wir
    /// fürs IBAN-Feld-Icon und die rechte FlowCard-Seite.
    private var recipientBrand: BankLogoAssets.BankBrand? {
        if let sync = ibanBrand { return sync }
        return BankLogoAssets.resolve(
            displayName: previewedRecipientBank?.displayName,
            logoID: previewedRecipientBank?.logoId,
            iban: ibanClean
        )
    }

    private var nameReady: Bool {
        name.trimmingCharacters(in: .whitespaces).count >= 2
    }

    private var recipientReady: Bool {
        nameReady && ibanIsValid
    }

    /// Enable-Flag fürs IBAN-Feld: laut Spec wird es aktivierbar sobald der
    /// Name ≥ 2 Zeichen hat. Vorher disabled.
    private var ibanFieldEnabled: Bool {
        nameReady && phase == .idle
    }

    private var amountFieldEnabled: Bool {
        recipientReady && phase == .idle
    }

    private var purposeFieldEnabled: Bool {
        recipientReady && amountValue > 0 && phase == .idle
    }

    private var canSubmit: Bool {
        // Hard limit ist Saldo + Dispo. Innerhalb dessen darf gesendet werden.
        guard recipientReady, amountValue > 0, !amountExceedsDispoLimit else { return false }
        do {
            _ = try TransferRequest(
                creditorName: name.trimmingCharacters(in: .whitespaces),
                creditorIban: ibanClean,
                amountEUR: amountValue,
                remittance: purpose.nilIfEmpty
            )
            return true
        } catch {
            return false
        }
    }

    /// Autocomplete-Treffer: Substring-Match auf Name, Reihenfolge vom
    /// `TransferRecipientStore`, max. 4. Liefert `[]` wenn Feld nicht fokussiert oder
    /// noch nichts getippt.
    private var acMatches: [TransferRecipientCandidate] {
        guard nameFocused, !trefferZu, !name.isEmpty else { return [] }
        let q = name.lowercased()
        return allRecipients
            .filter { $0.creditorName.lowercased().contains(q) }
            .prefix(4)
            .map { $0 }
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            // Banner und lange Fehlertexte rollen, das Fenster bleibt gleich groß.
            ScrollView {
                bodyContent
                    .padding(.horizontal, Self.rand)
                    .frame(maxWidth: Self.hoechstbreite)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            footer
                .padding(.horizontal, Self.rand)
                .padding(.bottom, 16)
                .frame(maxWidth: Self.hoechstbreite)
                .frame(maxWidth: .infinity, minHeight: 88, alignment: .bottom)
                .background(Color.cardBackground.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.panelBackground)
        // Drop-Zone: PDF/Bild einer Rechnung ablegen → Textebene bzw. On-device-OCR
        // → dieselbe Erkennung wie bei der Zwischenablage.
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDocumentDrop(providers)
        }
        .overlay { documentDropOverlay }
        .task { await loadInitial() }
        .onChange(of: ibanClean) { _, _ in
            schedulePreviewBank()
        }
        .onDisappear {
            previewBankTask?.cancel()
            delayTask?.cancel()
        }
    }

    @ViewBuilder
    private var bodyContent: some View {
        switch phase {
        case .mayHaveBeenExecuted(let detail):
            terminalView(
                icon: "questionmark.circle.fill",
                tint: .sbOrangeStrong,
                title: L10n.t("Status unklar – prüfe Banking-App",
                              "Status unclear – check banking app"),
                message: L10n.t(
                    "Die Bank hat nicht eindeutig bestätigt. Es ist möglich, dass die Überweisung trotzdem ausgeführt wurde.",
                    "The bank didn't confirm clearly. The transfer might still have been executed."
                ),
                detail: detail
            )
        case .warteBeendet:
            terminalView(
                icon: "clock.badge.exclamationmark.fill",
                tint: .sbOrangeStrong,
                title: L10n.t("Warten beendet", "Stopped waiting"),
                // Kurz halten. Der eine Satz, der zählt: Der Auftrag ist damit nicht weg,
                // und weggeräumt wird er woanders.
                message: L10n.t("Abbrechen in der Banking-App",
                                "Cancel in your banking app"),
                detail: nil
            )
        case .failed(let message):
            terminalView(
                icon: "xmark.octagon.fill",
                tint: .sbRedStrong,
                title: L10n.t("Senden fehlgeschlagen", "Send failed"),
                message: message,
                detail: nil
            )
        default:
            VStack(alignment: .leading, spacing: 14) {
                absenderZeile
                if prefill != nil {
                    assistantBadge
                }
                if let rechnung {
                    rechnungsBanner(rechnung)
                } else if let parsed = clipboardParsed, parsed.isUseful, ibanClean.isEmpty {
                    clipboardBanner(parsed: parsed)
                }
                empfaengerSection
                    .zIndex(1) // Die Trefferliste ragt über den Betrag.
                betragSection
                verwendungszweckSection
                ausfuehrungSection
            }
            .padding(.vertical, 12)
        }
    }

    // MARK: - Dokument-Drop (PDF/Bild → Text/OCR → Felder)

    @ViewBuilder
    private var documentDropOverlay: some View {
        if isDropTargeted || isScanningDocument || documentScanFailed {
            let failed = documentScanFailed
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(failed ? Color.sbOrangeStrong : Color.sbBlueStrong,
                                  style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(RoundedRectangle(cornerRadius: 10)
                        .fill((failed ? Color.sbOrangeSoft : Color.sbBlueSoft).opacity(0.55)))
                VStack(spacing: 6) {
                    if isScanningDocument {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("Beleg wird gelesen …", "Reading document …"))
                    } else if failed {
                        Image(systemName: "doc.questionmark").font(.system(size: 26, weight: .light))
                        Text(L10n.t("Keine Überweisungsdaten im Beleg gefunden.",
                                    "No transfer details found in the document."))
                    } else {
                        Image(systemName: "doc.text.viewfinder").font(.system(size: 26, weight: .light))
                        Text(L10n.t("Rechnung (PDF oder Bild) hier ablegen",
                                    "Drop an invoice (PDF or image) here"))
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(failed ? .sbOrangeStrong : .sbBlueStrong)
            }
            .padding(8)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func handleDocumentDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url, TransferDocumentScanner.isSupported(url) else { return }
            Task { @MainActor in
                isScanningDocument = true
                // Dieselbe Erkennung wie auf dem iPhone. Gelesen wird abseits des Hauptthreads.
                let seiten = try? await Task.detached {
                    try await Rechnungserkennung.Vorlage(Data(contentsOf: url)).lies { _ in }
                }.value
                isScanningDocument = false
                if let seiten, case let r = Rechnungserkennung.Rechnung(seiten),
                   !r.vorschlaege.isEmpty || !r.abweichend.isEmpty {
                    // Nie ungefragt in die Felder schreiben: erst der Vorschlag, dann „Übernehmen".
                    (rechnungsSeiten, rechnung, clipboardParsed) = (seiten, r, nil)
                } else {
                    documentScanFailed = true
                    try? await Task.sleep(for: .seconds(3))
                    documentScanFailed = false
                }
            }
        }
        return true
    }

    /// Übernimmt die erkannten Felder — überschreibt nur, was der Nutzer noch nicht
    /// selbst ausgefüllt hat (IBAN ausgenommen: die ist der Anker der Erkennung).
    private func applyParsedClipboard(_ p: TransferClipboardParser.Parsed) {
        if let n = p.name, name.trimmingCharacters(in: .whitespaces).isEmpty { name = n }
        if let i = p.iban { iban = formatIbanGroups(i); ibanTouched = true }
        if let a = p.amount, amountInput.trimmingCharacters(in: .whitespaces).isEmpty {
            amountInput = QuickSendFormatting.sanitizeAmountInput(a)
        }
        if let pu = p.purpose, purpose.trimmingCharacters(in: .whitespaces).isEmpty { purpose = pu }
        clipboardParsed = nil
    }

    /// Banner für erkannte Überweisungsdaten aus der Zwischenablage (oder einem
    /// gedroppten PDF/Bild via OCR). Übernimmt ALLE erkannten Felder auf einmal.
    private func clipboardBanner(parsed: TransferClipboardParser.Parsed) -> some View {
        let formattedIban = parsed.iban.map(formatIbanGroups)
        // Kurzfassung dessen, was erkannt wurde — damit klar ist, was eingefügt wird.
        var parts: [String] = []
        if let n = parsed.name { parts.append(n) }
        if let f = formattedIban { parts.append(shortIbanFormatted(f)) }
        if let a = parsed.amount { parts.append("\(a) €") }
        if let p = parsed.purpose { parts.append(p) }
        let summary = parts.joined(separator: " · ")
        let multi = parts.count > 1

        return HStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.sbBlueStrong)
            VStack(alignment: .leading, spacing: 1) {
                Text(multi
                     ? L10n.t("Überweisung erkannt", "Transfer detected")
                     : L10n.t("IBAN erkannt", "IBAN detected"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.sbTextPrimary)
                    .lineLimit(1)
                Text(summary)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundColor(.sbTextSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(action: { applyParsedClipboard(parsed) }) {
                Text(L10n.t("Einfügen", "Paste"))
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundColor(.white)
                    .background(Capsule().fill(Color.sbBlueStrong))
            }
            .buttonStyle(.plain)
            Button(action: { clipboardParsed = nil }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.sbTextSecondary.opacity(0.6))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8).fill(Color.sbBlueSoft)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.sbBlueStrong.opacity(0.25), lineWidth: 0.5)
        )
    }

    // MARK: - Rechnung

    private func rechnungsBanner(_ r: Rechnungserkennung.Rechnung) -> some View {
        let titel: String = switch r.frage {
        case .auftraege: L10n.t("Mehrere Aufträge erkannt. Wähle einen.", "Several payments found. Pick one.")
        case .konten: L10n.t("Mehrere Konten auf der Rechnung. Wähle eines.", "Several accounts on the invoice. Pick one.")
        case .widerspruch: L10n.t("Zahlungscode und Rechnung weichen ab. Wähle.", "Payment code and invoice differ. Pick one.")
        case nil: r.abweichend.isEmpty ? L10n.t("Rechnung erkannt", "Invoice detected") : L10n.t("IBANs weichen ab", "IBANs differ")
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.sbBlueStrong)
                Text(titel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.sbTextPrimary)
                Spacer()
                Button(action: { rechnung = nil }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.sbTextSecondary.opacity(0.6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("Verwerfen", "Dismiss"))
            }
            ForEach(r.hinweise, id: \.self) { hinweisText($0) }
            if !r.abweichend.isEmpty {
                // Lastenheft 5.5: Bei abweichenden Konten wird nichts übernommen.
                hinweisText(L10n.t("Der Zahlungscode nennt ein anderes Konto als die Rechnung. Nichts übernommen, prüfe die Rechnung.",
                                   "The payment code names a different account than the invoice. Nothing was filled in."))
                ForEach(Array(Set(r.abweichend.map(\.wert))).sorted(), id: \.self) {
                    Text(formatIbanGroups($0)).font(.system(size: 10.5).monospacedDigit()).foregroundColor(.sbTextSecondary)
                }
            } else {
                ForEach(Array(r.vorschlaege.enumerated()), id: \.offset) { _, v in
                    vorschlagZeile(v)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.sbBlueSoft))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.sbBlueStrong.opacity(0.25), lineWidth: 0.5))
    }

    private func hinweisText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundColor(.sbOrangeStrong)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func vorschlagZeile(_ v: Rechnungserkennung.Vorschlag) -> some View {
        let teile = [v.name?.wert, v.iban.map { shortIbanFormatted(formatIbanGroups($0.wert)) },
                     v.betrag.map { "\($0.wert) €" }, v.zweck?.wert ?? v.referenz].compactMap { $0 }
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(teile.joined(separator: " · "))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundColor(.sbTextSecondary)
                    .lineLimit(2)
                if v.name?.unsicher == true {
                    hinweisText(L10n.t("Name prüfen: Er ist nicht beschriftet, nur geschlossen.", "Check the name: it was inferred, not labelled."))
                }
                if let s = v.status {
                    Text(s.titel).font(.system(size: 11, weight: .semibold)).foregroundColor(.sbOrangeStrong)
                    Text(s.text).font(.system(size: 10.5)).foregroundColor(.sbTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if v.status?.art == .rueckfrage {
                rechnungsKnopf(L10n.t("Ist noch offen", "Still open")) {
                    rechnung = Rechnungserkennung.Rechnung(rechnungsSeiten, geklaert: true)
                }
            } else if v.status?.eindeutig == true {
                rechnungsKnopf(L10n.t("Nur Empfänger", "Recipient only")) { uebernimm(v, nurEmpfaenger: true) }
                    .disabled(v.iban == nil)
            } else {
                rechnungsKnopf(L10n.t("Übernehmen", "Use")) { uebernimm(v) }
            }
        }
    }

    private func rechnungsKnopf(_ titel: String, _ aktion: @escaping () -> Void) -> some View {
        Button(action: aktion) {
            Text(titel)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundColor(.white)
                .background(Capsule().fill(Color.sbBlueStrong))
        }
        .buttonStyle(.plain)
    }

    /// Ein neues Konto bringt seinen eigenen Namen, Betrag und Zweck mit: Was zur vorigen Eingabe gehörte,
    /// darf nicht am neuen Empfänger hängen bleiben (Lastenheft 5.6).
    private func uebernimm(_ v: Rechnungserkennung.Vorschlag, nurEmpfaenger: Bool = false) {
        let neu = v.iban.map { $0.wert != ibanClean } ?? false
        if neu || nurEmpfaenger {
            (name, amountInput, purpose) = (v.name?.wert ?? "", "", "")
        } else if name.trimmingCharacters(in: .whitespaces).isEmpty, let n = v.name?.wert {
            name = n
        }
        if let i = v.iban?.wert { iban = formatIbanGroups(i); ibanTouched = true }
        if !nurEmpfaenger {
            if let b = v.betrag?.wert { amountInput = QuickSendFormatting.sanitizeAmountInput(b) }
            if let z = v.zweck?.wert ?? v.referenz { purpose = z }
        }
        rechnung = nil
    }

    private func shortIbanFormatted(_ formatted: String) -> String {
        let c = formatted.replacingOccurrences(of: " ", with: "")
        guard c.count > 8 else { return formatted }
        return "\(c.prefix(4)) … \(c.suffix(4))"
    }

    // MARK: - Maße und Karten

    private static let rand: CGFloat = 16
    private static let hoechstbreite: CGFloat = 420
    private static let blau = Color(nsColor: .systemBlue)

    private func karte(_ radius: CGFloat = 10) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.cardBackground)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.sbBorder, lineWidth: 1))
    }

    @ViewBuilder
    private func fokusring(_ feld: TransferField) -> some View {
        if focusField == feld {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Self.blau, lineWidth: 1)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Self.blau.opacity(0.3), lineWidth: 5))
                .allowsHitTesting(false)
        }
    }

    /// Nach „prüfen" liest man die Angaben nur noch, ein gesperrtes Feld wäre dafür zu blass.
    private func festerText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13).monospacedDigit())
            .foregroundColor(.sbTextPrimary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ueberschrift(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.sbTextSecondary)
    }

    // MARK: - Absender

    private var absenderZeile: some View {
        HStack(spacing: 9) {
            SenderLogo(slot: slot, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                kontowahl
                if let iban = slot?.iban.nilIfEmpty {
                    Text(formatIbanGroups(iban))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.sbTextSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if balanceKnown {
                // Mit Betrag zeigt die Zeile, was danach bleibt, so wie auf dem iPhone.
                let danach = amountValue > 0 && phase == .idle
                VStack(alignment: .trailing, spacing: 2) {
                    Text(danach ? L10n.t("Danach", "Afterwards") : L10n.t("Kontostand", "Balance"))
                        .font(.system(size: 11))
                        .foregroundColor(.sbTextSecondary)
                    Text("\(formatEUR(danach ? availableBalance - amountValue : availableBalance)) €")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundColor(danach && spielraum.map { $0.lage(Spielraum.cent(amountValue)) != .gut } == true
                                         ? (amountExceedsDispoLimit ? .sbRedStrong : .sbOrangeStrong) : .sbTextPrimary)
                        .contentTransition(.numericText())
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Kontowechsel nur im Idle: Danach ist das Quellkonto eingefroren. Bei der
    /// Aufrunden-Auszahlung steht es von vornherein fest.
    @ViewBuilder
    private var kontowahl: some View {
        if bankingStore.slots.count > 1, phase == .idle, !isRoundupPrefill, let onSwitchSlot {
            Menu {
                ForEach(Array(bankingStore.slots.enumerated()), id: \.element.id) { idx, s in
                    Button { onSwitchSlot(idx) } label: {
                        if s.id == slot?.id {
                            Label(kontoname(s), systemImage: "checkmark")
                        } else {
                            Text(kontoname(s))
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    kontotitel
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.sbTextSecondary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel(L10n.t("Absenderkonto", "Source account") + ": " + kontoname(slot))
        } else {
            kontotitel
        }
    }

    private var kontotitel: some View {
        Text(kontoname(slot))
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.sbTextPrimary)
            .lineLimit(1)
    }

    private func kontoname(_ slot: BankSlot?) -> String {
        slot?.nickname?.nilIfEmpty
            ?? slot?.displayName.nilIfEmpty
            ?? L10n.t("Aktives Konto", "Active account")
    }

    // MARK: - Assistant-Badge (Prefill via MCP)

    private var assistantBadge: some View {
        let sourceLabel: String = {
            switch prefillSource {
            case "mcp": return L10n.t("Vom Assistant vorbereitet",
                                       "Prepared by the assistant")
            case "roundup": return L10n.t("Vom Aufrunden vorbereitet – Sparkonto-Übertrag",
                                           "Prepared from round-up – savings transfer")
            default:    return L10n.t("Vorausgefüllt – bitte prüfen",
                                       "Pre-filled – please review")
            }
        }()
        return HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.sbBlueStrong)
            VStack(alignment: .leading, spacing: 2) {
                Text(sourceLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.primary)
                Text(L10n.t("Felder vorab geprüft – Bestätigung + SCA wie immer durch dich.",
                            "Fields pre-validated – confirmation + SCA still up to you."))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.sbBlueSoft)
        )
    }

    // MARK: - Empfänger

    private var empfaengerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ueberschrift(L10n.t("Empfänger", "Recipient"))
                Spacer()
                if demoMode { DemoBadge() }
            }
            VStack(spacing: 0) {
                nameField
                Divider().padding(.leading, 39)
                ibanField
            }
            .background(karte())
            .overlay(alignment: .top) { fokusring(.name).frame(height: 38) }
            .overlay(alignment: .bottom) { fokusring(.iban).frame(height: 38) }
            // Als Überlagerung: Im Stapel zählte die Liste zur Höhe der Form, und das
            // Fenster wuchs mit.
            .overlay(alignment: .topLeading) {
                if !acMatches.isEmpty {
                    autocompleteList
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, -4)
                        .offset(y: 43)
                }
            }
        }
    }

    private var nameField: some View {
        HStack(spacing: 9) {
            MerchantOrPersonIcon(
                name: name.trimmingCharacters(in: .whitespaces),
                kind: recipientKindGuess,
                size: 20
            )
            if phase == .idle {
                TextField(L10n.t("Empfänger-Name", "Recipient name"), text: $name)
                    .textFieldStyle(.plain)
                    .focused($focusField, equals: .name)
                    .font(.system(size: 13))
                    .onChange(of: name) { _, _ in
                        acHighlightIndex = 0
                        trefferZu = false
                    }
                    .onSubmit { acceptHighlightedAC() }
                    .onKeyPress(.downArrow) { stepHighlight(by: 1) }
                    .onKeyPress(.upArrow) { stepHighlight(by: -1) }
                    .onKeyPress(.escape) {
                        guard !acMatches.isEmpty else { return .ignored }
                        trefferZu = true
                        return .handled
                    }
            } else {
                festerText(name)
            }
            if !name.isEmpty, phase == .idle {
                Button(action: { name = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.sbTextSecondary.opacity(0.6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("Empfänger leeren", "Clear recipient"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .onAppear {
            applyPrefillIfNeeded()
            applyVorlageIfNeeded()
            if startTermin, scheduledDate == nil {
                // Direkt in den Termin-Zustand, nicht nur den Wähler aufklappen: Der
                // Eintrag heißt „Terminüberweisung", also steht dort auch ein Termin.
                // Morgen ist der früheste, den die Bank annimmt.
                let morgen = TransferScheduleHelpers.tomorrow()
                customDateValue = morgen
                scheduledDate = morgen
                ausfuehrungOffen = true
            }
            // Initial-Fokus: Namensfeld (außer Prefill da — dann Betrag fokussieren,
            // damit User Schritt 1 schnell prüft und mit Tab durchgeht).
            let initialFocus: TransferField = (prefill != nil || vorlage != nil) ? .amount : .name
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                focusField = initialFocus
            }
        }
    }

    /// Belegt die Form-Felder einmalig aus dem Prefill (z.B. MCP-Draft).
    /// Idempotent: zweiter Aufruf in derselben Session bleibt no-op (Form-State
    /// wird vom User schon bearbeitet).
    @State private var didApplyPrefill: Bool = false
    private func applyPrefillIfNeeded() {
        guard let p = prefill, !didApplyPrefill else { return }
        didApplyPrefill = true
        name = p.creditorName
        iban = formatIbanGroups(p.creditorIban)
        ibanTouched = true
        amountInput = formatAmountForInput(p.amountEUR)
        if let r = p.remittance { purpose = r }
    }

    /// Dasselbe für eine Vorlage. Rohwerte, kein geprüfter Auftrag: Eine Vorlage ohne
    /// Betrag soll die Form öffnen, nicht abgelehnt werden.
    @State private var didApplyVorlage: Bool = false
    private func applyVorlageIfNeeded() {
        guard let v = vorlage, !didApplyVorlage else { return }
        didApplyVorlage = true
        name = v.name
        iban = formatIbanGroups(v.iban)
        ibanTouched = true
        amountInput = v.amount
        purpose = v.purpose
    }

    private var autocompleteList: some View {
        VStack(spacing: 0) {
            ForEach(Array(acMatches.enumerated()), id: \.offset) { idx, c in
                AutocompleteRow(
                    candidate: c,
                    highlighted: idx == acHighlightIndex,
                    onPick: { pickAC(c) },
                    onHover: { acHighlightIndex = idx }
                )
                .overlay(alignment: .bottom) {
                    // Neben der Markierung stünde der Strich doppelt.
                    if idx < acMatches.count - 1, idx != acHighlightIndex, idx + 1 != acHighlightIndex {
                        Divider().padding(.leading, 43).padding(.trailing, 14)
                    }
                }
            }
        }
        .padding(4)
        .background(karte(12))
        .shadow(color: .black.opacity(0.15), radius: 10, x: 0, y: 5)
    }

    private var ibanField: some View {
        HStack(spacing: 9) {
            Group {
                if let brand = recipientBrand {
                    BankBrandIcon(brand: brand, size: 20)
                } else {
                    Image(systemName: "building.columns.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.sbTextSecondary)
                        .frame(width: 20, height: 20)
                }
            }
            if phase == .idle {
                TextField(L10n.t("IBAN, z.B. DE …", "IBAN, e.g. DE …"),
                          text: Binding(
                            get: { iban },
                            set: { newValue in
                                iban = sanitizeIban(newValue)
                                if !ibanTouched && !iban.isEmpty { ibanTouched = true }
                            }))
                    .textFieldStyle(.plain)
                    .focused($focusField, equals: .iban)
                    .font(.system(size: 13).monospacedDigit())
                    .tracking(0.3)
                    .disabled(!ibanFieldEnabled)
            } else {
                festerText(iban)
            }
            if ibanIsValid {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.sbGreenStrong)
                    .font(.system(size: 14, weight: .semibold))
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel(L10n.t("IBAN formal gültig", "IBAN format valid"))
            } else if ibanShowError {
                Text(L10n.t("ungültig", "invalid"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.sbRedStrong)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .opacity(ibanFieldEnabled || phase != .idle ? 1 : 0.45)
        .animation(.easeInOut(duration: 0.15), value: ibanIsValid)
        .animation(.easeInOut(duration: 0.15), value: ibanShowError)
    }

    // MARK: - Betrag

    private var betragSection: some View {
        let farbe: Color = amountExceedsDispoLimit ? .sbRedStrong : .sbEmeraldStrong
        let gross: CGFloat = amountInput.count > 10 ? 24 : 32
        return VStack(spacing: 0) {
            Text(L10n.t("Betrag", "Amount"))
                .font(.system(size: 12, weight: .medium))
            HStack(spacing: 6) {
                // Das Feld nimmt die Breite der Zahl, sonst stünde „€" am Rand.
                Text(amountInput.isEmpty ? "0,00" : amountInput)
                    .opacity(amountInput.isEmpty ? 0.35 : phase == .idle ? 0 : 1)
                    .accessibilityHidden(true)
                    .overlay {
                        if phase == .idle {
                        TextField("", text: $amountInput)
                            .textFieldStyle(.plain)
                            .multilineTextAlignment(.center)
                            .focused($focusField, equals: .amount)
                            .onChange(of: amountInput) { _, newValue in
                                amountInput = sanitizeDecimal(newValue)
                            }
                            .accessibilityLabel(L10n.t("Betrag in Euro", "Amount in euros"))
                            .padding(.horizontal, -6)
                        }
                    }
                Text("€").opacity(amountInput.isEmpty ? 0.35 : 1)
            }
            .font(.system(size: gross, weight: .bold).monospacedDigit())
            .lineLimit(1)
            .frame(height: 38)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                ForEach([10, 20, 50, 100], id: \.self) { betragstaste($0) }
            }
        }
        .foregroundColor(farbe)
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 11)
        .frame(height: 101)
        .background {
            let form = RoundedRectangle(cornerRadius: 12, style: .continuous)
            form.fill(Color.sbGreenSoft)
                .overlay(form.stroke(farbe.opacity(0.3), lineWidth: 1))
        }
        .opacity(amountFieldEnabled || phase != .idle ? 1 : 0.45)
        // Aufrunden-Auszahlung: Der Betrag entspricht exakt der Spartopf-Summe; eine
        // Änderung würde den ganzen Zeitraum trotzdem abschließen.
        .disabled(!amountFieldEnabled || isRoundupPrefill)
        .contentShape(Rectangle())
        .onTapGesture { if amountFieldEnabled && !isRoundupPrefill { focusField = .amount } }
    }

    private func betragstaste(_ wert: Int) -> some View {
        Button { amountInput = formatAmountForInput(Decimal(wert)) } label: {
            Text("\(wert) €")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 11.5).fill(Color.cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 11.5)
                    .strokeBorder(Color.sbEmeraldStrong.opacity(0.3), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundColor(.sbEmeraldStrong)
    }

    // MARK: - Verwendungszweck

    private var verwendungszweckSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ueberschrift(L10n.t("Verwendungszweck", "Purpose"))
                Spacer()
                Text(L10n.t("Optional", "Optional"))
                    .font(.system(size: 11))
                    .foregroundColor(.sbTextSecondary)
            }
            Group {
                if phase == .idle {
                    TextField(L10n.t("z.B. Miete Mai", "e.g. Rent May"),
                              text: Binding(
                                get: { purpose },
                                set: { purpose = sanitizePurpose($0) }))
                        .textFieldStyle(.plain)
                        .focused($focusField, equals: .purpose)
                        .font(.system(size: 13))
                } else {
                    festerText(purpose)
                }
            }
                .padding(.horizontal, 13)
                .frame(height: 35)
                .background(karte())
                .overlay { fokusring(.purpose) }
                .disabled(!purposeFieldEnabled)
        }
        .opacity(purposeFieldEnabled || phase != .idle ? 1 : 0.45)
    }

    // MARK: - Ausführung

    /// Ein Termin bestimmt den Tag, nicht die Sekunde: Echtzeit ist dann aus.
    nonisolated static func produkt(echtzeit: Bool, termin: Date?) -> PaymentProduct {
        echtzeit && termin == nil ? .defaultSEPACreditTransfer : .sepaCreditTransfer
    }

    private var ausfuehrungSection: some View {
        VStack(spacing: 0) {
            Button { ausfuehrungOffen.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.sbTextSecondary)
                        .rotationEffect(.degrees(ausfuehrungOffen ? 90 : 0))
                        .frame(width: 18)
                    Text(L10n.t("Ausführung", "Execution"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.sbTextPrimary)
                    Spacer()
                    if !ausfuehrungOffen {
                        Label(ausfuehrungKurz.text, systemImage: ausfuehrungKurz.symbol)
                            .labelStyle(.titleAndIcon)
                            .font(.system(size: 12.5))
                            .foregroundColor(Self.blau)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: ausfuehrungOffen ? 36 : 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(ausfuehrungOffen ? L10n.t("geöffnet", "expanded") : ausfuehrungKurz.text)

            if ausfuehrungOffen {
                Group {
                    Divider()
                    schalter("bolt.fill", L10n.t("Echtzeitüberweisung", "Instant transfer"),
                             Binding(get: { echtzeit && scheduledDate == nil }, set: { echtzeit = $0 }))
                        .disabled(scheduledDate != nil)
                        .opacity(scheduledDate != nil ? 0.5 : 1)
                    Divider().padding(.leading, 37)
                    schalter("calendar", L10n.t("Terminüberweisung", "Scheduled transfer"),
                             Binding(get: { scheduledDate != nil }, set: { terminSetzen($0) }))
                    Divider().padding(.leading, 37)
                    if let termin = scheduledDate {
                        terminZeile(termin)
                    } else {
                        belegZeile
                    }
                }
                .disabled(phase != .idle)
            }
        }
        .background(karte())
    }

    private var ausfuehrungKurz: (text: String, symbol: String) {
        if let termin = scheduledDate {
            return (TransferScheduleHelpers.formatDateMitWochentag(termin), "calendar")
        }
        return echtzeit ? (L10n.t("Echtzeit", "Instant"), "bolt.fill")
                        : (L10n.t("Normal", "Regular"), "arrow.right")
    }

    private func terminSetzen(_ an: Bool) {
        // Die „ist raus"-Mail soll nicht für eine Überweisung rausgehen, die erst kommt.
        informRecipient = false
        customDateValue = TransferScheduleHelpers.tomorrow()
        scheduledDate = an ? customDateValue : nil
    }

    private func schalterzeile<Inhalt: View>(_ symbol: String, @ViewBuilder _ inhalt: () -> Inhalt) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundColor(.sbBlueStrong)
                .frame(width: 18)
            inhalt()
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 10)
        .frame(height: 31)
    }

    private func schalter(_ symbol: String, _ titel: String, _ wert: Binding<Bool>) -> some View {
        schalterzeile(symbol) {
            Text(titel)
            Spacer()
            anAus(titel, wert)
        }
    }

    private func anAus(_ titel: String, _ wert: Binding<Bool>) -> some View {
        Toggle(titel, isOn: wert)
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(Self.blau)
            .labelsHidden()
    }

    private func terminZeile(_ termin: Date) -> some View {
        schalterzeile("clock") {
            Text(L10n.t("Ausführung am", "Execute on"))
            Spacer()
            Button {
                customDateValue = termin
                showSchedulePicker = true
            } label: {
                HStack(spacing: 6) {
                    Text(TransferScheduleHelpers.formatDateMitWochentag(termin))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundColor(Self.blau)
                .padding(.horizontal, 10)
                .frame(height: 25)
                .background(RoundedRectangle(cornerRadius: 6).fill(Self.blau.opacity(0.1)))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showSchedulePicker, arrowEdge: .top) { schedulePickerPopover }
        }
    }

    /// Optional: Nach der Überweisung öffnet sich ein Mailentwurf mit PDF-Quittung; nichts
    /// geht ohne Zutun raus. Das Adressfeld steht in der Zeile, damit die Karte nicht wächst.
    private var belegZeile: some View {
        let titel = L10n.t("Beleg an Empfänger", "Receipt to recipient")
        return schalterzeile("envelope") {
            if informRecipient {
                TextField(L10n.t("E-Mail für den Beleg", "Email for the receipt"), text: $recipientEmail)
                    .textFieldStyle(.plain)
                    .focused($focusField, equals: .email)
                    .disableAutocorrection(true)
                    .foregroundColor(recipientEmail.isEmpty || recipientEmailIsValid ? .sbTextPrimary : .sbRedStrong)
            } else {
                Text(titel)
                Spacer()
            }
            anAus(titel, Binding(get: { informRecipient }, set: { an in
                informRecipient = an
                if an { Task { focusField = .email } }
            }))
        }
    }

    private var recipientEmailIsValid: Bool {
        let trimmed = recipientEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // Pragmatisch: ein @ + ein . danach. Mail.app validiert beim Compose nochmal.
        guard let atIdx = trimmed.firstIndex(of: "@") else { return false }
        let local = trimmed[..<atIdx]
        let domain = trimmed[trimmed.index(after: atIdx)...]
        return !local.isEmpty && domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
    }

    // MARK: - Geldfluss über dem Knopf

    private var geldfluss: some View {
        HStack(spacing: 6) {
            SenderLogo(slot: slot, size: 16)
            Text(senderMarke).lineLimit(1)
            Spacer(minLength: 2)
            pfeil
            Spacer(minLength: 2)
            Text("\(formatEUR(amountValue)) €")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .fixedSize()
            Spacer(minLength: 2)
            pfeil
            Spacer(minLength: 2)
            if let brand = recipientBrand {
                BankBrandIcon(brand: brand, size: 18)
            }
            Text(name.trimmingCharacters(in: .whitespaces)).lineLimit(1)
        }
        .font(.system(size: 12.5))
        .foregroundColor(.sbTextPrimary)
        .accessibilityElement(children: .combine)
    }

    private var pfeil: some View {
        Image(systemName: "arrow.right")
            .font(.system(size: 10))
            .foregroundColor(.sbTextSecondary)
            .accessibilityHidden(true)
    }

    /// In der engen Zeile die Marke („Sparkasse"), nicht der volle Name („Sparkasse Siegen").
    private var senderMarke: String {
        BankLogoAssets.resolve(displayName: slot?.displayName, logoID: slot?.logoId, iban: slot?.iban)?
            .displayName ?? senderBankName
    }

    private var senderBankName: String {
        // Spezifischer Bank-Name (z.B. „Sparkasse Siegen") gewinnt vor dem
        // generischen Brand-Namen aus BankLogoAssets („Sparkasse").
        slot?.displayName.nilIfEmpty
            ?? BankLogoAssets.resolve(
                displayName: slot?.displayName,
                logoID: slot?.logoId,
                iban: slot?.iban
            )?.displayName
            ?? L10n.t("Konto", "Account")
    }

    private var recipientBankName: String {
        // YAXI liefert spezifische Namen wie „Sparkasse Siegen"; das
        // gewinnt vor dem generischen BankLogoAssets-Brand-Namen.
        previewedRecipientBank?.displayName
            ?? ibanBrand?.displayName
            ?? L10n.t("Empfänger-Bank", "Recipient bank")
    }

    /// Triggert async Bank-Preview wenn IBAN nach Sync-Resolver nicht
    /// auflöst. Debounced 350ms, cancelt vorheriges Task. Lookup nur wenn
    /// IBAN ≥ 15 Zeichen (siehe YaxiService.previewBank-Gate).
    private func schedulePreviewBank() {
        previewBankTask?.cancel()
        let target = ibanClean

        // Sync-Resolver hat schon einen Treffer → kein async-Lookup nötig.
        if BankLogoAssets.find(byIBAN: target) != nil {
            previewedRecipientBank = nil
            previewedForIban = target
            return
        }

        // Zu kurz → reset.
        guard target.count >= 15 else {
            previewedRecipientBank = nil
            previewedForIban = ""
            return
        }

        // Schon für genau diese IBAN gequeried → nichts tun.
        if target == previewedForIban { return }

        // Demo-Mode: kein Routex-Call.
        if demoMode {
            previewedRecipientBank = nil
            previewedForIban = target
            return
        }

        previewBankTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            let result = await YaxiService.previewBank(iban: target)
            if Task.isCancelled { return }
            await MainActor.run {
                // Nur committen wenn IBAN sich nicht zwischenzeitlich geändert hat.
                guard target == ibanClean else { return }
                self.previewedRecipientBank = result
                self.previewedForIban = target
            }
        }
    }

    /// Versucht, einen passenden TransferRecipientKind aus den geladenen
    /// Kandidaten zu finden. Sonst Fallback auf `.privat` für die
    /// Avatar-SF-Symbol-Auswahl.
    private var recipientKindGuess: TransferRecipientKind {
        let trimmed = name.trimmingCharacters(in: .whitespaces).lowercased()
        if let match = allRecipients.first(where: {
            $0.creditorIban == ibanClean
                || $0.creditorName.lowercased() == trimmed
        }) {
            return match.kind
        }
        return .privat
    }

    private var schedulePickerPopover: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.t("TERMIN WÄHLEN", "PICK DATE"))
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundColor(.sbTextSecondary.opacity(0.85))
                .padding(.bottom, 4)

            quickPickRow(L10n.t("Morgen", "Tomorrow"),
                         date: TransferScheduleHelpers.tomorrow())
            quickPickRow(L10n.t("In 7 Tagen", "In 7 days"),
                         date: TransferScheduleHelpers.in7Days())
            quickPickRow(L10n.t("1. nächsten Monat", "1st of next month"),
                         date: TransferScheduleHelpers.firstOfNextMonth())

            Divider().padding(.vertical, 4)

            HStack(spacing: 8) {
                DatePicker("",
                           selection: $customDateValue,
                           in: TransferScheduleHelpers.today()...,
                           displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.compact)
                Button(L10n.t("OK", "OK")) {
                    scheduledDate = customDateValue
                    showSchedulePicker = false
                }
            }
        }
        .padding(12)
        .frame(width: 280)
    }

    private func quickPickRow(_ label: String, date: Date) -> some View {
        Button(action: {
            scheduledDate = date
            showSchedulePicker = false
        }) {
            HStack {
                Text(label)
                    .font(.system(size: 12.5))
                    .foregroundColor(.sbTextPrimary)
                Spacer()
                Text(TransferScheduleHelpers.formatDateDisplay(date))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(.sbTextSecondary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Footer (3 Phasen + sending/terminal)

    @ViewBuilder
    private var footer: some View {
        switch phase {
        case .idle:                     footerIdle
        case .confirm:                  footerConfirm
        case .delaying:                 footerDelaying
        case .sending:                  footerSending
        case .sent:                     footerSent
        case .mayHaveBeenExecuted,
             .warteBeendet,
             .failed:                   footerTerminal
        }
    }

    /// Warum der Knopf gesperrt ist oder der letzte Versuch nicht ging.
    private var hinweis: String? {
        if let bodyError { return bodyError }
        guard phase == .idle, recipientReady, amountExceedsDispoLimit, let s = spielraum else { return nil }
        return Spielraum.hinweis(s.lage(Spielraum.cent(amountValue))) { formatEUR(Decimal($0) / 100) + " €" }
    }

    private var footerIdle: some View {
        VStack(spacing: 10) {
            Group {
                if let hinweis {
                    Text(hinweis)
                        .font(.system(size: 11.5))
                        .foregroundColor(.sbRedStrong)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                } else if canSubmit {
                    VStack(spacing: 6) {
                        if let spielraumHinweis {
                            Text(spielraumHinweis)
                                .font(.system(size: 11.5))
                                .foregroundColor(.sbOrangeStrong)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                        }
                        geldfluss
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 18)
            Button {
                guard canSubmit else { return }
                confirmedSourceSlotId = slotId   // Quellkonto einfrieren
                phase = .confirm
                bodyError = nil
            } label: {
                HStack(spacing: 8) {
                    Text(scheduledDate == nil
                         ? L10n.t("Überweisung prüfen", "Review transfer")
                         : L10n.t("Terminüberweisung prüfen", "Review scheduled transfer"))
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold))
                }
            }
            .buttonStyle(HauptknopfStil())
            .disabled(!canSubmit)
        }
        .padding(.top, 8)
    }

    private var footerConfirm: some View {
        VStack(alignment: .leading, spacing: 8) {
            (
                Text("\(formatEUR(amountValue)) €").font(.system(size: 12, weight: .semibold).monospacedDigit())
                + Text(" " + L10n.t("an", "to") + " ")
                + Text(name.trimmingCharacters(in: .whitespaces)).font(.system(size: 12, weight: .semibold))
                + Text(" · ")
                + Text(scheduleSuffix)
                // Zuletzt, weil der Zweck lang sein kann und dann gekürzt wird.
                + Text(purpose.nilIfEmpty.map { " · \u{201E}\($0)\u{201C}" } ?? "")
            )
            .font(.system(size: 12))
            .foregroundColor(.sbTextSecondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(L10n.t("Zurück", "Back")) { phase = .idle; confirmedSourceSlotId = nil }
                    .buttonStyle(SecondaryActionStyle())
                    .keyboardShortcut(.cancelAction)
                Button(action: {
                    // Race-Schutz: phase synchron umstellen, BEVOR der Task
                    // startet. Zweiter Klick / Enter findet phase != .confirm
                    // vor und fällt durch das guard.
                    guard phase == .confirm else { return }
                    if transferDelaySeconds > 0 {
                        startSendDelay()
                    } else {
                        phase = .sending
                        // Festhalten, damit „Warten beenden" sie erreichen kann. Ohne den
                        // Griff lief der Sendevorgang bis zu 180 Abfragerunden weiter und
                        // hielt dabei die Bankverbindung besetzt.
                        sendTask = Task { await performSend() }
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "paperplane.fill").font(.system(size: 11, weight: .semibold))
                        Text(L10n.t("Bestätigen", "Confirm"))
                    }
                }
                .buttonStyle(HauptknopfStil())
                .keyboardShortcut(.defaultAction)
                .disabled(phase != .confirm)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 10)
    }

    private var footerDelaying: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "timer")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.sbBlueStrong)
                Text(L10n.t(
                    "Sende in \(delayRemaining)s – du kannst noch abbrechen.",
                    "Sending in \(delayRemaining)s – you can still cancel."
                ))
                    .font(.system(size: 12))
                    .foregroundColor(.sbTextSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }

            // Countdown-Bar (visueller Fortschritt)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.sbBorder)
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.sbBlueStrong)
                        .frame(width: geo.size.width * delayProgress)
                        .animation(.linear(duration: 0.5), value: delayRemaining)
                }
            }
            .frame(height: 3)

            HStack(spacing: 8) {
                Spacer()
                Button(action: { cancelSendDelay() }) {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.t("Abbrechen (\(delayRemaining)s)",
                                    "Cancel (\(delayRemaining)s)"))
                            .monospacedDigit()
                    }
                }
                .buttonStyle(HauptknopfStil())
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 10)
    }

    private var delayProgress: CGFloat {
        guard transferDelaySeconds > 0 else { return 0 }
        let total = CGFloat(transferDelaySeconds)
        let remaining = CGFloat(delayRemaining)
        return max(0, min(1, (total - remaining) / total))
    }

    private func startSendDelay() {
        let total = transferDelaySeconds
        delayRemaining = total
        phase = .delaying
        delayTask?.cancel()
        delayTask = Task { @MainActor in
            for tick in stride(from: total, through: 1, by: -1) {
                self.delayRemaining = tick
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            // Countdown abgelaufen → senden
            self.delayRemaining = 0
            self.phase = .sending
            await self.performSend()
        }
    }

    private func cancelSendDelay() {
        delayTask?.cancel()
        delayTask = nil
        delayRemaining = 0
        phase = .confirm
    }

    private var footerSending: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(freigabeHinweis ?? L10n.t("Übertrage an Bank…", "Submitting to bank…"))
                .font(.system(size: 12, weight: freigabeHinweis == nil ? .regular : .medium))
                .foregroundColor(freigabeHinweis == nil ? .sbTextSecondary : .sbTextPrimary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            // Ohne diesen Knopf blieb nur Warten: Wer die Freigabe in der Banking-App
            // nicht erteilt, sah bis zu einer Viertelstunde „Übertrage an Bank…", und
            // solange war die Bankverbindung für Abrufe gesperrt.
            Button(L10n.t("Warten beenden", "Stop waiting")) {
                delayTask?.cancel()
                sendTask?.cancel()
                phase = .warteBeendet
            }
            .buttonStyle(SecondaryActionStyle())
        }
        .padding(.top, 10)
    }

    private var footerSent: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 26))
                    .foregroundColor(.sbGreenStrong)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sentTitle)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                    Text(sentSubtitle)
                        .font(.system(size: 11))
                        .foregroundColor(.sbTextSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button(L10n.t("Neue Überweisung", "New transfer")) { resetForNext() }
                    .buttonStyle(SecondaryActionStyle())
                Spacer()
                Button(L10n.t("Schließen", "Close")) { onClose() }
                    .buttonStyle(SecondaryActionStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.top, 10)
    }

    private var footerTerminal: some View {
        HStack {
            Spacer()
            Button(L10n.t("Schließen", "Close")) { onClose() }
                .buttonStyle(SecondaryActionStyle())
                .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 10)
    }

    // MARK: - Terminal view

    private func terminalView(icon: String, tint: Color, title: String, message: String, detail: String?) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundColor(tint)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .multilineTextAlignment(.center)
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(.sbTextSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            if let d = detail, !d.isEmpty {
                Text(d)
                    .font(.system(size: 11))
                    .foregroundColor(.sbTextSecondary)
                    .padding(.horizontal, 8)
                    .multilineTextAlignment(.center)
            }
            if demoMode {
                Text(L10n.t("(Demo-Mode – keine echte Bank-Aktion)",
                            "(Demo mode – no real bank action)"))
                    .font(.system(size: 11))
                    .foregroundColor(.sbTextSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .padding(.horizontal, 22)
    }

    // MARK: - Confirm/Sent helper texts

    private var scheduleSuffix: String {
        if let d = scheduledDate {
            return L10n.t("am \(TransferScheduleHelpers.formatDateDisplay(d))",
                          "on \(TransferScheduleHelpers.formatDateDisplay(d))")
        }
        return echtzeit
            ? L10n.t("in Echtzeit, wenn die Bank es kann", "instant if the bank supports it")
            : L10n.t("als normale Überweisung", "as a regular transfer")
    }

    private var sentTitle: String {
        let n = name.trimmingCharacters(in: .whitespaces)
        if scheduledDate == nil {
            return L10n.t("\(formatEUR(amountValue)) € an \(n) gesendet",
                          "€ \(formatEUR(amountValue)) sent to \(n)")
        }
        return L10n.t("\(formatEUR(amountValue)) € an \(n) terminiert",
                      "€ \(formatEUR(amountValue)) scheduled to \(n)")
    }

    private var sentSubtitle: String {
        if let d = scheduledDate {
            return L10n.t("Ausführung am \(TransferScheduleHelpers.formatDateDisplay(d))",
                          "executes on \(TransferScheduleHelpers.formatDateDisplay(d))")
        }
        if !echtzeit {
            return L10n.t("als normale Überweisung, meist am nächsten Bankarbeitstag auf dem Konto",
                          "as a regular transfer, usually there on the next banking day")
        }
        return L10n.t("in Sekunden auf dem Konto, ohne Echtzeit meist am nächsten Bankarbeitstag",
                      "there in seconds, without instant usually on the next banking day")
    }

    // MARK: - Autocomplete actions

    private func pickAC(_ c: TransferRecipientCandidate) {
        name = c.creditorName
        iban = formatIbanGroups(c.creditorIban)
        ibanTouched = true     // gefüllter Wert ist per Definition gültig
        nameFocused = false    // blurrt; User kann zum Betrag tabben
        // Häufigsten Betrag + letzten Verwendungszweck mit anbieten (werden von
        // `loadOutgoingRecipientCandidates` ohnehin geliefert). Nur füllen, wenn der
        // Nutzer die Felder noch nicht selbst angefasst hat — nie überschreiben.
        if amountInput.trimmingCharacters(in: .whitespaces).isEmpty,
           let amount = c.mostFrequentAmount {
            let value = NSDecimalNumber(decimal: amount).doubleValue
            amountInput = QuickSendFormatting.sanitizeAmountInput(
                String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",")
            )
        }
        if purpose.trimmingCharacters(in: .whitespaces).isEmpty,
           let last = c.lastRemittance?.trimmingCharacters(in: .whitespacesAndNewlines),
           !last.isEmpty {
            purpose = last
        }
        // Spec: nach Pick darauf folgender Tab geht zu IBAN, das bereits
        // gefüllt ist; User tabbt erneut zu Amount. Wir lassen die
        // Browser-Default-Tab-Order so wie sie ist.
    }

    private func stepHighlight(by delta: Int) -> KeyPress.Result {
        let n = acMatches.count
        guard n > 0 else { return .ignored }
        acHighlightIndex = (acHighlightIndex + delta + n) % n
        return .handled
    }

    private func acceptHighlightedAC() {
        guard !acMatches.isEmpty else { return }
        let idx = max(0, min(acHighlightIndex, acMatches.count - 1))
        pickAC(acMatches[idx])
    }

    // MARK: - Actions

    private func loadInitial() async {
        let bankId = demoMode ? "demo" : "primary"
        let loaded = (try? TransferRecipientStore.loadCandidates(
            slotId: slotId, quellIban: slot?.iban, bankId: bankId
        )) ?? []
        // Ganzen Block parsen (Name/IBAN/Betrag/Zweck) — auch wenn alles in einem
        // Rutsch kopiert wurde. Kein Logging: Pasteboard kann sensibel sein.
        let parsedClipboard = NSPasteboard.general.string(forType: .string)
            .map(TransferClipboardParser.parse)
            .flatMap { $0.isUseful ? $0 : nil }
        await MainActor.run {
            self.allRecipients = loaded
            // Banner nur einblenden wenn der User noch nichts ins IBAN-Feld
            // getippt hat — sonst nervig.
            if self.ibanClean.isEmpty {
                self.clipboardParsed = parsedClipboard
            }
        }
    }

    private func resetForNext() {
        name = ""
        iban = ""
        ibanTouched = false
        amountInput = ""
        purpose = ""
        scheduledDate = nil
        echtzeit = true
        ausfuehrungOffen = false
        showSchedulePicker = false
        bodyError = nil
        informRecipient = false
        recipientEmail = ""
        delayTask?.cancel()
        delayTask = nil
        delayRemaining = 0
        phase = .idle
        confirmedSourceSlotId = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            nameFocused = true
        }
    }

    private func performSend() async {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let request: TransferRequest
        do {
            request = try TransferRequest(
                creditorName: trimmedName,
                creditorIban: ibanClean,
                amountEUR: amountValue,
                remittance: purpose.nilIfEmpty,
                endToEndId: TransferRequest.neueEndToEndId()
            )
        } catch let err as TransferRequestError {
            await MainActor.run { bodyError = err.localizedHint; phase = .idle }
            return
        } catch {
            await MainActor.run { bodyError = error.localizedDescription; phase = .idle }
            return
        }

        // Quellkonto-Kontext prüfen: das beim Bestätigen eingefrorene Konto muss noch
        // das aktive sein. Schützt vor einem Slot-Wechsel zwischen Bestätigung und
        // Versand (z.B. über Menüleiste/Hotkey) — sonst würde von Konto B statt A gesendet.
        if let frozen = confirmedSourceSlotId, frozen != slotId {
            await MainActor.run {
                bodyError = L10n.t("Quellkonto hat sich geändert – Überweisung abgebrochen.",
                                   "Source account changed – transfer cancelled.")
                phase = .idle
                confirmedSourceSlotId = nil
            }
            return
        }

        // Hard-Limit unmittelbar vor dem Bankaufruf erneut prüfen (Defense-in-Depth):
        // `canSubmit` sperrt den Button bereits, aber Confirm-/Delay-Pfad kann
        // `performSend` auch sonst erreichen. Nur bei bekanntem Saldo blockieren.
        if amountExceedsDispoLimit {
            await MainActor.run {
                bodyError = L10n.t("Betrag übersteigt den verfügbaren Rahmen (inkl. Dispo).",
                                   "Amount exceeds the available limit (incl. overdraft).")
                phase = .idle
            }
            return
        }

        // Demo-Mode: kein Master-Passwort, keine Credentials — `YaxiService.sendTransfer`
        // short-circuited zu `.demoSuccess`. PDF/Mail-Quittung läuft normal.
        let userId: String
        let password: String
        if demoMode {
            userId = ""
            password = ""
        } else {
            guard let pw = requestMasterPassword() else {
                await MainActor.run { phase = .idle }
                return
            }
            do {
                let creds = try CredentialsStore.load(masterPassword: pw)
                userId = creds.userId
                password = creds.password
            } catch {
                await MainActor.run {
                    bodyError = L10n.t("Falsches Master-Passwort.", "Wrong master password.")
                    phase = .idle
                }
                return
            }
        }

        let hinweisSetzen = $freigabeHinweis
        let anzeige: @Sendable (SCAMethodHint) -> Void = { hint in
            Task { @MainActor in
                if case .decoupledApproval(let bankhinweis, let verfahren) = hint {
                    hinweisSetzen.wrappedValue = SetupProgress
                        .requestingApproval(bankhinweis: bankhinweis, verfahren: verfahren).subtitle
                } else {
                    hinweisSetzen.wrappedValue = nil
                }
            }
        }
        defer { freigabeHinweis = nil }
        do {
            let outcome = try await YaxiService.$freigabeAnzeige.withValue(anzeige) {
                try await YaxiService.sendTransfer(
                    request: request,
                    userId: userId,
                    password: password,
                    requestedExecutionDate: scheduledDate,
                    produkt: Self.produkt(echtzeit: echtzeit, termin: scheduledDate)
                )
            }
            await MainActor.run {
                // Hat der Nutzer das Warten beendet, meldet der Dienst einen Fehlschlag —
                // er hat ja keine Bestätigung bekommen. Das ist aber kein Fehler, und
                // „fehlgeschlagen" wäre hier die falsche Auskunft: Der Auftrag liegt bei
                // der Bank. Der Zustand steht schon, er darf nur nicht überschrieben werden.
                if Task.isCancelled { phase = .warteBeendet; return }
                if outcome.ok {
                    phase = .sent
                    triggerRecipientEmailIfRequested(request: request)
                    onTransferSucceeded?(request)
                } else if outcome.mayHaveBeenExecuted {
                    // Erst der Satz des Dienstes: Er sagt, warum es unklar ist. Bis 2.4.0
                    // stand hier nur `error`, und das ist beim Warten auf die Freigabe leer.
                    phase = .mayHaveBeenExecuted(outcome.userMessage ?? outcome.error ?? "")
                } else {
                    phase = .failed(outcome.userMessage
                                    ?? outcome.error
                                    ?? L10n.t("Unbekannter Fehler.", "Unknown error."))
                }
            }
        } catch {
            await MainActor.run { phase = .failed(error.localizedDescription) }
        }
    }

    /// Generiert PDF-Quittung + öffnet Mail-Compose-Fenster, wenn der User
    /// Empfänger informieren aktiviert hat. Best-effort — Fehler hier dürfen
    /// die erfolgreiche Überweisung nicht überschreiben.
    private func triggerRecipientEmailIfRequested(request: TransferRequest) {
        guard informRecipient, recipientEmailIsValid else { return }
        let receipt = TransferEmailService.Receipt(
            amountEUR: request.amountEUR,
            recipientName: request.creditorName,
            recipientIban: request.creditorIban,
            purpose: request.remittance,
            scheduledDate: scheduledDate,
            senderBankName: senderBankName,
            senderSlotNickname: slot?.nickname?.nilIfEmpty,
            recipientBankName: recipientBankName.isEmpty ? nil : recipientBankName,
            executedAt: Date()
        )
        guard let pdfURL = TransferEmailService.writePDFReceipt(receipt) else {
            AppLogger.log("triggerRecipientEmail: PDF render failed", category: "Transfer", level: "WARN")
            return
        }
        _ = TransferEmailService.composeReceiptEmail(
            to: recipientEmail.trimmingCharacters(in: .whitespacesAndNewlines),
            recipientName: request.creditorName,
            amountEUR: request.amountEUR,
            pdfURL: pdfURL,
            senderSlotNickname: slot?.nickname?.nilIfEmpty,
            scheduledDate: scheduledDate
        )
    }

    // MARK: - Sanitizers

    private func sanitizeIban(_ s: String) -> String {
        // Erlaubt: A-Z, 0-9, Spaces. Alles andere strippen, uppercase,
        // dann in 4er-Gruppen formatieren.
        let filtered = s.uppercased().filter { c in
            c.isLetter || c.isNumber || c == " "
        }
        let clean = filtered.replacingOccurrences(of: " ", with: "")
        return formatIbanGroups(clean)
    }

    private func sanitizeDecimal(_ s: String) -> String {
        var r = s.filter { "0123456789,.".contains($0) }
        r = r.replacingOccurrences(of: ".", with: ",")
        if let firstComma = r.firstIndex(of: ",") {
            let before = r[..<firstComma]
            let after = r[r.index(after: firstComma)...].replacingOccurrences(of: ",", with: "")
            r = before + "," + after.prefix(2)
        }
        return String(r)
    }

    /// SEPA-PAIN.001: a-zA-Z0-9 + space + - / ? : ( ) , . ' und Umlaute.
    /// Max 140 Zeichen.
    private func sanitizePurpose(_ s: String) -> String {
        let extras: Set<Character> = [
            " ", "+", "-", "/", "?", ":", "(", ")", ",", ".", "'",
            "ä", "ö", "ü", "Ä", "Ö", "Ü", "ß"
        ]
        let filtered = s.filter { c in
            c.isLetter || c.isNumber || extras.contains(c)
        }
        return String(filtered.prefix(140))
    }

    // MARK: - Formatters

    private static let eurFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        f.usesGroupingSeparator = true
        return f
    }()

    fileprivate func formatEUR(_ amount: Decimal) -> String {
        Self.eurFormatter.string(from: NSDecimalNumber(decimal: amount)) ?? "\(amount)"
    }

    fileprivate func formatAmountForInput(_ amount: Decimal) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        f.usesGroupingSeparator = false
        return f.string(from: NSDecimalNumber(decimal: amount)) ?? "\(amount)"
    }
}

// MARK: - Autocomplete row

private struct AutocompleteRow: View {
    let candidate: TransferRecipientCandidate
    let highlighted: Bool
    let onPick: () -> Void
    let onHover: () -> Void

    private var bank: BankLogoAssets.BankBrand? {
        BankLogoAssets.resolve(displayName: nil, logoID: nil, iban: candidate.creditorIban)
    }

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 10) {
                if let bank {
                    BankBrandIcon(brand: bank, size: 22)
                } else {
                    MerchantOrPersonIcon(name: candidate.creditorName, kind: candidate.kind, size: 22)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        // Passt der Bankname nicht, fällt er ganz weg. Das Logo bleibt.
                        ViewThatFits(in: .horizontal) {
                            if let bank {
                                Text("\(Text(candidate.creditorName).fontWeight(.medium).foregroundColor(.sbTextPrimary))  ·  \(bank.displayName)")
                            }
                            Text(candidate.creditorName).fontWeight(.medium).foregroundColor(.sbTextPrimary)
                        }
                        .font(.system(size: 12.5))
                        Spacer(minLength: 4)
                        if !candidate.lastBookingDate.isEmpty {
                            Text(L10n.t("Zuletzt \(candidate.lastDateLabel())",
                                        "Last \(candidate.lastDateLabel())"))
                                .font(.system(size: 11))
                                .fixedSize()
                        }
                    }
                    .foregroundColor(.sbTextSecondary)
                    Text(formatIbanGroups(candidate.creditorIban))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundColor(.sbTextPrimary)
                }
                .lineLimit(1)
            }
            .padding(.leading, 11)
            .padding(.trailing, 14)
            .frame(height: 53)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(highlighted ? Color(nsColor: .systemBlue).opacity(0.13) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { onHover() } }
    }
}

// MARK: - Shared atoms

private struct MerchantOrPersonIcon: View {
    let name: String
    let kind: TransferRecipientKind
    let size: CGFloat

    @ObservedObject private var logoService = MerchantLogoService.shared

    private var key: String {
        logoService.effectiveLogoKey(
            normalizedMerchant: name.lowercased(),
            empfaenger: name,
            verwendungszweck: ""
        )
    }

    private var fallbackSymbol: String {
        switch kind {
        case .versicherung: return "shield"
        case .abo:          return "play.rectangle"
        case .vermieter:    return "house"
        case .online:       return "cart"
        case .privat:       return "person.crop.circle.fill"
        }
    }

    var body: some View {
        Group {
            if let img = logoService.image(for: key) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .shadow(color: .black.opacity(0.12), radius: 1.5, x: 0, y: 1)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.7, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: size, height: size)
            }
        }
        .onAppear { logoService.preload(normalizedMerchant: key) }
    }
}

/// Bank-Logo eines BankSlot. Resolves brand via BankLogoAssets, falls
/// kein Brand erkannt wird → SF-Symbol Fallback.
private struct SenderLogo: View {
    let slot: BankSlot?
    var size: CGFloat = 24

    @ObservedObject private var store = BankLogoStore.shared

    private var brand: BankLogoAssets.BankBrand? {
        BankLogoAssets.resolve(
            displayName: slot?.displayName,
            logoID: slot?.logoId,
            iban: slot?.iban
        )
    }

    var body: some View {
        Group {
            if let brand, let img = store.image(for: brand) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: "creditcard.fill")
                    .font(.system(size: size * 0.55, weight: .medium))
                    .foregroundColor(.sbTextSecondary)
                    .frame(width: size, height: size)
            }
        }
        .onAppear { store.preload(brand: brand) }
    }
}

private struct BankBrandIcon: View {
    let brand: BankLogoAssets.BankBrand
    let size: CGFloat

    @ObservedObject private var store = BankLogoStore.shared

    var body: some View {
        Group {
            if let img = store.image(for: brand) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: "building.columns.fill")
                    .font(.system(size: size * 0.65))
                    .foregroundColor(.sbTextSecondary)
                    .frame(width: size, height: size)
            }
        }
        .onAppear { store.preload(brand: brand) }
    }
}

/// „🎭 Demo" – das Kennzeichen, dass hier nichts echt ist.
///
/// Nicht mehr `private`, weil es dieselbe Marke auch im Flyout und über der
/// Umsatzliste braucht: Bis 2.2.2 stand sie nur in diesem Blatt und im Tooltip des
/// Menuleistensymbols. Ein Nutzer richtete darauf hin seine Bank ein, sah ein Jahr
/// erfundener Umsätze und hielt sie für seine (gemeldet am 16.11.2026).
struct DemoBadge: View {
    var body: some View {
        Text("🎭 Demo")
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(.sbTextSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6).fill(Color.sbSurfaceSoft)
            )
    }
}

/// Der eine Knopf, der den nächsten Schritt auslöst: volle Breite, 36 pt.
private struct HauptknopfStil: ButtonStyle {
    @Environment(\.isEnabled) private var aktiv

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(aktiv ? .white : .sbTextSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(aktiv ? Color(nsColor: .systemBlue) : Color.sbBorder)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

private struct SecondaryActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5))
            .foregroundColor(.sbTextPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(configuration.isPressed
                          ? Color.sbSurfaceSoft.opacity(0.7)
                          : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.sbBorder, lineWidth: 0.5)
            )
    }
}

// MARK: - IBAN-Helpers

/// Formatiert IBAN in 4er-Gruppen für die Anzeige im Input.
private func formatIbanGroups(_ raw: String) -> String {
    let clean = raw.replacingOccurrences(of: " ", with: "").uppercased()
    var out = ""
    for (i, c) in clean.enumerated() {
        if i > 0, i % 4 == 0 { out.append(" ") }
        out.append(c)
    }
    return out
}
