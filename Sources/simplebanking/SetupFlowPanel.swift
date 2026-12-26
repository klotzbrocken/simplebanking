import AppKit
import MoneyMoneyForm
import SwiftUI
import Foundation
import RoutexClient

enum SetupProgress: Sendable {
    case discoveringBank
    /// Neutral, solange die SCA-Methode noch nicht bekannt ist (vor `fetchAccounts`).
    case authenticating
    /// Bank verlangt einen Tipp-Code (TAN/PIN) — KEINE App-Freigabe.
    case enteringCode
    /// Push-/App-Freigabe. `bankhinweis` ist der Satz der Bank selbst, `verfahren`
    /// der Name, den sie ihrem Verfahren gibt — beides kann fehlen, dann bleibt es
    /// beim allgemeinen Text.
    case requestingApproval(bankhinweis: String?, verfahren: String?)
    /// `konto` ist der Name, den die Bank dem gewählten Konto gibt — er steht erst ab
    /// hier fest (die Kontenauswahl liegt davor). Ohne ihn stand im Fortschritt nur der
    /// Schritt, und wer wie am 07.11.2026 gemeldet knapp vier Minuten auf eine
    /// Redirect-Bank wartet, sieht nicht, worauf.
    case fetchingBalance(konto: String?)
    case requestingTransactionApproval(konto: String?)
    case fetchingTransactions
    case savingCredentials

    var displayText: String {
        switch self {
        case .discoveringBank: return L10n.t("Bank wird gesucht…", "Searching for bank…")
        case .authenticating: return L10n.t("Sicherheitsfreigabe…", "Security check…")
        case .enteringCode: return L10n.t("Code eingeben", "Enter code")
        case .requestingApproval: return L10n.t("Freigabe angefordert…", "Approval requested…")
        case .fetchingBalance(let konto):
            return Self.mitKonto(L10n.t("Kontostand wird abgerufen…", "Fetching balance…"), konto)
        case .requestingTransactionApproval(let konto):
            return Self.mitKonto(L10n.t("Umsätze werden geladen…", "Loading transactions…"), konto)
        case .fetchingTransactions: return L10n.t("Umsätze werden geladen…", "Loading transactions…")
        case .savingCredentials: return L10n.t("Daten werden gespeichert…", "Saving data…")
        }
    }

    /// Hängt den Kontonamen an, wenn die Bank einen geliefert hat. Lange Namen bleiben
    /// draußen: Die Zeile ist eine Zeile, und der Schritt ist die Hauptsache.
    private static func mitKonto(_ text: String, _ konto: String?) -> String {
        guard let name = konto?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.count <= 30 else { return text }
        return text.replacingOccurrences(of: "…", with: "") + " – " + name + "…"
    }

    var subtitle: String {
        switch self {
        case .authenticating:
            return L10n.t("Schritt 1 von 3 · Bitte folge den Anweisungen deiner Bank",
                          "Step 1 of 3 · Please follow your bank's instructions")
        case .fetchingBalance:
            return L10n.t("Schritt 2 von 3 · Bitte warten…", "Step 2 of 3 · Please wait…")
        case .requestingTransactionApproval:
            return L10n.t("Schritt 3 von 3 · Für ältere Umsätze fragt deine Bank vielleicht noch einmal",
                          "Step 3 of 3 · Your bank may ask again for older transactions")
        case .enteringCode:
            return L10n.t("Bitte gib den von der Bank angeforderten Code in das Feld ein",
                          "Please enter the code requested by your bank")
        case .requestingApproval(let bankhinweis, let verfahren):
            // Der Satz der Bank zuerst: Sie weiß, wie ihre App heißt und was dort zu
            // tun ist. Erst danach unser Ersatz mit dem Verfahrensnamen.
            if let eigener = bankhinweis?.trimmingCharacters(in: .whitespacesAndNewlines),
               !eigener.isEmpty, eigener.count <= 200 {
                return eigener
            }
            return Verfahrensname.hinweis(verfahren: verfahren)
        default:
            return L10n.t("Bitte warten…", "Please wait…")
        }
    }

    var iconName: String {
        switch self {
        case .authenticating: return "lock.shield.fill"
        case .enteringCode: return "keyboard.fill"
        case .requestingApproval: return "bell.circle.fill"
        case .fetchingBalance: return "arrow.triangle.2.circlepath.circle.fill"
        case .requestingTransactionApproval: return "arrow.triangle.2.circlepath"
        default: return "arrow.triangle.2.circlepath.circle.fill"
        }
    }
}

/// Welche SCA-Methode `handleSCA` gerade anfordert — damit die Setup-UI den
/// Fortschrittstext passend setzt (Code-Eingabe vs. App-Freigabe).
enum SCAMethodHint: Sendable {
    case fieldInput        // Tipp-TAN/PIN → „Code eingeben"
    /// Push/Decoupled → „Banking-App öffnen…". Trägt mit, was die Bank dazu
    /// geschickt hat; vorher wurde beides verworfen.
    case decoupledApproval(bankhinweis: String?, verfahren: String?)
}

struct SetupConnectOptions: Sendable {
    var diagnosticsEnabled: Bool = false
    var onProgress: (@Sendable (SetupProgress) -> Void)?
    var onPickAccount: (@Sendable ([RoutexModels.Account]) async -> [RoutexModels.Account]?)?
}

struct SetupConnectActionError: LocalizedError {
    let message: String
    let diagnosticsLogURL: URL?

    var errorDescription: String? {
        message
    }
}

enum SetupWizardOutcome {
    case realBanking(masterPassword: String, bank: DiscoveredBank)
    case demoMode
    /// Nutzer hat im „Konto hinzufügen"-Dialog einen Händler gewählt (REWE/dm/Amazon).
    case merchant(SlotSource)
    case cancelled
}

@MainActor
final class SetupWizardPanel: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    typealias ConnectAction = @Sendable (CredentialsPanel.Result, String?, SetupConnectOptions, String) async throws -> DiscoveredBank

    private enum Step {
        case welcome
        case masterPassword
        /// „MoneyMoney gefunden — übernehmen?" samt Kennwortfeld. Nur wenn die
        /// Datenbank am üblichen Ort liegt; sonst führt der Assistent wie bisher
        /// direkt in die Banksuche.
        case moneymoneyAngebot
        /// Die Konten aus MoneyMoney, die YAXI erreichen kann — und mit Begründung
        /// die, die es nicht kann.
        case moneymoneyKonten
        case bankSearch
        case credentials
        case connecting
        case accountPicker
        case onboarding(page: Int)
    }

    private struct ButtonRow {
        let stack: NSStackView
        let back: NSButton
        let primary: NSButton
    }

    private let panel: NSPanel
    private let rootStack = NSStackView()
    private let connectAction: ConnectAction
    // Dieselbe Größe wie der Folge-Assistent (`InitialSetupExtensionPanel`): Beide
    // Fenster gehören zu einer Einrichtung und standen vorher 20 × 40 pt auseinander
    // — beim Übergang sprang das Fenster. Gemeldet am 11.11.2026.
    private let panelWidth: CGFloat = InitialSetupExtensionPanel.fensterBreite
    private let panelHeight: CGFloat = InitialSetupExtensionPanel.fensterHoehe
    private let fieldWidth: CGFloat = InitialSetupExtensionPanel.fensterBreite - 80

    private var step: Step = .welcome
    private var selectedConnection: ConnectionInfo?          // selected YAXI bank
    private var filteredConnections: [ConnectionInfo] = []   // live search results
    private var completedBank: DiscoveredBank?
    private var connectTask: Task<Void, Never>?
    private var discoverTask: Task<Void, Never>? = nil
    private var searchDebounceTask: Task<Void, Never>? = nil
    private var discoverResult: DiscoveredBank? = nil
    private var hasFailedOnce: Bool = false
    private var diagnosticsLoggingEnabled: Bool = false
    private var latestDiagnosticsLogURL: URL?

    // Wizard-specific state
    private var collectedMasterPassword: String? = nil
    private var existingMasterPassword: String? = nil  // non-nil when adding a second account
    private var outcome: SetupWizardOutcome = .cancelled
    var collectedNickname: String? = nil              // optional per-account short label
    private weak var nicknameTextField: NSTextField?

    // MoneyMoney-Import
    private let mmKennwortField = NSSecureTextField(string: "")
    private let mmMeldungLabel = NSTextField(labelWithString: "")
    private let mmSpinner = NSProgressIndicator()
    private weak var mmLesenBtn: NSButton?
    private var mmTreffer: [MoneyMoneyTreffer] = []
    private var mmAbsagen: [MoneyMoneyAbsage] = []
    private var mmVerbindungen: [String: ConnectionInfo] = [:]
    private var mmCheckboxes: [NSButton] = []
    private var mmTask: Task<Void, Never>? = nil
    /// Selbst gewählte MoneyMoney-Datei; `nil` heißt „der übliche Ort".
    ///
    /// Gebraucht, sobald die Datenbank nicht dort liegt, wo der Container sie
    /// erwartet — eine aus einer Sicherung geholte Kopie, eine zweite Datei, oder
    /// MoneyMoney aus einer Quelle, die woanders ablegt. Gemeldet am 11.11.2026.
    private var mmDatenbank: URL?
    private let mmDateiLabel = NSTextField(labelWithString: "")
    /// Der Auszug bleibt für diesen Lauf im Speicher: Der Verlauf wird erst nach der
    /// Zwei-Faktor-Anmeldung und dem ersten Abruf übernommen, und bis dahin soll der
    /// Nutzer sein MoneyMoney-Kennwort nicht ein zweites Mal tippen. Gespeichert
    /// wird er nicht — in der Quelldatei liegt die Bank-PIN.
    private var mmAuszug: MoneyMoneyAuszug? = nil
    /// Hat der Nutzer den Import auf der ersten Seite gewählt?
    ///
    /// Bis zum 11.11.2026 kam der Schritt **immer**, sobald eine MoneyMoney-Datenbank
    /// auf dem Rechner lag. Das ist ein Angebot, das sich niemand ausgesucht hat, und
    /// es steht zwischen dem Nutzer und dem, weswegen er die App geöffnet hat. Jetzt
    /// ist er ein dritter Weg auf der Willkommensseite, neben „Sicherung einspielen".
    private var mmGewaehlt = false
    /// Was aus MoneyMoney wurde — steht auf der Erfolgsseite, sobald es feststeht.
    /// Ohne diese Zeile läuft der Import vollständig unsichtbar ab, und der Nutzer
    /// erfährt nie, ob sein Verlauf angekommen ist.
    /// Die IBANs, die der Nutzer im Kontoauswahl-Schritt angekreuzt hat. Erst wenn
    /// die Verbindung steht, werden die zugehörigen Vorhaben-Einträge abgehakt.
    private var mmZuletztGewaehlteIbans: Set<String> = []

    // Master password step controls
    private let masterPassField = NSSecureTextField(string: "")
    private let masterConfirmField = NSSecureTextField(string: "")
    private let masterMatchLabel = NSTextField(labelWithString: "")
    private weak var masterNextBtn: NSButton?
    private var strengthBars: [NSView] = []

    // Reused controls for state persistence across step transitions.
    private let bankSearchField = NSSearchField(string: "")
    private let bankPopup = NSPopUpButton()
    private let credentialsStatusLabel = NSTextField(labelWithString: "")
    private let searchHelperLabel = NSTextField(labelWithString: "")
    private let selectedBankLabel = NSTextField(labelWithString: "")
    private let selectedBankChipView = NSView()
    private let selectedBankChipLabel = NSTextField(labelWithString: "")
    private let ibanField = NSTextField(string: "")
    private let userField = NSTextField(string: "")
    private let passField = NSSecureTextField(string: "")
    private let rememberToggle = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let approvalSpinner = NSProgressIndicator()
    private let approvalTitleLabel = NSTextField(labelWithString: "")
    private let approvalSubtitleLabel = NSTextField(labelWithString: "")
    private let approvalIconView = NSImageView()
    private let successSubtitleLabel = NSTextField(labelWithString: "")
    private let diagnosticsToggle = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let diagnosticsPrivacyLabel = NSTextField(wrappingLabelWithString: "")
    private let diagnosticsDeliveryLabel = NSTextField(wrappingLabelWithString: "")
    private let diagnosticsLogPathLabel = NSTextField(labelWithString: "")
    private let diagnosticsOpenFolderButton = NSButton(title: "", target: nil, action: nil)
    private let reportProblemButton = NSButton(title: "", target: nil, action: nil)
    private weak var searchContinueButton: NSButton?
    private let discoverSpinner = NSProgressIndicator()
    private var autocompletePanel: NSPanel?
    private var passphraseFenster: NSWindow?
    private var themeVorschauen: [String: ThemeVorschauView] = [:]
    private var autocompleteTable: NSTableView?

    // IBAN live-detection UI
    private let ibanDetectedRow = NSStackView()
    private let ibanDetectedIcon = NSImageView()
    private let ibanDetectedLabel = NSTextField(labelWithString: "")
    private var ibanPreviewBank: DiscoveredBank? = nil
    private var isFormattingIBAN = false

    // Progress bar
    private let progressBarFill = NSView()
    private var progressBarFillWidthConstraint: NSLayoutConstraint?

    // IBAN not-found mail button
    private let ibanNotFoundMailButton = NSButton(title: "", target: nil, action: nil)

    // Account picker step
    private var accountPickerAccounts: [RoutexModels.Account] = []
    private var accountPickerContinuation: CheckedContinuation<[RoutexModels.Account]?, Never>?
    private var accountPickerCheckboxes: [NSButton] = []

    /// `moneymoneyAuszug`: aus den Einstellungen übergeben, wenn dort Konten gewählt
    /// wurden, die es hier noch nicht gibt. Dann startet der Assistent nicht in der
    /// Banksuche, sondern in der MoneyMoney-Kontenauswahl — und fragt das
    /// MoneyMoney-Kennwort nicht ein zweites Mal ab.
    init(connectAction: @escaping ConnectAction, existingMasterPassword: String? = nil,
         moneymoneyAuszug: MoneyMoneyAuszug? = nil) {
        self.connectAction = connectAction
        self.collectedMasterPassword = existingMasterPassword
        self.existingMasterPassword = existingMasterPassword

        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "simplebanking"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.minSize = NSSize(width: panelWidth, height: panelHeight)
        panel.maxSize = NSSize(width: panelWidth, height: panelHeight)

        super.init()
        panel.delegate = self

        setupBaseLayout()
        setupControlDefaults()

        // Aus den Einstellungen übergeben: Der Auszug ist schon entschlüsselt, das
        // MoneyMoney-Kennwort gerade eben eingegeben. Hier nicht erneut danach fragen —
        // direkt die Banken prüfen und die Kontenauswahl zeigen.
        if let auszug = moneymoneyAuszug {
            mmGewaehlt = true
            render(step: .moneymoneyAngebot)
            mmSpinner.startAnimation(nil)
            mmLesenBtn?.isEnabled = false
            // `Task.detached`: Der Assistent läuft gleich modal, und ein Task, der den
            // Haupt-Actor erbt, wird dort nie eingeplant (siehe `Hauptthread`).
            Task.detached(priority: .userInitiated) { [weak self] in
                await self?.moneyMoneyPruefen(auszug: auszug)
            }
            return
        }

        // Ist ein Passwort bereits vorhanden, Welcome- und Passwort-Schritt überspringen
        render(step: existingMasterPassword != nil ? .bankSearch : .welcome)
    }

    #if DEBUG
    /// Nur für Tests: einen Schritt direkt aufbauen und das Fenster durchmessen lassen.
    ///
    /// Das Panel hat feste 460×520 und lässt sich nicht vergrößern. Ob ein Knopf unten
    /// noch hineinpasst, entscheidet also das Layout und nicht der Augenschein — deshalb
    /// gibt es hier einen Weg, eine Seite ohne den ganzen Assistenten aufzubauen.
    func debugAufbauen(onboardingSeite: Int) {
        render(step: .onboarding(page: onboardingSeite))
        panel.layoutIfNeeded()
    }

    /// Das Inhaltsfenster, um Kindansichten und ihre Rahmen zu prüfen.
    var debugInhalt: NSView? { panel.contentView }

    /// Alle Knöpfe der aktuell aufgebauten Seite, flach.
    func debugKnoepfe() -> [NSButton] {
        func sammeln(_ v: NSView) -> [NSButton] {
            (v as? NSButton).map { [$0] } ?? v.subviews.flatMap(sammeln)
        }
        return (panel.contentView?.subviews.flatMap(sammeln)) ?? []
    }
    #endif

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func runModal() -> SetupWizardOutcome {
        NSApp.activate(ignoringOtherApps: true)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        // SCA-Field-Input während des Setups als Sheet AN diesem Fenster zeigen
        // (nicht als frei schwebendes Panel) → kein Cancel des Connect-Tasks.
        SCAFieldInputPresenter.hostWindow = panel
        defer { SCAFieldInputPresenter.hostWindow = nil }
        let response = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        if response == .stop {
            return outcome
        }
        return .cancelled
    }

    func windowWillClose(_ notification: Notification) {
        if case .connecting = step { return }
        if case .accountPicker = step {
            let cont = accountPickerContinuation
            accountPickerContinuation = nil
            cont?.resume(returning: nil)
        }
        NSApp.stopModal(withCode: .abort)
    }

    private func setupBaseLayout() {
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = content

        // App-Icon-Header (Branding, persistent über alle Setup-Steps).
        // AppIconLoader hat 3-stufige Fallback-Chain — funktioniert auch wenn
        // LaunchServices die App noch nicht registriert hat (direkter
        // Bundle-Disk-Read als letzter Fallback).
        let brandHeader = NSStackView()
        brandHeader.orientation = .horizontal
        brandHeader.spacing = 10
        brandHeader.alignment = .centerY
        brandHeader.edgeInsets = NSEdgeInsets(top: 16, left: 40, bottom: 0, right: 40)
        brandHeader.translatesAutoresizingMaskIntoConstraints = false

        let brandIcon = NSImageView()
        if let icon = AppIconLoader.load() {
            brandIcon.image = icon
        }
        brandIcon.imageScaling = .scaleProportionallyUpOrDown
        brandIcon.translatesAutoresizingMaskIntoConstraints = false
        brandIcon.widthAnchor.constraint(equalToConstant: 28).isActive = true
        brandIcon.heightAnchor.constraint(equalToConstant: 28).isActive = true

        let brandLabel = NSTextField(labelWithString: "simplebanking")
        brandLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        brandLabel.textColor = .secondaryLabelColor

        brandHeader.addArrangedSubview(brandIcon)
        brandHeader.addArrangedSubview(brandLabel)

        content.addSubview(brandHeader)

        rootStack.orientation = .vertical
        rootStack.spacing = 12
        rootStack.alignment = .leading
        rootStack.edgeInsets = NSEdgeInsets(top: 16, left: 40, bottom: 32, right: 40)
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(rootStack)

        NSLayoutConstraint.activate([
            // Brand-Header oben fixed
            brandHeader.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            brandHeader.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            brandHeader.topAnchor.constraint(equalTo: content.topAnchor, constant: 3),
            // RootStack darunter
            rootStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: brandHeader.bottomAnchor),
            rootStack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        // Thin progress bar at very top of content
        let progressTrack = NSView()
        progressTrack.wantsLayer = true
        progressTrack.layer?.backgroundColor = NSColor.separatorColor.cgColor
        progressTrack.translatesAutoresizingMaskIntoConstraints = false

        progressBarFill.wantsLayer = true
        progressBarFill.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        progressBarFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressBarFill)
        content.addSubview(progressTrack)

        NSLayoutConstraint.activate([
            progressTrack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            progressTrack.topAnchor.constraint(equalTo: content.topAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 3),
            progressBarFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressBarFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressBarFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
        ])
        progressBarFillWidthConstraint = progressBarFill.widthAnchor.constraint(equalToConstant: 0)
        progressBarFillWidthConstraint?.isActive = true
    }

    private func setupControlDefaults() {
        // Master password fields
        masterPassField.placeholderString = L10n.t("Mindestens 6 Zeichen", "At least 6 characters")
        masterPassField.font = .systemFont(ofSize: 14)
        masterPassField.bezelStyle = .roundedBezel
        masterPassField.isEditable = true
        masterPassField.isSelectable = true
        masterPassField.isEnabled = true
        masterPassField.translatesAutoresizingMaskIntoConstraints = false

        masterConfirmField.placeholderString = L10n.t("Passwort erneut eingeben", "Repeat password")
        masterConfirmField.font = .systemFont(ofSize: 14)
        masterConfirmField.bezelStyle = .roundedBezel
        masterConfirmField.isEditable = true
        masterConfirmField.isSelectable = true
        masterConfirmField.isEnabled = true
        masterConfirmField.translatesAutoresizingMaskIntoConstraints = false

        masterMatchLabel.font = .systemFont(ofSize: 11)
        masterMatchLabel.isHidden = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onMasterConfirmChanged(_:)),
            name: NSControl.textDidChangeNotification,
            object: masterConfirmField
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onMasterPassChanged(_:)),
            name: NSControl.textDidChangeNotification,
            object: masterPassField
        )

        // Bank search fields
        bankSearchField.delegate = self
        bankSearchField.placeholderString = L10n.t("Bank suchen…", "Search bank…")
        bankSearchField.sendsSearchStringImmediately = true
        bankSearchField.font = .systemFont(ofSize: 14)
        bankSearchField.isEditable = true
        bankSearchField.isSelectable = true
        bankSearchField.isEnabled = true
        bankSearchField.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([bankSearchField.widthAnchor.constraint(equalToConstant: fieldWidth)])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onSearchFieldChanged(_:)),
            name: NSControl.textDidChangeNotification,
            object: bankSearchField
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onIBANFieldChanged(_:)),
            name: NSControl.textDidChangeNotification,
            object: ibanField
        )

        bankPopup.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([bankPopup.widthAnchor.constraint(equalToConstant: fieldWidth)])

        // Bank chip view (shown under popup after selection)
        selectedBankChipView.wantsLayer = true
        selectedBankChipView.layer?.cornerRadius = 6
        selectedBankChipView.layer?.borderWidth = 1
        selectedBankChipView.isHidden = true
        selectedBankChipView.translatesAutoresizingMaskIntoConstraints = false

        let chipIcon = NSImageView()
        chipIcon.image = NSImage(systemSymbolName: "building.columns", accessibilityDescription: nil)
        chipIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        chipIcon.contentTintColor = .controlAccentColor
        chipIcon.translatesAutoresizingMaskIntoConstraints = false
        chipIcon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        chipIcon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        chipIcon.setContentHuggingPriority(.required, for: .horizontal)

        selectedBankChipLabel.font = .systemFont(ofSize: 12, weight: .medium)
        selectedBankChipLabel.textColor = .controlAccentColor
        selectedBankChipLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let chipCheck = NSImageView()
        chipCheck.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        chipCheck.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        chipCheck.contentTintColor = .systemGreen
        chipCheck.translatesAutoresizingMaskIntoConstraints = false
        chipCheck.widthAnchor.constraint(equalToConstant: 16).isActive = true
        chipCheck.heightAnchor.constraint(equalToConstant: 16).isActive = true
        chipCheck.setContentHuggingPriority(.required, for: .horizontal)

        let chipStack = NSStackView(views: [chipIcon, selectedBankChipLabel, chipCheck])
        chipStack.orientation = .horizontal
        chipStack.spacing = 6
        chipStack.alignment = .centerY
        chipStack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        chipStack.translatesAutoresizingMaskIntoConstraints = false

        selectedBankChipView.addSubview(chipStack)
        NSLayoutConstraint.activate([
            chipStack.leadingAnchor.constraint(equalTo: selectedBankChipView.leadingAnchor),
            chipStack.trailingAnchor.constraint(equalTo: selectedBankChipView.trailingAnchor),
            chipStack.topAnchor.constraint(equalTo: selectedBankChipView.topAnchor),
            chipStack.bottomAnchor.constraint(equalTo: selectedBankChipView.bottomAnchor),
        ])

        searchHelperLabel.font = .systemFont(ofSize: 12)
        searchHelperLabel.textColor = .secondaryLabelColor
        searchHelperLabel.lineBreakMode = .byTruncatingTail
        searchHelperLabel.maximumNumberOfLines = 1

        selectedBankLabel.font = .systemFont(ofSize: 22, weight: .bold)
        selectedBankLabel.alignment = .center
        selectedBankLabel.lineBreakMode = .byTruncatingTail
        selectedBankLabel.maximumNumberOfLines = 1

        ibanField.placeholderString = "IBAN"
        userField.placeholderString = L10n.t("Dein Banking-Benutzername", "Your banking username")
        passField.placeholderString = L10n.t("Deine Online-Banking PIN", "Your online banking PIN")
        [ibanField, userField, passField].forEach {
            $0.font = .systemFont(ofSize: 14)
            $0.bezelStyle = .roundedBezel
            $0.isEditable = true
            $0.isSelectable = true
            $0.isEnabled = true
            $0.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                $0.heightAnchor.constraint(equalToConstant: 32),
                $0.widthAnchor.constraint(equalToConstant: fieldWidth),
            ])
        }

        rememberToggle.state = .on

        credentialsStatusLabel.font = .systemFont(ofSize: 12)
        credentialsStatusLabel.textColor = .secondaryLabelColor
        credentialsStatusLabel.alignment = .left
        credentialsStatusLabel.lineBreakMode = .byWordWrapping
        credentialsStatusLabel.maximumNumberOfLines = 0
        credentialsStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        credentialsStatusLabel.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        credentialsStatusLabel.isHidden = true

        approvalSpinner.style = .spinning
        approvalSpinner.controlSize = .regular
        approvalSpinner.isDisplayedWhenStopped = false

        approvalTitleLabel.font = .systemFont(ofSize: 26, weight: .bold)
        approvalTitleLabel.alignment = .center

        approvalSubtitleLabel.font = .systemFont(ofSize: 14)
        approvalSubtitleLabel.textColor = .secondaryLabelColor
        approvalSubtitleLabel.alignment = .center

        approvalIconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 64, weight: .regular)
        approvalIconView.contentTintColor = .labelColor

        successSubtitleLabel.font = .systemFont(ofSize: 14)
        successSubtitleLabel.alignment = .center
        successSubtitleLabel.textColor = .secondaryLabelColor
        successSubtitleLabel.maximumNumberOfLines = 2
        successSubtitleLabel.lineBreakMode = .byWordWrapping

        diagnosticsToggle.title = L10n.t("Neu versuchen mit Diagnoselogging", "Retry with diagnostic logging")
        diagnosticsToggle.state = diagnosticsLoggingEnabled ? .on : .off
        diagnosticsToggle.target = self
        diagnosticsToggle.action = #selector(onDiagnosticsToggleChanged)

        diagnosticsPrivacyLabel.stringValue = L10n.t("Es werden keine persönlichen Daten gespeichert.", "No personal data is stored.")
        diagnosticsPrivacyLabel.font = .systemFont(ofSize: 12)
        diagnosticsPrivacyLabel.textColor = .secondaryLabelColor
        diagnosticsPrivacyLabel.maximumNumberOfLines = 2
        diagnosticsPrivacyLabel.lineBreakMode = .byWordWrapping

        diagnosticsDeliveryLabel.stringValue = L10n.t("Log-Datei wird im Log-Ordner abgelegt und muss manuell versendet werden.", "Log file is saved in the log folder and must be sent manually.")
        diagnosticsDeliveryLabel.font = .systemFont(ofSize: 12)
        diagnosticsDeliveryLabel.textColor = .secondaryLabelColor
        diagnosticsDeliveryLabel.maximumNumberOfLines = 3
        diagnosticsDeliveryLabel.lineBreakMode = .byWordWrapping

        diagnosticsLogPathLabel.font = .systemFont(ofSize: 11)
        diagnosticsLogPathLabel.textColor = .secondaryLabelColor
        diagnosticsLogPathLabel.lineBreakMode = .byTruncatingMiddle
        diagnosticsLogPathLabel.maximumNumberOfLines = 1

        diagnosticsOpenFolderButton.title = L10n.t("Log-Ordner öffnen", "Open log folder")
        diagnosticsOpenFolderButton.bezelStyle = .rounded
        diagnosticsOpenFolderButton.target = self
        diagnosticsOpenFolderButton.action = #selector(onOpenDiagnosticsFolder)

        reportProblemButton.title = L10n.t("Problem melden…", "Report problem…")
        reportProblemButton.bezelStyle = .rounded
        reportProblemButton.target = self
        reportProblemButton.action = #selector(onReportProblem)

        discoverSpinner.style = .spinning
        discoverSpinner.controlSize = .small
        discoverSpinner.isDisplayedWhenStopped = false
        discoverSpinner.translatesAutoresizingMaskIntoConstraints = false
        discoverSpinner.widthAnchor.constraint(equalToConstant: 14).isActive = true
        discoverSpinner.heightAnchor.constraint(equalToConstant: 14).isActive = true

        ibanDetectedIcon.image = NSImage(systemSymbolName: "building.columns.circle.fill", accessibilityDescription: nil)
        ibanDetectedIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        ibanDetectedIcon.contentTintColor = .controlAccentColor
        ibanDetectedIcon.translatesAutoresizingMaskIntoConstraints = false
        ibanDetectedIcon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        ibanDetectedIcon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        ibanDetectedIcon.setContentHuggingPriority(.required, for: .horizontal)

        ibanDetectedLabel.font = .systemFont(ofSize: 13, weight: .medium)
        ibanDetectedLabel.textColor = .controlAccentColor
        ibanDetectedLabel.lineBreakMode = .byTruncatingTail

        ibanDetectedRow.orientation = .horizontal
        ibanDetectedRow.spacing = 6
        ibanDetectedRow.alignment = .centerY
        ibanDetectedRow.addArrangedSubview(ibanDetectedIcon)
        ibanDetectedRow.addArrangedSubview(ibanDetectedLabel)
        ibanDetectedRow.isHidden = true

        ibanNotFoundMailButton.title = L10n.t("Bank fehlt? Melden →", "Bank missing? Report →")
        ibanNotFoundMailButton.isBordered = false
        ibanNotFoundMailButton.bezelStyle = .inline
        ibanNotFoundMailButton.font = .systemFont(ofSize: 12)
        ibanNotFoundMailButton.contentTintColor = .controlAccentColor
        ibanNotFoundMailButton.target = self
        ibanNotFoundMailButton.action = #selector(openSupportMail)
        ibanNotFoundMailButton.isHidden = true
    }

    private func clearRootContent() {
        let views = rootStack.arrangedSubviews
        views.forEach { view in
            rootStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func updateProgressBar(step: Step) {
        let fraction: CGFloat
        switch step {
        case .welcome: fraction = 0
        case .masterPassword: fraction = 0.14
        case .moneymoneyAngebot: fraction = 0.19
        case .moneymoneyKonten: fraction = 0.23
        case .bankSearch: fraction = 0.28
        case .credentials: fraction = 0.42
        case .connecting: fraction = 0.57
        case .accountPicker: fraction = 0.57
        case .onboarding(let page):
            switch page {
            case 0: fraction = existingMasterPassword != nil ? 1.0 : 0.68
            case 1: fraction = 0.79
            case 2: fraction = 0.89
            case 3: fraction = 1.0
            default: fraction = 0
            }
        }
        progressBarFillWidthConstraint?.constant = panelWidth * fraction
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.3
            progressBarFill.animator().layoutSubtreeIfNeeded()
        }
    }

    private func render(step: Step) {
        hideAutocompletePanel()
        self.step = step
        updateProgressBar(step: step)
        clearRootContent()

        switch step {
        case .connecting, .accountPicker:
            panel.standardWindowButton(.closeButton)?.isEnabled = false
        default:
            panel.standardWindowButton(.closeButton)?.isEnabled = true
        }

        switch step {
        case .welcome:
            renderWelcomeStep()
        case .masterPassword:
            renderMasterPasswordStep()
        case .moneymoneyAngebot:
            renderMoneyMoneyAngebotStep()
        case .moneymoneyKonten:
            renderMoneyMoneyKontenStep()
        case .bankSearch:
            renderSearchStep()
        case .credentials:
            renderCredentialsStep()
        case .connecting:
            renderConnectingStep()
        case .accountPicker:
            renderAccountPickerStep()
        case .onboarding(let page):
            renderOnboardingPage(page)
        }

    }

    // MARK: - Welcome

    private func renderWelcomeStep() {
        rootStack.alignment = .centerX
        rootStack.spacing = 12

        let iconBox = iconContainer(size: 64, cornerRadius: 16, bg: NSColor(white: 0.5, alpha: 0.12), icon: "eurosign", iconSize: 28, tint: .labelColor)

        let title = NSTextField(labelWithString: "simplebanking")
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        title.alignment = .center

        let tagline = NSTextField(labelWithString: t("Dein Kontostand. Immer sichtbar.", "Your balance. Always visible."))
        tagline.font = .systemFont(ofSize: 14, weight: .medium)
        // Siehe `renderOnboardingPage0`: Alpha über die Ansicht, nicht über die Farbe —
        // sonst friert das Erscheinungsbild des Aufrufzeitpunkts mit ein.
        tagline.textColor = .labelColor
        tagline.alphaValue = 0.8
        tagline.alignment = .center

        let body = NSTextField(wrappingLabelWithString: t("Keine App öffnen, kein Login – einfach hingucken. Dein Kontostand lebt in der Menüleiste.", "No app to open, no login – just look. Your balance lives in the menu bar."))
        body.font = .systemFont(ofSize: 13)
        body.textColor = .secondaryLabelColor
        body.alignment = .center
        body.translatesAutoresizingMaskIntoConstraints = false
        body.widthAnchor.constraint(lessThanOrEqualToConstant: 320).isActive = true

        let connectButton = primaryButton(title: t("Jetzt verbinden", "Connect now"), action: #selector(onWelcomeConnect))
        connectButton.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        let demoButton = outlineButton(title: t("Demo-Modus starten", "Start demo mode"), action: #selector(onWelcomeDemo))
        demoButton.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        // Dritter Weg, bewusst unauffällig: Wer eine Sicherung hat, will hier nicht
        // durch die ganze Einrichtung. Wer keine hat, soll davon nicht abgelenkt werden.
        //
        // **Nur beim echten Erststart.** „Konto hinzufügen" benutzt denselben
        // Assistenten und landet ebenfalls hier — dort wäre das Angebot falsch bis
        // gefährlich: Einspielen ersetzt den vorhandenen Bestand, und wer gerade ein
        // zweites Konto anlegen will, erwartet das Gegenteil.
        let erststart = !CredentialsStore.anyExists()
        let restoreButton = NSButton(title: t("Sicherung einspielen …", "Restore backup …"),
                                     target: self, action: #selector(onWelcomeRestore))
        restoreButton.bezelStyle = .inline
        restoreButton.isBordered = false
        restoreButton.contentTintColor = .controlAccentColor
        restoreButton.font = .systemFont(ofSize: 12)
        restoreButton.isHidden = !erststart

        // Vierter Weg, genauso unauffällig und aus demselben Grund: Wer von
        // MoneyMoney kommt, will seinen Verlauf mitnehmen. Wer nicht, soll davon
        // nicht aufgehalten werden. Nur beim Erststart und nur, wenn hier überhaupt
        // eine MoneyMoney-Datenbank liegt.
        let mmAngebot = erststart && MoneyMoneyLesepfad.istVorhanden
        let mmButton = NSButton(title: t("Aus MoneyMoney übernehmen …",
                                         "Import from MoneyMoney …"),
                                target: self, action: #selector(onWelcomeMoneyMoney))
        mmButton.bezelStyle = .inline
        mmButton.isBordered = false
        mmButton.contentTintColor = .controlAccentColor
        mmButton.font = .systemFont(ofSize: 12)

        rootStack.addArrangedSubview(iconBox)
        rootStack.addArrangedSubview(title)
        rootStack.addArrangedSubview(tagline)
        rootStack.addArrangedSubview(body)
        rootStack.addArrangedSubview(flexSpacer())
        rootStack.addArrangedSubview(connectButton)
        rootStack.addArrangedSubview(demoButton)
        if erststart { rootStack.addArrangedSubview(restoreButton) }
        if mmAngebot { rootStack.addArrangedSubview(mmButton) }

        rootStack.setCustomSpacing(16, after: iconBox)
        rootStack.setCustomSpacing(10, after: demoButton)
        rootStack.setCustomSpacing(4, after: title)
        rootStack.setCustomSpacing(6, after: tagline)
        rootStack.setCustomSpacing(24, after: body)
        rootStack.setCustomSpacing(8, after: connectButton)
    }

    // MARK: - Master Password

    private func renderMasterPasswordStep() {
        rootStack.alignment = .leading
        rootStack.spacing = 12

        let iconBox = iconContainer(size: 40, cornerRadius: 12, bg: NSColor(white: 0.5, alpha: 0.12), icon: "lock.fill", iconSize: 18, tint: .labelColor)

        let title = NSTextField(labelWithString: t("Schütze deine Daten.", "Protect your data."))
        title.font = .systemFont(ofSize: 19, weight: .semibold)

        let subtitle = NSTextField(wrappingLabelWithString: t("Dein Master-Passwort verschlüsselt deine Bank-Zugangsdaten im Keychain.", "Your master password encrypts your bank credentials in the Keychain."))
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor

        masterPassField.placeholderString = t("Mindestens 6 Zeichen", "At least 6 characters")
        masterConfirmField.placeholderString = t("Passwort erneut eingeben", "Repeat password")
        masterPassField.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        masterConfirmField.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        // Strength bar
        let barWidth = (fieldWidth - 18) / 4
        strengthBars = (0..<4).map { _ in
            let bar = NSView()
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 1.5
            bar.layer?.backgroundColor = NSColor.separatorColor.cgColor
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.widthAnchor.constraint(equalToConstant: barWidth).isActive = true
            bar.heightAnchor.constraint(equalToConstant: 3).isActive = true
            return bar
        }
        let strengthStack = NSStackView(views: strengthBars)
        strengthStack.orientation = .horizontal
        strengthStack.spacing = 6
        strengthStack.alignment = .centerY
        updateStrengthUI()

        masterMatchLabel.isHidden = masterConfirmField.stringValue.isEmpty

        let info = infoBox(icon: "info.circle", t("Wir speichern dein Passwort nicht – also gut merken. Bei Verlust müssen die Daten neu eingerichtet werden.", "We don't store your password – remember it well. If lost, you'll need to set up everything again."))

        let buttonRow = horizontalButtons(
            backTitle: t("Zurück", "Back"),
            backAction: #selector(onMasterPasswordBack),
            primaryTitle: t("Weiter", "Continue"),
            primaryAction: #selector(onMasterPasswordContinue),
            primaryEnabled: false
        )
        masterNextBtn = buttonRow.primary
        buttonRow.stack.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        rootStack.addArrangedSubview(iconBox)
        rootStack.addArrangedSubview(title)
        rootStack.addArrangedSubview(subtitle)
        rootStack.addArrangedSubview(masterPassField)
        rootStack.addArrangedSubview(strengthStack)
        rootStack.addArrangedSubview(masterConfirmField)
        rootStack.addArrangedSubview(masterMatchLabel)
        rootStack.addArrangedSubview(info)
        rootStack.addArrangedSubview(flexSpacer())
        rootStack.addArrangedSubview(buttonRow.stack)

        rootStack.setCustomSpacing(14, after: iconBox)
        rootStack.setCustomSpacing(4, after: title)
        rootStack.setCustomSpacing(16, after: subtitle)
        rootStack.setCustomSpacing(6, after: masterPassField)
        rootStack.setCustomSpacing(8, after: strengthStack)
        rootStack.setCustomSpacing(6, after: masterConfirmField)
        rootStack.setCustomSpacing(12, after: masterMatchLabel)
        rootStack.setCustomSpacing(16, after: info)

        // Tab chain
        masterPassField.nextKeyView = masterConfirmField
        masterConfirmField.nextKeyView = buttonRow.primary
        buttonRow.primary.nextKeyView = buttonRow.back
        buttonRow.back.nextKeyView = masterPassField
        panel.initialFirstResponder = masterPassField
        DispatchQueue.main.async { [weak self] in
            self?.panel.makeFirstResponder(self?.masterPassField)
        }
    }

    private func updateStrengthUI() {
        let count = masterPassField.stringValue.count
        let colors: [NSColor]
        switch count {
        case 0:
            colors = Array(repeating: NSColor.separatorColor, count: 4)
        case 1...3:
            colors = [.systemRed, .separatorColor, .separatorColor, .separatorColor]
        case 4...5:
            colors = [.systemOrange, .systemOrange, .separatorColor, .separatorColor]
        case 6...7:
            colors = [.systemYellow, .systemYellow, .systemYellow, .separatorColor]
        default:
            colors = Array(repeating: NSColor.systemGreen, count: 4)
        }
        for (i, bar) in strengthBars.enumerated() {
            bar.layer?.backgroundColor = colors[i].cgColor
        }

        let pass = masterPassField.stringValue
        let confirm = masterConfirmField.stringValue
        let ready = pass.count >= 6 && !confirm.isEmpty && pass == confirm
        masterNextBtn?.isEnabled = ready
    }

    // MARK: - MoneyMoney-Import

    private func renderMoneyMoneyAngebotStep() {
        mmTask?.cancel()
        mmTask = nil
        rootStack.alignment = .leading
        rootStack.spacing = 12

        let iconBox = iconContainer(size: 40, cornerRadius: 12, bg: NSColor(white: 0.5, alpha: 0.12),
                                    icon: "square.and.arrow.down", iconSize: 18, tint: .labelColor)

        let title = NSTextField(labelWithString: t("Aus MoneyMoney übernehmen.", "Bring your MoneyMoney data."))
        title.font = .systemFont(ofSize: 19, weight: .semibold)

        let offene = MoneyMoneyVorhaben.offene.count
        let untertitel = NSTextField(wrappingLabelWithString: offene > 0
            ? t("Aus einem früheren Durchgang sind noch \(offene) Konten offen. Gib Dein MoneyMoney-Kennwort ein, um weiterzumachen.",
                "\(offene) accounts are still pending from an earlier run. Enter your MoneyMoney password to continue.")
            : t("Auf diesem Mac liegt eine MoneyMoney-Datenbank. simplebanking kann die Konten, den Umsatzverlauf und die erste Ebene Deiner Kategorien übernehmen.",
                "There is a MoneyMoney database on this Mac. simplebanking can take over your accounts, transaction history and the first level of your categories."))
        untertitel.font = .systemFont(ofSize: 13)
        untertitel.textColor = .secondaryLabelColor
        untertitel.preferredMaxLayoutWidth = fieldWidth

        mmKennwortField.placeholderString = t("MoneyMoney-Kennwort", "MoneyMoney password")
        mmKennwortField.stringValue = ""
        mmKennwortField.target = self
        mmKennwortField.action = #selector(onMoneyMoneyLesen)
        mmKennwortField.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        // Was der Nutzer wissen muss, bevor er ein Kennwort tippt — und zwar alles
        // drei: dass es nicht gespeichert wird, dass nur gelesen wird, und dass
        // MoneyMoney dafür nicht laufen muss — es sollte aber auch nicht gerade
        // schreiben: Liegt ein `-journal` neben der Datei, lässt sie sich nicht
        // nur-lesend öffnen. Darum steht hier jetzt „beende MoneyMoney" statt
        // „MoneyMoney muss nicht geöffnet sein": Der zweite Satz war wahr und
        // führte trotzdem in die Irre.
        let hinweis = infoBox(icon: "lock.open", t(
            "Wir speichern dieses Kennwort nicht und schreiben nichts in MoneyMoney zurück – es wird nur gelesen. Beende MoneyMoney vorher, sonst ist die Datenbank gerade in Arbeit.",
            "We do not store this password and write nothing back to MoneyMoney – it is only read. Quit MoneyMoney first, otherwise its database is busy."))

        mmMeldungLabel.stringValue = ""
        mmMeldungLabel.isHidden = true
        mmMeldungLabel.font = .systemFont(ofSize: 12)
        mmMeldungLabel.textColor = .systemRed
        mmMeldungLabel.maximumNumberOfLines = 3
        mmMeldungLabel.preferredMaxLayoutWidth = fieldWidth

        mmSpinner.style = .spinning
        mmSpinner.controlSize = .small
        mmSpinner.isDisplayedWhenStopped = false
        mmSpinner.stopAnimation(nil)

        let buttonRow = horizontalButtons(
            backTitle: t("Überspringen", "Skip"),
            backAction: #selector(onMoneyMoneyUeberspringen),
            primaryTitle: t("Lesen", "Read"),
            primaryAction: #selector(onMoneyMoneyLesen),
            primaryEnabled: true
        )
        mmLesenBtn = buttonRow.primary
        buttonRow.stack.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        // Gleicher, zurückhaltender Stil wie „Sicherung einspielen …" auf der
        // Startseite: ein Weg für den Sonderfall, der den Normalfall nicht aufhält.
        let dateiBtn = NSButton(title: t("Andere Datenbank wählen …", "Choose another database …"),
                                target: self, action: #selector(onMoneyMoneyDateiWaehlen))
        dateiBtn.bezelStyle = .inline
        dateiBtn.isBordered = false
        dateiBtn.contentTintColor = .controlAccentColor
        dateiBtn.font = .systemFont(ofSize: 12)

        mmDateiLabel.font = .systemFont(ofSize: 11)
        mmDateiLabel.textColor = .secondaryLabelColor
        mmDateiLabel.lineBreakMode = .byTruncatingMiddle
        mmDateiLabel.preferredMaxLayoutWidth = fieldWidth
        zeigeMoneyMoneyDatei()

        [iconBox, title, untertitel, mmKennwortField, mmMeldungLabel, mmSpinner,
         hinweis, dateiBtn, mmDateiLabel,
         flexSpacer(), buttonRow.stack].forEach { rootStack.addArrangedSubview($0) }
        rootStack.setCustomSpacing(14, after: iconBox)
        rootStack.setCustomSpacing(4, after: title)
        rootStack.setCustomSpacing(16, after: untertitel)
        rootStack.setCustomSpacing(8, after: mmKennwortField)
        rootStack.setCustomSpacing(12, after: hinweis)
        rootStack.setCustomSpacing(2, after: dateiBtn)

        mmKennwortField.nextKeyView = buttonRow.primary
        buttonRow.primary.nextKeyView = buttonRow.back
        buttonRow.back.nextKeyView = mmKennwortField
        panel.initialFirstResponder = mmKennwortField
        DispatchQueue.main.async { [weak self] in
            self?.panel.makeFirstResponder(self?.mmKennwortField)
        }
    }

    private func renderMoneyMoneyKontenStep() {
        rootStack.alignment = .leading
        rootStack.spacing = 12

        let title = NSTextField(labelWithString: t("Konten übernehmen", "Accounts to bring over"))
        title.font = .systemFont(ofSize: 17, weight: .semibold)

        let bankanzahl = MoneyMoneyAuswahl.nachBank(mmTreffer).count
        let untertitel = NSTextField(wrappingLabelWithString: mmTreffer.isEmpty
            ? t("Zu keinem Deiner MoneyMoney-Konten gibt es einen Open-Banking-Zugang. Richte Deine Bank wie gewohnt ein.",
                "None of your MoneyMoney accounts has an Open Banking connection. Set up your bank the usual way.")
            : t("Für jede Bank folgt gleich eine Anmeldung mit Zwei-Faktor – ohne die kann simplebanking nichts abrufen. Der Verlauf kommt danach.",
                "Each bank needs a two-factor sign-in next – without it simplebanking cannot fetch anything. The history follows afterwards."))
        untertitel.font = .systemFont(ofSize: 13)
        untertitel.textColor = .secondaryLabelColor
        untertitel.preferredMaxLayoutWidth = fieldWidth

        mmCheckboxes = []
        let liste = NSStackView()
        liste.orientation = .vertical
        liste.alignment = .leading
        liste.spacing = 6

        for treffer in mmTreffer {
            let name = treffer.konto.name?.trimmingCharacters(in: .whitespaces) ?? ""
            var teile = [treffer.bankname]
            if !name.isEmpty, name != treffer.bankname { teile.append(name) }
            teile.append(treffer.konto.iban)
            let box = NSButton(checkboxWithTitle: teile.joined(separator: " · "), target: nil, action: nil)
            box.state = .on
            liste.addArrangedSubview(box)
            mmCheckboxes.append(box)
        }

        // Die Begründung gehört auf den Schirm, nicht ins Logbuch: Ein Umsteiger,
        // dem ein Konto fehlt, sucht den Fehler sonst bei sich.
        if !mmAbsagen.isEmpty {
            let zeilen = mmAbsagen.map { absage -> String in
                let bezeichnung = absage.konto.name?.trimmingCharacters(in: .whitespaces)
                let kennung = (bezeichnung?.isEmpty == false ? bezeichnung : nil)
                    ?? (absage.konto.iban.isEmpty ? t("Konto ohne IBAN", "account without IBAN") : absage.konto.iban)
                return "• \(kennung) – \(absage.satz)"
            }
            let absageLabel = NSTextField(wrappingLabelWithString:
                t("Übergangen:", "Skipped:") + "\n" + zeilen.joined(separator: "\n"))
            absageLabel.font = .systemFont(ofSize: 11)
            absageLabel.textColor = .tertiaryLabelColor
            absageLabel.preferredMaxLayoutWidth = fieldWidth
            liste.addArrangedSubview(absageLabel)
        }

        let behaelter: NSView
        if mmTreffer.count + mmAbsagen.count > 4 {
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.documentView = liste
            scroll.translatesAutoresizingMaskIntoConstraints = false
            liste.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                liste.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                liste.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
                liste.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            ])
            scroll.heightAnchor.constraint(equalToConstant: 150).isActive = true
            scroll.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
            behaelter = scroll
        } else {
            behaelter = liste
        }

        let buttonRow = horizontalButtons(
            backTitle: t("Zurück", "Back"),
            backAction: #selector(onMoneyMoneyKontenZurueck),
            primaryTitle: mmTreffer.isEmpty ? t("Weiter", "Continue") : t("Übernehmen", "Bring over"),
            primaryAction: #selector(onMoneyMoneyKontenWeiter),
            primaryEnabled: true
        )
        buttonRow.stack.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        var teile: [NSView] = [title, untertitel, behaelter]
        if bankanzahl > 1 {
            let bankhinweis = NSTextField(wrappingLabelWithString: t(
                "\(bankanzahl) Banken – simplebanking fragt sie eine nach der anderen. Brich ruhig ab, der Rest bleibt gemerkt.",
                "\(bankanzahl) banks – simplebanking asks for them one at a time. Feel free to stop; the rest is remembered."))
            bankhinweis.font = .systemFont(ofSize: 11)
            bankhinweis.textColor = .secondaryLabelColor
            bankhinweis.preferredMaxLayoutWidth = fieldWidth
            teile.append(bankhinweis)
        }
        teile.append(contentsOf: [flexSpacer(), buttonRow.stack])
        teile.forEach { rootStack.addArrangedSubview($0) }
        rootStack.setCustomSpacing(4, after: title)
        rootStack.setCustomSpacing(14, after: untertitel)
    }

    // MARK: - Actions: MoneyMoney-Import

    @objc private func onMoneyMoneyUeberspringen() {
        mmTask?.cancel()
        mmTask = nil
        mmAuszug = nil
        mmKennwortField.stringValue = ""
        render(step: .bankSearch)
    }

    @objc private func onMoneyMoneyDateiWaehlen() {
        let dialog = NSOpenPanel()
        dialog.message = t("MoneyMoney-Datenbank auswählen (MoneyMoney.sqlite)",
                           "Choose the MoneyMoney database (MoneyMoney.sqlite)")
        dialog.prompt = t("Wählen", "Choose")
        dialog.canChooseDirectories = false
        dialog.allowsMultipleSelection = false
        // Nicht auf `.sqlite` einschränken: Dieselbe Datei trägt je nach Herkunft
        // auch `.sqlite3` oder gar keine Endung, und ein Dialog, der die gesuchte
        // Datei ausgraut, ist schlimmer als einer, der zu viel zeigt.
        dialog.allowsOtherFileTypes = true
        dialog.directoryURL = MoneyMoneyLesepfad.ueblicherOrt.deletingLastPathComponent()
        guard dialog.runModal() == .OK, let gewaehlt = dialog.url else { return }
        mmDatenbank = gewaehlt
        mmMeldungLabel.isHidden = true
        zeigeMoneyMoneyDatei()
    }

    private func zeigeMoneyMoneyDatei() {
        guard let mmDatenbank else {
            mmDateiLabel.stringValue = ""
            mmDateiLabel.isHidden = true
            return
        }
        mmDateiLabel.stringValue = mmDatenbank.path(percentEncoded: false)
        mmDateiLabel.isHidden = false
    }

    @objc private func onMoneyMoneyLesen() {
        let kennwort = mmKennwortField.stringValue
        guard !kennwort.isEmpty else {
            zeigeMoneyMoneyMeldung(t("Bitte das MoneyMoney-Kennwort eingeben.",
                                     "Please enter your MoneyMoney password."))
            return
        }
        guard mmTask == nil else { return }
        // Hier gelesen, nicht im Task: `mmDatenbank` gehört dem Hauptakteur.
        let datei = mmDatenbank ?? MoneyMoneyLesepfad.ueblicherOrt
        mmMeldungLabel.isHidden = true
        mmLesenBtn?.isEnabled = false
        mmSpinner.startAnimation(nil)
        zeigeMoneyMoneyStand(t("Datenbank wird gelesen …", "Reading the database …"))

        AppLogger.log("MoneyMoney-Import: Lesen angefordert", category: "MoneyMoney")

        // `Task.detached` und nicht `Task { }`: Der Assistent läuft modal, und ein
        // Task, der den Haupt-Actor erbt, wird dort nie eingeplant. Siehe
        // `Hauptthread` — dieselbe Falle hat diesen Import einen halben Tag lang
        // wie einen Hänger aussehen lassen.
        mmTask = Task.detached(priority: .userInitiated) { [weak self] in
            // Eine starke, aber kurzlebige Momentaufnahme: Die verschachtelten
            // Rückrufe dürfen die schwache Bindung nicht erneut einfangen, und der
            // Task endet in Sekunden. `@MainActor`-Klassen sind `Sendable`.
            let fenster = self
            // Egal auf welchem Weg dieser Task endet — Rad aus, Knopf wieder
            // klickbar. Vorher führte jeder stille `return` (abgebrochen, Fenster
            // weg) in eine Oberfläche, die für immer lud: ein Rad, ein grauer
            // Knopf und kein Weg zurück.
            defer {
                Hauptthread.sprung {
                    MainActor.assumeIsolated {
                        fenster?.mmTask = nil
                        fenster?.mmSpinner.stopAnimation(nil)
                        fenster?.mmLesenBtn?.isEnabled = true
                    }
                }
            }
            do {
                // Der Helfer ist ein eigener Prozess und blockiert, solange er liest.
                let begonnen = Date()
                let auszug = try MoneyMoneyLesepfad.auszug(datenbank: datei, kennwort: kennwort)
                AppLogger.log("MoneyMoney-Import: gelesen in "
                              + String(format: "%.1f", Date().timeIntervalSince(begonnen))
                              + "s – Konten \(auszug.konten.count), "
                              + "Umsätze \(auszug.umsaetze.count), "
                              + "Kategorien \(auszug.kategorien.count)",
                              category: "MoneyMoney")
                guard !Task.isCancelled else { return }
                await fenster?.moneyMoneyPruefen(auszug: auszug)
                return
            } catch {
                AppLogger.log("MoneyMoney-Import: Lesen fehlgeschlagen (\(error))",
                              category: "MoneyMoney", level: "WARN")
                guard !Task.isCancelled else { return }
                let text = (error as? LocalizedError)?.errorDescription
                    ?? MoneyMoneyFehler.lesefehler.errorDescription
                    ?? "?"
                await Hauptthread.lauf { [weak self] in
                    self?.zeigeMoneyMoneyMeldung(text)
                }
            }
        }
    }

    /// Fragt YAXI je Bank und zeigt die Kontenauswahl.
    ///
    /// Eigene Funktion, weil der Auszug aus zwei Richtungen kommen kann: frisch
    /// gelesen (`onMoneyMoneyLesen`) oder schon entschlüsselt aus den Einstellungen.
    /// Im zweiten Fall darf das MoneyMoney-Kennwort nicht ein zweites Mal fällig
    /// werden — es ist gerade eben eingegeben worden.
    nonisolated private func moneyMoneyPruefen(auszug: MoneyMoneyAuszug) async {
        let fenster: SetupWizardPanel? = self
        await Hauptthread.lauf { [weak self] in
            self?.zeigeMoneyMoneyStand(L10n.t("Banken werden geprüft …",
                                              "Checking banks …"))
        }

        // Je Bank eine YAXI-Abfrage. Bis zum 11.11.2026 stand dabei nur ein drehendes
        // Rad: Wer nicht weiß, ob es noch läuft, hält es für hängend — zu Recht, denn
        // zu sehen war kein Unterschied.
        let aufgeteilt = await MoneyMoneyEinrichtung.aufteilung(auszug) {
            gefragt, insgesamt in
            Hauptthread.sprung {
                MainActor.assumeIsolated {
                    fenster?.zeigeMoneyMoneyStand(
                        L10n.t("Bank \(gefragt) von \(insgesamt) wird geprüft …",
                               "Checking bank \(gefragt) of \(insgesamt) …"))
                }
            }
        }
        guard !Task.isCancelled else { return }
        AppLogger.log("MoneyMoney-Import: \(aufgeteilt.treffer.count) übernehmbar, "
                      + "\(aufgeteilt.absagen.count) nicht", category: "MoneyMoney")

        await Hauptthread.lauf { [weak self] in
            guard let self else { return }
            self.mmMeldungLabel.isHidden = true
            self.mmAuszug = auszug
            self.mmTreffer = aufgeteilt.treffer
            self.mmAbsagen = aufgeteilt.absagen
            self.mmVerbindungen = aufgeteilt.verbindungen
            self.mmKennwortField.stringValue = ""
            self.render(step: .moneymoneyKonten)
        }
    }

    @objc private func onMoneyMoneyKontenZurueck() {
        mmAuszug = nil
        render(step: .moneymoneyAngebot)
    }

    @objc private func onMoneyMoneyKontenWeiter() {
        let gewaehlt = zip(mmCheckboxes, mmTreffer)
            .filter { $0.0.state == .on }
            .map { $0.1 }

        // Der Auszug muss den Assistenten überleben, nicht nur die Auswahl: Die
        // Freigabe kann Minuten dauern, läuft über mehrere Banken und überdauert
        // einen Programmneustart. Ohne Ablage hätte der Nutzer beim Fortsetzen die
        // Warteschlange und keine Daten — und müsste sein MoneyMoney-Kennwort ein
        // zweites Mal eingeben.
        if let mmAuszug { MoneyMoneyAblage.legen(mmAuszug) }

        // Das Vorhaben ist die Warteschlange. Sie überlebt diesen Lauf, damit ein
        // Abbruch bei Bank drei von fünf kein Sonderfall ist.
        MoneyMoneyVorhaben.anlegen(gewaehlt.map {
            MoneyMoneyVorhabenEintrag(iban: $0.konto.iban,
                                      verbindungsId: $0.verbindungsId,
                                      bankname: $0.bankname,
                                      kontoSchluessel: $0.konto.schluessel)
        })

        // Erste offene Bank: Die Banksuche wird nicht übersprungen, sie ist
        // beantwortet — YAXI hat die Verbindung zur IBAN selbst genannt. Der
        // Zurück-Weg aus dem Zugangsdaten-Schritt führt trotzdem dorthin, falls die
        // Zuordnung bei mehreren Verbindungen zur gleichen Bank daneben lag.
        guard let naechste = MoneyMoneyVorhaben.naechsteBank,
              let verbindung = mmVerbindungen[naechste.verbindungsId] else {
            render(step: .bankSearch)
            return
        }
        selectedConnection = verbindung
        onSearchContinue()
    }

    private func zeigeMoneyMoneyMeldung(_ text: String) {
        mmMeldungLabel.textColor = .systemRed
        mmMeldungLabel.stringValue = text
        mmMeldungLabel.isHidden = false
        NSSound.beep()
    }

    /// Dasselbe Feld, aber als Stand und nicht als Fehler: grau statt rot und
    /// ohne Ton. Ein zweites Label wäre eine zweite Stelle, die man beim nächsten
    /// Schritt vergisst zu leeren.
    private func zeigeMoneyMoneyStand(_ text: String) {
        mmMeldungLabel.textColor = .secondaryLabelColor
        mmMeldungLabel.stringValue = text
        mmMeldungLabel.isHidden = false
    }

    // MARK: - Bank Search

    private func renderSearchStep() {
        rootStack.alignment = .leading
        rootStack.spacing = 12

        discoverSpinner.stopAnimation(nil)

        let iconBox = iconContainer(size: 40, cornerRadius: 12, bg: NSColor(white: 0.5, alpha: 0.12), icon: "building.2.fill", iconSize: 18, tint: .labelColor)

        let title = NSTextField(labelWithString: t("Welche Bank nutzt du?", "Which bank do you use?"))
        title.font = .systemFont(ofSize: 19, weight: .semibold)

        let subtitle = NSTextField(wrappingLabelWithString: t("Tippe den Namen deiner Bank ein.", "Type the name of your bank."))
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor

        let statusRow = NSStackView(views: [discoverSpinner, searchHelperLabel])
        statusRow.orientation = .horizontal
        statusRow.spacing = 6
        statusRow.alignment = .centerY

        let yaxiInfo = infoBox(icon: "lock.shield.fill", t("Kontoabfragen laufen verschlüsselt über YAXI Open Banking.\nZugangsdaten werden lokal im Keychain gespeichert.\n\nGeld senden ist optional als kostenpflichtige Erweiterung verfügbar.", "Account queries run encrypted over YAXI Open Banking.\nCredentials are stored locally in your Keychain.\n\nSending money is optionally available as a paid extension."))

        let hasConn = selectedConnection != nil
        let buttonRow = horizontalButtons(
            backTitle: t("Zurück", "Back"),
            backAction: #selector(onSearchBack),
            primaryTitle: t("Weiter", "Continue"),
            primaryAction: #selector(onSearchContinue),
            primaryEnabled: hasConn
        )
        searchContinueButton = buttonRow.primary
        buttonRow.stack.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        rootStack.addArrangedSubview(iconBox)
        rootStack.addArrangedSubview(title)
        rootStack.addArrangedSubview(subtitle)
        if let conn = selectedConnection {
            bankSearchField.stringValue = conn.displayName
        }
        rootStack.addArrangedSubview(bankSearchField)
        // Always in the stack — updateBankChip() controls isHidden.
        // This allows autocompleteSelectionChanged() to show it without re-rendering the step.
        updateBankChip()
        rootStack.addArrangedSubview(selectedBankChipView)
        rootStack.addArrangedSubview(statusRow)
        rootStack.addArrangedSubview(yaxiInfo)

        // „Oder Händler-Konto verbinden" — REWE / Amazon / dm (statt der früheren
        // drei Menüpunkte). Klick schließt den Dialog mit outcome .merchant.
        let merchantLabel = NSTextField(labelWithString: t("Oder Händler / PayPal verbinden:", "Or connect a merchant / PayPal account:"))
        merchantLabel.font = .systemFont(ofSize: 12)
        merchantLabel.textColor = .secondaryLabelColor
        let merchantRow = NSStackView(views: [
            merchantButton(title: "REWE", image: ReweLogoAsset.image, action: #selector(onAddRewe)),
            merchantButton(title: "Amazon", image: AmazonLogoAsset.image, action: #selector(onAddAmazon)),
            merchantButton(title: "dm", image: DMLogoAsset.image, action: #selector(onAddDM)),
            merchantButton(title: "PayPal", image: NSImage(systemSymbolName: "p.circle.fill", accessibilityDescription: "PayPal"), action: #selector(onAddPayPal)),
        ])
        merchantRow.orientation = .horizontal
        merchantRow.distribution = .fillEqually
        merchantRow.spacing = 8
        merchantRow.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        rootStack.addArrangedSubview(merchantLabel)
        rootStack.addArrangedSubview(merchantRow)
        rootStack.setCustomSpacing(6, after: merchantLabel)

        // Allgemeiner Hilfe-Link zum eBon-Abruf. Schließt den Dialog NICHT (anders als
        // die Merchant-Buttons) — öffnet nur die FAQ.
        let ebonHelpLink = NSButton(title: t("Wie funktioniert das Abrufen von eBons?",
                                             "How does e-receipt fetching work?"),
                                    target: self, action: #selector(openEbonHelp))
        ebonHelpLink.isBordered = false
        ebonHelpLink.bezelStyle = .inline
        ebonHelpLink.font = .systemFont(ofSize: 12)
        ebonHelpLink.contentTintColor = .controlAccentColor
        rootStack.addArrangedSubview(ebonHelpLink)
        rootStack.setCustomSpacing(8, after: merchantRow)

        rootStack.addArrangedSubview(flexSpacer())
        rootStack.addArrangedSubview(buttonRow.stack)

        rootStack.setCustomSpacing(14, after: iconBox)
        rootStack.setCustomSpacing(4, after: title)
        rootStack.setCustomSpacing(16, after: subtitle)
        rootStack.setCustomSpacing(8, after: bankSearchField)
        rootStack.setCustomSpacing(8, after: selectedBankChipView)
        rootStack.setCustomSpacing(12, after: statusRow)
        rootStack.setCustomSpacing(16, after: yaxiInfo)

        bankSearchField.nextKeyView = buttonRow.primary
        buttonRow.primary.nextKeyView = buttonRow.back
        buttonRow.back.nextKeyView = bankSearchField
        panel.initialFirstResponder = bankSearchField
        DispatchQueue.main.async { [weak self] in
            self?.panel.makeFirstResponder(self?.bankSearchField)
        }
    }

    // MARK: - Credentials

    private func renderCredentialsStep() {
        rootStack.alignment = .leading
        rootStack.spacing = 12

        let pageTitle = NSTextField(labelWithString: t("Fast geschafft.", "Almost there."))
        pageTitle.font = .systemFont(ofSize: 19, weight: .semibold)

        let subtitle = NSTextField(labelWithString: t("Deine Online-Banking Zugangsdaten", "Your online banking credentials"))
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor

        let creds = discoverResult?.credentials
        let needsUserId = creds == nil || creds!.full || creds!.userId
        let needsPassword = creds == nil || creds!.full

        let userLabel = discoverResult?.userIdLabel ?? "Anmeldename / Leg.-ID"
        userField.placeholderString = needsUserId ? t("Dein Banking-Benutzername", "Your banking username") : ""
        userField.isHidden = !needsUserId
        passField.placeholderString = needsPassword ? t("Deine Online-Banking PIN", "Your online banking PIN") : ""
        passField.isHidden = !needsPassword

        var fieldViews: [NSView] = []
        if needsUserId {
            let userGroup = NSStackView(views: [sectionLabel(userLabel), iconField("person", userField)])
            userGroup.orientation = .vertical
            userGroup.spacing = 6
            userGroup.alignment = .leading
            fieldViews.append(userGroup)
        }
        if needsPassword {
            let passGroup = NSStackView(views: [sectionLabel(t("PIN / Passwort", "PIN / Password")), iconField("lock", passField)])
            passGroup.orientation = .vertical
            passGroup.spacing = 6
            passGroup.alignment = .leading
            fieldViews.append(passGroup)
        }

        if let advice = discoverResult?.advice, !advice.isEmpty {
            let adviceLabel = NSTextField(wrappingLabelWithString: advice)
            adviceLabel.font = .systemFont(ofSize: 12)
            adviceLabel.textColor = .secondaryLabelColor
            adviceLabel.translatesAutoresizingMaskIntoConstraints = false
            adviceLabel.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
            fieldViews.append(adviceLabel)
        }

        // Credentials are always saved (required for auto-refresh).
        // Show as a static info line instead of a toggle to avoid misleading the user.
        let credStorageInfo = NSTextField(labelWithString: t(
            "🔒 Zugangsdaten werden verschlüsselt gespeichert (AES-256)",
            "🔒 Credentials are stored encrypted (AES-256)"
        ))
        credStorageInfo.font = .systemFont(ofSize: 11)
        credStorageInfo.textColor = .secondaryLabelColor
        fieldViews.append(credStorageInfo)

        fieldViews.append(credentialsStatusLabel)
        credentialsStatusLabel.isHidden = credentialsStatusLabel.stringValue.isEmpty

        let fields = NSStackView(views: fieldViews)
        fields.orientation = .vertical
        fields.spacing = 14
        fields.alignment = .leading

        let securityInfo = infoBox(icon: "checkmark.shield.fill", t("Deine Bank-Zugangsdaten werden im Keychain verschlüsselt (AES-256). Umsätze werden lokal in einer SQLite-DB zwischengespeichert (für Offline-Zugriff via CLI/MCP). Für Kontoabfragen verbindet sich die App mit YAXI. Der optionale KI-Chat sendet Daten an den von dir gewählten Anbieter (Anthropic, OpenAI oder Mistral).", "Your bank credentials are encrypted in the Keychain (AES-256). Transactions are cached locally in a SQLite DB (for offline CLI/MCP access). For account queries, the app connects to YAXI. The optional AI chat sends data to the provider you choose (Anthropic, OpenAI, or Mistral)."), tint: .systemGreen)

        let buttonRow = horizontalButtons(
            backTitle: t("Zurück", "Back"),
            backAction: #selector(onCredentialsBack),
            primaryTitle: t("Verbinden", "Connect"),
            primaryAction: #selector(onCredentialsConnect),
            primaryEnabled: true
        )
        buttonRow.stack.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        rootStack.addArrangedSubview(pageTitle)
        rootStack.addArrangedSubview(subtitle)
        rootStack.addArrangedSubview(fields)
        rootStack.addArrangedSubview(securityInfo)
        if hasFailedOnce {
            rootStack.addArrangedSubview(makeDiagnosticsSection())
        }
        rootStack.addArrangedSubview(flexSpacer())
        rootStack.addArrangedSubview(buttonRow.stack)
        rootStack.setCustomSpacing(4, after: pageTitle)
        rootStack.setCustomSpacing(16, after: subtitle)
        rootStack.setCustomSpacing(12, after: fields)
        rootStack.setCustomSpacing(16, after: securityInfo)

        let firstField: NSTextField? = needsUserId ? userField : (needsPassword ? passField : nil)
        if needsUserId { userField.nextKeyView = needsPassword ? passField : buttonRow.primary }
        passField.nextKeyView = buttonRow.primary
        buttonRow.primary.nextKeyView = buttonRow.back
        buttonRow.back.nextKeyView = firstField ?? buttonRow.primary
        panel.initialFirstResponder = firstField
        DispatchQueue.main.async { [weak self] in
            guard let self, let first = firstField else { return }
            self.panel.makeFirstResponder(first)
        }
    }

    // MARK: - Connecting

    private func renderConnectingStep() {
        rootStack.alignment = .centerX

        let initial: SetupProgress = .discoveringBank
        approvalIconView.image = NSImage(systemSymbolName: initial.iconName, accessibilityDescription: "Setup")
        approvalTitleLabel.stringValue = initial.displayText
        approvalSubtitleLabel.stringValue = initial.subtitle

        let spacerTop = NSView()
        spacerTop.heightAnchor.constraint(equalToConstant: 18).isActive = true

        approvalSpinner.startAnimation(nil)

        let cancelButton = NSButton(title: t("Verbindung abbrechen", "Cancel connection"), target: self, action: #selector(onCancelConnection))
        cancelButton.bezelStyle = .inline
        cancelButton.font = .systemFont(ofSize: 12)

        let spacerBottom = NSView()
        spacerBottom.heightAnchor.constraint(greaterThanOrEqualToConstant: 12).isActive = true

        [spacerTop, approvalIconView, approvalTitleLabel, approvalSubtitleLabel, approvalSpinner, cancelButton, spacerBottom].forEach {
            rootStack.addArrangedSubview($0)
        }
        rootStack.setCustomSpacing(12, after: approvalSpinner)
    }

    // MARK: - Account Picker

    private func renderAccountPickerStep() {
        approvalSpinner.stopAnimation(nil)
        rootStack.alignment = .leading
        rootStack.spacing = 16

        // Sort: Girokonto (current) first — that's what this app is designed for.
        // Others follow in a sensible order; within each type keep original API order.
        let typePriority: (RoutexModels.AccountType?) -> Int = { type in
            switch type {
            case .current:   return 0
            case .savings:   return 1
            case .callMoney: return 2
            case .card:      return 3
            default:         return 4
            }
        }
        accountPickerAccounts = accountPickerAccounts.sorted { typePriority($0.type) < typePriority($1.type) }

        let titleLabel = NSTextField(labelWithString: t("Konten auswählen", "Choose accounts"))
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)

        let subtitleLabel = NSTextField(wrappingLabelWithString: t(
            "Wähle die Konten, die Du in simplebanking sehen möchtest. Für die meisten Nutzer reicht das Girokonto.",
            "Choose which accounts to include. For most users the checking account is sufficient."
        ))
        subtitleLabel.font = .systemFont(ofSize: 13)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.preferredMaxLayoutWidth = fieldWidth

        accountPickerCheckboxes = []
        let checkboxStack = NSStackView()
        checkboxStack.orientation = .vertical
        checkboxStack.alignment = .leading
        checkboxStack.spacing = 8

        for (index, account) in accountPickerAccounts.enumerated() {
            let iban = account.iban?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let owner = account.ownerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let display = account.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let product = account.productName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let currency = account.currency?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let typeLabel: String = {
                switch account.type {
                case .current:   return t("Girokonto", "Checking")
                case .savings:   return t("Sparkonto", "Savings")
                case .callMoney: return t("Tagesgeld", "Call money")
                case .card:      return t("Kreditkarte", "Credit card")
                default: return ""
                }
            }()
            var parts: [String] = []
            if !typeLabel.isEmpty { parts.append(typeLabel) }
            if !display.isEmpty { parts.append(display) }
            if !product.isEmpty && product != display { parts.append(product) }
            if !owner.isEmpty && owner != display { parts.append(owner) }
            if !currency.isEmpty { parts.append(currency) }
            if !iban.isEmpty { parts.append(iban) }
            let title = parts.isEmpty
                ? t("Konto \(index + 1)", "Account \(index + 1)")
                : parts.joined(separator: " · ")
            let checkbox = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            // Pre-select only Girokonten (current); unknown type also gets pre-selected
            // since we can't tell what it is — better to include than to miss the main account.
            checkbox.state = (account.type == .current || account.type == nil) ? .on : .off
            checkboxStack.addArrangedSubview(checkbox)
            accountPickerCheckboxes.append(checkbox)
        }

        let checkboxContainer: NSView
        if accountPickerAccounts.count > 4 {
            let scrollView = NSScrollView()
            scrollView.hasVerticalScroller = true
            scrollView.documentView = checkboxStack
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            checkboxStack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                checkboxStack.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
                checkboxStack.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
                checkboxStack.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            ])
            scrollView.heightAnchor.constraint(equalToConstant: 120).isActive = true
            scrollView.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
            checkboxContainer = scrollView
        } else {
            checkboxContainer = checkboxStack
        }

        let continueBtn = primaryButton(title: t("Weiter", "Continue"), action: #selector(onAccountPickerContinue))
        continueBtn.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        let cancelBtn = NSButton(title: t("Abbrechen", "Cancel"), target: self, action: #selector(onAccountPickerCancel))
        cancelBtn.bezelStyle = .inline
        cancelBtn.font = .systemFont(ofSize: 12)

        [titleLabel, subtitleLabel, checkboxContainer, continueBtn, cancelBtn].forEach {
            rootStack.addArrangedSubview($0)
        }
        rootStack.setCustomSpacing(8, after: subtitleLabel)
    }

    @objc private func onAccountPickerContinue() {
        let selected = accountPickerCheckboxes.enumerated().compactMap { (i, btn) in
            btn.state == .on ? (accountPickerAccounts.indices.contains(i) ? accountPickerAccounts[i] : nil) : nil
        }
        // Gemerkt, nicht abgehakt: Der Nutzer hat die Konten gewählt, aber der
        // Slot entsteht erst danach. Abgehakt wird beim Erfolg.
        mmZuletztGewaehlteIbans = Set(selected.compactMap { $0.iban })
        let cont = accountPickerContinuation
        accountPickerContinuation = nil
        if selected.isEmpty {
            cont?.resume(returning: nil)
        } else {
            render(step: .connecting)
            cont?.resume(returning: selected)
        }
    }

    @objc private func onAccountPickerCancel() {
        let cont = accountPickerContinuation
        accountPickerContinuation = nil
        cont?.resume(returning: nil)
        // connectTask will throw .cancelled → handleConnectFailure → back to credentials
    }

    private func updateProgress(_ progress: SetupProgress) {
        approvalIconView.image = NSImage(systemSymbolName: progress.iconName, accessibilityDescription: "Setup")
        approvalTitleLabel.stringValue = progress.displayText
        approvalSubtitleLabel.stringValue = progress.subtitle
    }

    // MARK: - Onboarding

    private func renderOnboardingPage(_ page: Int) {
        approvalSpinner.stopAnimation(nil)

        let totalPages = 4
        guard page >= 0 && page < totalPages else { return }

        switch page {
        case 0:
            renderOnboardingPage0()
        case 1:
            renderOnboardingPage1()
        case 2:
            renderOnboardingPage2()
        case 3:
            renderThemeAuswahl()
        default:
            break
        }
    }

    // MARK: - Theme-Auswahl

    /// Zur Wahl stehen nur die vier mitgelieferten Themes.
    ///
    /// Mehr wäre eine Bibliothek im Programm, und die gehört auf die Website: Dort steht
    /// die Galerie, dort lassen sich Themes hochladen, und dort wächst die Auswahl, ohne
    /// dass jemand die App aktualisieren muss. Der Verweis darunter führt genau dorthin.
    private func renderThemeAuswahl() {
        rootStack.alignment = .centerX
        rootStack.spacing = 12

        let titel = NSTextField(labelWithString: t("Wie soll es aussehen?", "How should it look?"))
        titel.font = .systemFont(ofSize: 19, weight: .semibold)
        titel.alignment = .center

        let text = NSTextField(wrappingLabelWithString: t(
            "Das lässt sich jederzeit in den Einstellungen ändern.",
            "You can change this any time in Settings."))
        text.font = .systemFont(ofSize: 13)
        text.textColor = .secondaryLabelColor
        text.alignment = .center

        let alle = ThemeManager.shared.availableThemes()
        let ausgeliefert = ["default", "sunrise", "gameboy", "btx"]
        let auswahl = ausgeliefert.compactMap { id in alle.first { $0.id == id } }

        let aktuell = UserDefaults.standard.string(forKey: "themeId") ?? "default"
        themeVorschauen.removeAll()

        let reihe1 = NSStackView()
        reihe1.orientation = .horizontal
        reihe1.spacing = 10
        let reihe2 = NSStackView()
        reihe2.orientation = .horizontal
        reihe2.spacing = 10

        for (i, theme) in auswahl.enumerated() {
            let kachel = NSStackView()
            kachel.orientation = .vertical
            kachel.alignment = .centerX
            kachel.spacing = 4

            let vorschau = ThemeVorschauView(theme: theme, ausgewaehlt: theme.id == aktuell)
            themeVorschauen[theme.id] = vorschau

            let knopf = NSButton(title: "", target: self, action: #selector(onThemeGewaehlt(_:)))
            knopf.isBordered = false
            knopf.title = ""
            knopf.identifier = NSUserInterfaceItemIdentifier(theme.id)
            knopf.translatesAutoresizingMaskIntoConstraints = false
            knopf.addSubview(vorschau)
            NSLayoutConstraint.activate([
                knopf.widthAnchor.constraint(equalToConstant: 132),
                knopf.heightAnchor.constraint(equalToConstant: 84),
                vorschau.leadingAnchor.constraint(equalTo: knopf.leadingAnchor),
                vorschau.topAnchor.constraint(equalTo: knopf.topAnchor)
            ])

            let name = NSTextField(labelWithString: theme.name)
            name.font = .systemFont(ofSize: 11)
            name.textColor = .secondaryLabelColor
            name.alignment = .center

            kachel.addArrangedSubview(knopf)
            kachel.addArrangedSubview(name)
            (i < 2 ? reihe1 : reihe2).addArrangedSubview(kachel)
        }

        let galerie = NSButton(title: t("Mehr Themes in der Galerie", "More themes in the gallery"),
                               target: self, action: #selector(onThemeGalerie))
        galerie.isBordered = false
        galerie.contentTintColor = .controlAccentColor
        galerie.font = .systemFont(ofSize: 12)

        // Diese Seite ist die LETZTE des Assistenten — erst ihr „Fertig" schreibt das
        // Konto weg (`onOnboardingNext` setzt `outcome` und beendet den Modal-Lauf).
        // Sie hatte keinen Knopf. Wer eine Bank frisch verband, kam bis hierher, konnte
        // ein Theme wählen und dann nichts mehr: kein Weiter, keine Tastaturbedienung,
        // nur das Fenster schließen — und damit galt die ganze Einrichtung als
        // abgebrochen, das Konto war weg. Gemeldet am 25.09.2026, reproduzierbar.
        //
        // Zweitkonten traf es nie: Für die ist `totalPages` 1, der Assistent endet auf
        // Seite 0 mit „Fertig". Betroffen war ausschließlich die Ersteinrichtung — also
        // genau jeder neue Nutzer.
        let knopfReihe = horizontalButtons(
            backTitle: t("Zurück", "Back"),
            backAction: #selector(onOnboardingBack),
            primaryTitle: t("Fertig", "Done"),
            primaryAction: #selector(onOnboardingNext(_:)),
            primaryEnabled: true
        )
        knopfReihe.primary.tag = 3
        knopfReihe.stack.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        // Voreingestellt, damit auch die Eingabetaste ans Ziel führt.
        knopfReihe.primary.keyEquivalent = "\r"

        rootStack.addArrangedSubview(titel)
        rootStack.addArrangedSubview(text)
        rootStack.addArrangedSubview(flexSpacer())
        rootStack.addArrangedSubview(reihe1)
        rootStack.addArrangedSubview(reihe2)
        rootStack.addArrangedSubview(galerie)
        rootStack.addArrangedSubview(flexSpacer())
        rootStack.addArrangedSubview(knopfReihe.stack)

        rootStack.setCustomSpacing(4, after: titel)
        rootStack.setCustomSpacing(16, after: text)
        rootStack.setCustomSpacing(10, after: reihe2)
        rootStack.setCustomSpacing(16, after: galerie)
    }

    @objc private func onThemeGewaehlt(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        UserDefaults.standard.set(id, forKey: "themeId")
        ThemeManager.shared.reloadThemes()
        for (themeId, ansicht) in themeVorschauen {
            ansicht.setzeAuswahl(themeId == id)
        }
    }

    @objc private func onThemeGalerie() {
        if let url = URL(string: "https://simplebanking.de/theme-galerie") {
            NSWorkspace.shared.open(url)
        }
    }

    private func renderOnboardingPage0() {
        rootStack.alignment = .centerX
        rootStack.spacing = 12

        let iconBox = iconContainer(size: 56, cornerRadius: 28, bg: NSColor.systemGreen.withAlphaComponent(0.1), icon: "checkmark.circle.fill", iconSize: 24, tint: .systemGreen)

        let titleLabel = NSTextField(labelWithString: t("Geschafft.", "Done."))
        titleLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        titleLabel.alignment = .center

        let bankName = completedBank?.displayName ?? "Bank"
        let bankConnected = NSTextField(labelWithString: "\(bankName) \(t("verbunden", "connected"))")
        bankConnected.font = .systemFont(ofSize: 13, weight: .medium)
        // `labelColor` bleibt unangetastet, die Abschwächung macht die Ansicht.
        //
        // Vorher stand hier `NSColor.labelColor.withAlphaComponent(0.8)`, und das ist
        // die Falle: `withAlphaComponent` **friert** eine dynamische Systemfarbe auf
        // das Erscheinungsbild ein, das beim Aufruf gerade gilt. Die Ansichten entstehen
        // in `render(step:)`, bevor sie im Fenster hängen — also im Hellmodus. Nachgemessen:
        //
        //   im Hellmodus erzeugt, im Dunkelmodus gelesen
        //     labelColor.withAlphaComponent(0.8) → R 0.00 G 0.00 B 0.00 A 0.80
        //     labelColor                         → R 1.00 G 1.00 B 1.00 A 0.85
        //
        // Im Dunkelmodus stand die Zeile „<Bank> verbunden" damit als schwarze Schrift
        // auf dunklem Grund. Gemeldet am 25.09.2026. `alphaValue` gehört der Ansicht und
        // lässt die Farbe dynamisch.
        bankConnected.textColor = .labelColor
        bankConnected.alphaValue = 0.8
        bankConnected.alignment = .center

        let body = NSTextField(wrappingLabelWithString: t("Ab jetzt siehst du deinen Kontostand direkt in der Menüleiste.", "From now on, your balance is visible directly in the menu bar."))
        body.font = .systemFont(ofSize: 13)
        body.textColor = .secondaryLabelColor
        body.alignment = .center

        let tipBox = infoBox(icon: "lightbulb.fill", t("Tipp: Klick auf den Kontostand in der Menüleiste, um deine Umsätze zu durchsuchen.", "Tip: Click on your balance in the menu bar to browse your transactions."))

        // Nickname field
        let nicknameLabel = NSTextField(labelWithString: t("Kurzname (optional)", "Nickname (optional)"))
        nicknameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nicknameLabel.textColor = .secondaryLabelColor

        let nicknameField = NSTextField(string: collectedNickname ?? "")
        nicknameField.placeholderString = t("z.B. Privat, Reisen, USD…", "e.g. Personal, Travel, USD…")
        nicknameField.font = .systemFont(ofSize: 13)
        nicknameField.isBezeled = true
        nicknameField.bezelStyle = .roundedBezel
        nicknameField.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        self.nicknameTextField = nicknameField

        let isAddingAccount = existingMasterPassword != nil
        let nextTitle = isAddingAccount ? t("Fertig", "Done") : t("Weiter", "Continue")
        let nextBtn = primaryButton(title: nextTitle, action: #selector(onOnboardingNext(_:)))
        nextBtn.tag = 0
        nextBtn.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        rootStack.addArrangedSubview(iconBox)
        rootStack.addArrangedSubview(titleLabel)
        rootStack.addArrangedSubview(bankConnected)
        rootStack.addArrangedSubview(body)
        if !isAddingAccount {
            rootStack.addArrangedSubview(tipBox)
        }
        rootStack.addArrangedSubview(nicknameLabel)
        rootStack.addArrangedSubview(nicknameField)
        rootStack.addArrangedSubview(flexSpacer())
        rootStack.addArrangedSubview(nextBtn)

        rootStack.setCustomSpacing(16, after: iconBox)
        rootStack.setCustomSpacing(4, after: titleLabel)
        rootStack.setCustomSpacing(6, after: bankConnected)
        rootStack.setCustomSpacing(20, after: body)
        if !isAddingAccount {
            rootStack.setCustomSpacing(20, after: tipBox)
        }
        rootStack.setCustomSpacing(4, after: nicknameLabel)
        rootStack.setCustomSpacing(16, after: nicknameField)
    }

    private func renderOnboardingPage1() {
        rootStack.alignment = .leading
        rootStack.spacing = 12

        let titleLabel = NSTextField(labelWithString: t("Alles im Überblick.", "Everything at a glance."))
        titleLabel.font = .systemFont(ofSize: 19, weight: .semibold)

        let subtitle = NSTextField(wrappingLabelWithString: t("So holst du das Beste aus simplebanking heraus.", "Get the most out of simplebanking."))
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor

        let f1 = featureRow(icon: "cursorarrow.rays", title: t("Ein Klick auf deinen Kontostand", "One click on your balance"), body: t("Alle Umsätze sofort durchsuchbar und filterbar.", "All transactions instantly searchable and filterable."))
        let f2 = featureRow(icon: "arrow.clockwise", title: t("Automatische Updates", "Automatic updates"), body: t("Immer aktuell, ohne dass du etwas tun musst.", "Always up to date, without any effort."))
        let f3 = featureRow(icon: "ellipsis", title: t("Rechtsklick für mehr", "Right-click for more"), body: t("Einstellungen, Sperre, Demo-Modus – alles erreichbar.", "Settings, lock, demo mode – all accessible."))

        let features = NSStackView(views: [f1, f2, f3])
        features.orientation = .vertical
        features.spacing = 14
        features.alignment = .leading

        let buttonRow = horizontalButtons(
            backTitle: t("Zurück", "Back"),
            backAction: #selector(onOnboardingBack),
            primaryTitle: t("Weiter", "Continue"),
            primaryAction: #selector(onOnboardingNext(_:)),
            primaryEnabled: true
        )
        buttonRow.primary.tag = 1
        buttonRow.stack.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        rootStack.addArrangedSubview(titleLabel)
        rootStack.addArrangedSubview(subtitle)
        rootStack.addArrangedSubview(features)
        rootStack.addArrangedSubview(flexSpacer())
        rootStack.addArrangedSubview(buttonRow.stack)

        rootStack.setCustomSpacing(4, after: titleLabel)
        rootStack.setCustomSpacing(20, after: subtitle)
        rootStack.setCustomSpacing(20, after: features)
    }

    private func renderOnboardingPage2() {
        rootStack.alignment = .leading
        rootStack.spacing = 12

        let titleLabel = NSTextField(labelWithString: t("100 % sicher. Deine Daten gehören dir.", "100% secure. Your data belongs to you."))
        titleLabel.font = .systemFont(ofSize: 19, weight: .semibold)


        let f1 = featureRow(icon: "checkmark.shield.fill", title: t("Bank-Zugangsdaten verschlüsselt", "Bank credentials encrypted"), body: t("Login + Passwort verschlüsselt im Keychain. Umsätze als lokaler Cache (für CLI/MCP).", "Login + password encrypted in the Keychain. Transactions kept as local cache (for CLI/MCP)."))
        let f2 = featureRow(icon: "touchid", title: t("Touch ID verfügbar", "Touch ID available"), body: t("Einmal einrichten, dann ohne Passwort entsperren.", "Set up once, then unlock without a password."))
        let f3 = featureRow(icon: "wifi.slash", title: t("Kein Cloudkonto", "No cloud account"), body: t("Es gibt kein simplebanking-Backend. Bankabfragen laufen verschlüsselt über YAXI Open Banking; die optionalen KI-Funktionen fragen den Anbieter, den du selbst wählst. Alles andere bleibt auf diesem Mac.", "There is no simplebanking backend. Bank queries run encrypted through YAXI Open Banking; the optional AI features ask the provider you pick yourself. Everything else stays on this Mac."))

        let features = NSStackView(views: [f1, f2, f3])
        features.orientation = .vertical
        features.spacing = 14
        features.alignment = .leading

        let pills = pillsRow(["Open Banking", "Open Source", "macOS native"])

        let buttonRow = horizontalButtons(
            backTitle: t("Zurück", "Back"),
            backAction: #selector(onOnboardingBack),
            // „Los geht's!" nur, wenn danach wirklich los geht. Beim Erstlauf folgt
            // der Assistent für Gehaltstag, Dock und simplesend — dann ist es
            // „Weiter". Gemeldet am 11.11.2026.
            primaryTitle: InitialSetupExtensionPanel.folgtNoch
                ? t("Weiter", "Next") : t("Los geht's!", "Let's go!"),
            primaryAction: #selector(onOnboardingNext(_:)),
            primaryEnabled: true
        )
        buttonRow.primary.tag = 2
        buttonRow.stack.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        rootStack.addArrangedSubview(titleLabel)
        rootStack.addArrangedSubview(features)
        rootStack.addArrangedSubview(pills)
        rootStack.addArrangedSubview(flexSpacer())
        rootStack.addArrangedSubview(buttonRow.stack)

        // Der Untertitel stand hier einmal und sagte „Deine Finanzdaten gehören nur dir."
        // — also dasselbe wie die Überschrift eine Zeile darüber. Gestrichen; sein
        // Abstand hängt jetzt am Titel.
        rootStack.setCustomSpacing(20, after: titleLabel)
        rootStack.setCustomSpacing(14, after: features)
        rootStack.setCustomSpacing(20, after: pills)
    }

    // MARK: - Helpers

    private func t(_ de: String, _ en: String) -> String {
        L10n.t(de, en)
    }

    private func flexSpacer() -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        v.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)
        return v
    }

    private func iconContainer(size: CGFloat, cornerRadius: CGFloat, bg: NSColor, icon: String, iconSize: CGFloat, tint: NSColor) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = bg.cgColor
        container.layer?.cornerRadius = cornerRadius
        container.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: size),
            container.heightAnchor.constraint(equalToConstant: size)
        ])
        let img = NSImageView()
        let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
        img.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        img.contentTintColor = tint
        img.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(img)
        NSLayoutConstraint.activate([
            img.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            img.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    private func primaryButton(title: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.bezelStyle = .regularSquare
        btn.isBordered = true
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8
        btn.keyEquivalent = "\r"
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return btn
    }

    private func merchantButton(title: String, image: NSImage?, action: Selector) -> NSButton {
        let btn = NSButton(title: " " + title, target: self, action: action)
        btn.bezelStyle = .regularSquare
        btn.isBordered = true
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8
        btn.imagePosition = image != nil ? .imageLeading : .noImage
        btn.image = image
        btn.imageScaling = .scaleProportionallyDown
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return btn
    }

    @objc private func onAddRewe()   { outcome = .merchant(.rewe);   NSApp.stopModal(withCode: .stop) }
    @objc private func onAddPayPal() { outcome = .merchant(.paypal); NSApp.stopModal(withCode: .stop) }
    @objc private func onAddDM()     { outcome = .merchant(.dm);     NSApp.stopModal(withCode: .stop) }
    @objc private func onAddAmazon() { outcome = .merchant(.amazon); NSApp.stopModal(withCode: .stop) }

    private func outlineButton(title: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.bezelStyle = .regularSquare
        btn.isBordered = true
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8
        btn.layer?.borderWidth = 1
        btn.layer?.borderColor = NSColor.separatorColor.cgColor
        btn.layer?.backgroundColor = NSColor.clear.cgColor
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return btn
    }

    private func horizontalButtons(
        backTitle: String,
        backAction: Selector,
        primaryTitle: String,
        primaryAction: Selector,
        primaryEnabled: Bool
    ) -> ButtonRow {
        let half = (fieldWidth - 8) / 2

        let back = outlineButton(title: backTitle, action: backAction)
        back.widthAnchor.constraint(equalToConstant: half).isActive = true

        let primary = primaryButton(title: primaryTitle, action: primaryAction)
        primary.widthAnchor.constraint(equalToConstant: half).isActive = true
        primary.isEnabled = primaryEnabled

        let stack = NSStackView(views: [back, primary])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return ButtonRow(stack: stack, back: back, primary: primary)
    }

    private func iconField(_ systemName: String, _ field: NSTextField) -> NSView {
        for c in field.constraints where c.firstAttribute == .width && c.secondItem == nil {
            c.isActive = false
        }
        let img = NSImageView()
        img.image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)
        img.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        img.contentTintColor = .placeholderTextColor
        img.translatesAutoresizingMaskIntoConstraints = false
        img.widthAnchor.constraint(equalToConstant: 16).isActive = true
        img.heightAnchor.constraint(equalToConstant: 16).isActive = true
        img.setContentHuggingPriority(.required, for: .horizontal)
        img.setContentCompressionResistancePriority(.required, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [img, field])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        return row
    }

    private func sectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func infoBox(icon: String = "info.circle", _ text: String, tint: NSColor = .secondaryLabelColor) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(white: 0.5, alpha: 0.08).cgColor
        container.layer?.cornerRadius = 8
        container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        container.layer?.borderWidth = 0.5
        container.translatesAutoresizingMaskIntoConstraints = false

        let img = NSImageView()
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        img.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        img.contentTintColor = tint
        img.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([img.widthAnchor.constraint(equalToConstant: 16), img.heightAnchor.constraint(equalToConstant: 16)])

        let lbl = NSTextField(wrappingLabelWithString: text)
        lbl.font = .systemFont(ofSize: 11)
        lbl.textColor = .secondaryLabelColor

        let inner = NSStackView(views: [img, lbl])
        inner.orientation = .horizontal
        inner.spacing = 8
        inner.alignment = .top
        inner.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            inner.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            inner.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            inner.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])
        container.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        return container
    }

    private func featureRow(icon: String, title: String, body: String) -> NSView {
        let iconBox = iconContainer(size: 40, cornerRadius: 12, bg: NSColor(white: 0.5, alpha: 0.12), icon: icon, iconSize: 18, tint: .labelColor)

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 13, weight: .semibold)

        let bodyLbl = NSTextField(wrappingLabelWithString: body)
        bodyLbl.font = .systemFont(ofSize: 12)
        bodyLbl.textColor = .secondaryLabelColor

        // Die Breite muss stehen, sonst sucht sich der Fließtext seine eigene.
        //
        // `rootStack` hat `alignment = .leading`: Seine Kinder werden **nicht** auf die
        // volle Breite gezogen, sie bekommen ihre natürliche. Die eines umbrechenden
        // Labels ist die der ungebrochenen Zeile, und AppKit umbricht dann nach eigenem
        // Gutdünken — über den rechten Rand der Seite hinaus. Sichtbar wurde das am
        // längsten Absatz („Kein Cloudkonto"), der deutlich näher an die Fensterkante
        // lief als die Überschrift darüber.
        let textBreite = fieldWidth - 40 - 12   // Inhaltsbreite minus Symbol und Abstand
        bodyLbl.preferredMaxLayoutWidth = textBreite
        bodyLbl.widthAnchor.constraint(equalToConstant: textBreite).isActive = true
        titleLbl.widthAnchor.constraint(lessThanOrEqualToConstant: textBreite).isActive = true

        let textStack = NSStackView(views: [titleLbl, bodyLbl])
        textStack.orientation = .vertical
        textStack.spacing = 2
        textStack.alignment = .leading

        let row = NSStackView(views: [iconBox, textStack])
        row.orientation = .horizontal
        row.spacing = 12
        row.alignment = .centerY
        row.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        return row
    }

    private func pillsRow(_ labels: [String]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 6
        for label in labels {
            let pill = NSView()
            pill.wantsLayer = true
            pill.layer?.cornerRadius = 12
            pill.layer?.borderColor = NSColor.separatorColor.cgColor
            pill.layer?.borderWidth = 0.5
            pill.translatesAutoresizingMaskIntoConstraints = false

            let lbl = NSTextField(labelWithString: label)
            lbl.font = .systemFont(ofSize: 11, weight: .medium)
            lbl.translatesAutoresizingMaskIntoConstraints = false
            pill.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
                lbl.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
                lbl.topAnchor.constraint(equalTo: pill.topAnchor, constant: 4),
                lbl.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -4),
            ])
            stack.addArrangedSubview(pill)
        }
        return stack
    }

    private func updateBankChip() {
        if let conn = selectedConnection {
            selectedBankChipLabel.stringValue = conn.displayName
            selectedBankChipView.isHidden = false
            selectedBankChipView.layer?.borderColor = NSColor.controlAccentColor.cgColor
        } else {
            selectedBankChipView.isHidden = true
        }
    }

    // MARK: - Actions: Welcome

    @objc private func onWelcomeConnect() {
        mmGewaehlt = false
        render(step: .masterPassword)
    }

    /// Derselbe Weg wie „Jetzt verbinden", nur mit dem Import dazwischen: Das
    /// Hauptkennwort muss **vorher** stehen, denn ohne es gibt es keine Zugangsdaten
    /// und ohne die keinen Slot, in den der Verlauf später gehört.
    @objc private func onWelcomeMoneyMoney() {
        mmGewaehlt = true
        render(step: .masterPassword)
    }

    @objc private func onWelcomeDemo() {
        outcome = .demoMode
        NSApp.stopModal(withCode: .stop)
    }

    /// Sicherung einspielen statt neu einrichten.
    ///
    /// Der Weg gehört hierher, weil man nach einer Neuinstallation genau hier landet —
    /// und weil die Alternative ist, erst eine Bank zu verbinden und die Sicherung
    /// danach zu suchen. Nach dem Einspielen wird die App neu gestartet: Der Assistent
    /// läuft gerade modal, und die Konten, die gleich da sind, gehören nicht mehr zu
    /// seinem Ablauf.
    @objc private func onWelcomeRestore() {
        let auswahl = NSOpenPanel()
        auswahl.allowsMultipleSelection = false
        auswahl.canChooseDirectories = false
        auswahl.allowedContentTypes = [BackupArchive.dateiendung].compactMap { .init(filenameExtension: $0) }
        auswahl.message = t("Sicherung wählen", "Choose backup")
        guard auswahl.runModal() == .OK, let quelle = auswahl.url else { return }

        let hilfe = (try? Data(contentsOf: quelle)).flatMap { BackupArchive.merkhilfe(aus: $0) }
        let blatt = PassphraseSheet(
            zweck: .einspielen(merkhilfe: hilfe),
            fertig: { [weak self] passphrase, _ in
                guard let self else { return }
                self.panel.endSheet(self.passphraseFenster ?? NSWindow())
                self.passphraseFenster = nil
                self.sicherungEinspielen(quelle: quelle, passphrase: passphrase)
            },
            abbrechen: { [weak self] in
                guard let self, let fenster = self.passphraseFenster else { return }
                self.panel.endSheet(fenster)
                self.passphraseFenster = nil
            })

        let host = NSHostingController(rootView: blatt)
        let fenster = NSWindow(contentViewController: host)
        fenster.styleMask = [.titled]
        passphraseFenster = fenster
        panel.beginSheet(fenster)
    }

    private func sicherungEinspielen(quelle: URL, passphrase: String) {
        let ergebnis = NSAlert()
        do {
            let bericht = try BackupArchive.einspielen(try Data(contentsOf: quelle), passphrase: passphrase)
            ergebnis.messageText = t("Sicherung eingespielt", "Backup restored")
            // Derselbe Nachsatz wie in den Einstellungen. Er fehlte hier — ausgerechnet
            // auf dem Weg, den ein Nutzer nach einem Rechnerwechsel nimmt, also genau
            // dann, wenn eine fehlende Datei am schwersten wiegt.
            let fehlend = bericht.anhaengeFehlend + bericht.themesFehlend
            let nachsatz = fehlend == 0 ? "" : t(
                " \(fehlend) Datei(en) konnten nicht geschrieben werden (\(bericht.anhaengeFehlend) Beleg(e), \(bericht.themesFehlend) Theme-Datei(en)).",
                " \(fehlend) file(s) could not be written (\(bericht.anhaengeFehlend) receipt(s), \(bericht.themesFehlend) theme file(s))."
            )
            ergebnis.informativeText = t(
                "\(bericht.konten) Konto/Konten, \(bericht.buchungen) Buchungen, \(bericht.anhaenge) Beleg(e).\(nachsatz) simplebanking startet jetzt neu; die Banken gibst du danach einmal neu frei.",
                "\(bericht.konten) account(s), \(bericht.buchungen) transactions, \(bericht.anhaenge) receipt(s).\(nachsatz) simplebanking will restart now; you grant your bank approvals once afterwards."
            )
            ergebnis.addButton(withTitle: t("Neu starten", "Restart"))
            ergebnis.runModal()

            let konfiguration = NSWorkspace.OpenConfiguration()
            konfiguration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                               configuration: konfiguration) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        } catch {
            ergebnis.alertStyle = .warning
            ergebnis.messageText = t("Einspielen fehlgeschlagen", "Restore failed")
            ergebnis.informativeText = error.localizedDescription
            ergebnis.addButton(withTitle: "OK")
            ergebnis.runModal()
        }
    }

    // MARK: - Actions: Master Password

    @objc private func onMasterPassChanged(_ notification: Notification) {
        updateMasterMatchLabel()
        updateStrengthUI()
    }

    @objc private func onMasterConfirmChanged(_ notification: Notification) {
        updateMasterMatchLabel()
        updateStrengthUI()
    }

    private func updateMasterMatchLabel() {
        let pass = masterPassField.stringValue
        let confirm = masterConfirmField.stringValue
        guard !confirm.isEmpty else {
            masterMatchLabel.isHidden = true
            return
        }
        masterMatchLabel.isHidden = false
        if pass == confirm {
            masterMatchLabel.stringValue = "✓ \(t("Passwörter stimmen überein", "Passwords match"))"
            masterMatchLabel.textColor = .systemGreen
        } else {
            masterMatchLabel.stringValue = "✗ \(t("Passwörter stimmen nicht überein", "Passwords do not match"))"
            masterMatchLabel.textColor = .systemRed
        }
    }

    @objc private func onMasterPasswordBack() {
        render(step: .welcome)
    }

    @objc private func onMasterPasswordContinue() {
        let pass = masterPassField.stringValue
        let confirm = masterConfirmField.stringValue
        guard pass.count >= 4 else {
            masterMatchLabel.stringValue = "✗ \(t("Mindestens 6 Zeichen", "At least 6 characters"))"
            masterMatchLabel.textColor = .systemRed
            masterMatchLabel.isHidden = false
            NSSound.beep()
            return
        }
        guard pass == confirm else {
            masterMatchLabel.stringValue = "✗ \(t("Passwörter stimmen nicht überein", "Passwords do not match"))"
            masterMatchLabel.textColor = .systemRed
            masterMatchLabel.isHidden = false
            NSSound.beep()
            return
        }
        collectedMasterPassword = pass
        // Nur wenn der Nutzer den Import auf der ersten Seite gewählt hat. Die
        // bloße Anwesenheit einer MoneyMoney-Datenbank ist kein Auftrag.
        let mmMoeglich = mmGewaehlt && MoneyMoneyLesepfad.istVorhanden
        render(step: mmMoeglich ? .moneymoneyAngebot : .bankSearch)
    }

    // MARK: - Actions: Bank Search

    @objc private func onSearchFieldChanged(_ notification: Notification) {
        liveSearchBanks()
    }

    private func autocompleteSelectionChanged() {
        guard let table = autocompleteTable else { return }
        let idx = table.selectedRow
        guard idx >= 0, idx < filteredConnections.count else { return }
        selectedConnection = filteredConnections[idx]
        bankSearchField.stringValue = filteredConnections[idx].displayName
        updateBankChip()
        hideAutocompletePanel()
        searchContinueButton?.isEnabled = true
    }

    @objc private func autocompleteTableDoubleClick() {
        autocompleteSelectionChanged()
    }

    private func liveSearchBanks() {
        let query = bankSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !query.isEmpty else {
            filteredConnections = []
            hideAutocompletePanel()
            return
        }

        searchDebounceTask?.cancel()
        searchDebounceTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            // 400 ms debounce
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }

            let results = await YaxiService.searchBanks(query: query)
            guard !Task.isCancelled else { return }

            Self.enqueueOnMainRunLoop { [weak self] in
                guard let self else { return }
                MainActor.assumeIsolated {
                    guard case .bankSearch = self.step else { return }
                    self.filteredConnections = results
                    guard !results.isEmpty else {
                        self.hideAutocompletePanel()
                        return
                    }
                    self.autocompleteTable?.reloadData()
                    self.autocompleteTable?.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                    self.showAutocompletePanel()
                }
            }
        }
    }

    private func showAutocompletePanel() {
        // Build panel on first use
        if autocompletePanel == nil {
            let tableView = NSTableView()
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("bank"))
            column.isEditable = false
            tableView.addTableColumn(column)
            tableView.headerView = nil
            tableView.rowHeight = 28
            tableView.dataSource = self
            tableView.delegate = self
            tableView.doubleAction = #selector(autocompleteTableDoubleClick)
            tableView.target = self
            tableView.focusRingType = .none
            tableView.translatesAutoresizingMaskIntoConstraints = false
            autocompleteTable = tableView

            let scrollView = NSScrollView()
            scrollView.documentView = tableView
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.borderType = .noBorder

            let acPanel = NSPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: true
            )
            acPanel.level = .popUpMenu
            acPanel.isOpaque = false
            acPanel.hasShadow = true
            acPanel.contentView = scrollView
            acPanel.backgroundColor = .controlBackgroundColor
            autocompletePanel = acPanel
        }

        autocompleteTable?.reloadData()

        // Position below bankSearchField in screen coordinates
        guard let fieldWindow = bankSearchField.window,
              let screenFrame = bankSearchField.window?.convertToScreen(
                bankSearchField.convert(bankSearchField.bounds, to: nil)
              ) else { return }

        let rowCount = min(filteredConnections.count, 7)
        let acPanelHeight = CGFloat(rowCount) * 28 + 4
        let panelFrame = NSRect(
            x: screenFrame.minX,
            y: screenFrame.minY - acPanelHeight - 2,
            width: screenFrame.width,
            height: acPanelHeight
        )

        autocompletePanel?.setFrame(panelFrame, display: false)

        if autocompletePanel?.parent == nil {
            fieldWindow.addChildWindow(autocompletePanel!, ordered: .above)
        }
        autocompletePanel?.orderFront(nil)
    }

    private func hideAutocompletePanel() {
        guard let acPanel = autocompletePanel, acPanel.isVisible else { return }
        acPanel.parent?.removeChildWindow(acPanel)
        acPanel.orderOut(nil)
    }

    // MARK: - NSTableViewDataSource

    nonisolated func numberOfRows(in tableView: NSTableView) -> Int {
        MainActor.assumeIsolated { filteredConnections.count }
    }

    // MARK: - NSTableViewDelegate

    nonisolated func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        MainActor.assumeIsolated {
            let conn = filteredConnections[row]
            let flag = BankCountryResolver.flagge(fuer: conn.countries)
            let cell = NSTextField(labelWithString: "\(conn.displayName)  \(flag)")
            cell.font = .systemFont(ofSize: 13)
            cell.lineBreakMode = .byTruncatingTail
            return cell
        }
    }

    nonisolated func tableViewSelectionDidChange(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard let event = NSApp.currentEvent else { return }
            switch event.type {
            case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
                autocompleteSelectionChanged()
            default:
                break
            }
        }
    }

    // MARK: - NSTextFieldDelegate (keyboard navigation)

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === bankSearchField,
              let table = autocompleteTable,
              let acPanel = autocompletePanel, acPanel.isVisible else { return false }

        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            let next = min(table.selectedRow + 1, filteredConnections.count - 1)
            table.selectRowIndexes(IndexSet(integer: max(next, 0)), byExtendingSelection: false)
            table.scrollRowToVisible(max(next, 0))
            return true
        case #selector(NSResponder.moveUp(_:)):
            let prev = max(table.selectedRow - 1, 0)
            table.selectRowIndexes(IndexSet(integer: prev), byExtendingSelection: false)
            table.scrollRowToVisible(prev)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            autocompleteSelectionChanged()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hideAutocompletePanel()
            return true
        default:
            return false
        }
    }

    @objc private func onSearchBack() {
        render(step: .masterPassword)
    }

    @objc private func onSearchContinue() {
        guard let conn = selectedConnection else { return }

        searchContinueButton?.isEnabled = false
        discoverSpinner.startAnimation(nil)
        searchHelperLabel.stringValue = ""

        // Build DiscoveredBank from the already-selected ConnectionInfo
        discoverResult = DiscoveredBank(
            id: conn.id.description,
            displayName: conn.displayName,
            logoId: conn.logoID,
            credentials: DiscoveredBankCredentials(
                full: conn.credentials.full,
                userId: conn.credentials.userID,
                none: conn.credentials.none
            ),
            userIdLabel: conn.userIDLabel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            advice: conn.advice?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        )

        discoverTask?.cancel()
        discoverTask = Task.detached(priority: .userInitiated) { [weak self, conn] in
            guard let self else { return }
            // Preserve session tokens so YAXI can reuse an existing recurring consent
            // (push TAN instead of full browser redirect on re-connect).
            await YaxiService.clearConnectionDataKeepingSessions()
            guard !Task.isCancelled else { return }
            YaxiService.storeConnectionInfo(conn)
            Self.enqueueOnMainRunLoop { [weak self] in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.discoverSpinner.stopAnimation(nil)
                    self.render(step: .credentials)
                }
            }
        }
    }

    @objc private func onIBANFieldChanged(_ notification: Notification) {
        guard !isFormattingIBAN else { return }

        let raw = ibanField.stringValue
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        // Format IBAN as groups of 4 (DE89 3704 0044 ...)
        var formatted = ""
        for (i, ch) in raw.enumerated() {
            if i > 0 && i % 4 == 0 { formatted += " " }
            formatted += String(ch)
        }
        isFormattingIBAN = true
        ibanField.stringValue = formatted
        isFormattingIBAN = false

        // Reset detection if IBAN changed
        if raw.count < 15 {
            ibanPreviewBank = nil
            ibanDetectedRow.isHidden = true
            ibanNotFoundMailButton.isHidden = true
            discoverTask?.cancel()
            searchHelperLabel.stringValue = ""
            searchContinueButton?.isEnabled = false
        } else {
            ibanNotFoundMailButton.isHidden = true
            triggerLiveIBANPreview(iban: raw)
        }
    }

    private func triggerLiveIBANPreview(iban: String) {
        discoverTask?.cancel()
        ibanDetectedRow.isHidden = true
        ibanPreviewBank = nil
        ibanNotFoundMailButton.isHidden = true
        searchContinueButton?.isEnabled = false
        discoverSpinner.startAnimation(nil)
        searchHelperLabel.stringValue = L10n.t("Bank wird erkannt…", "Detecting bank…")
        searchHelperLabel.textColor = .secondaryLabelColor

        discoverTask = Task.detached(priority: .userInitiated) { [weak self] in
            // Debounce: wait for typing to settle
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self else { return }

            let bank = await YaxiService.previewBank(iban: iban)
            guard !Task.isCancelled else { return }

            Self.enqueueOnMainRunLoop { [weak self] in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.discoverSpinner.stopAnimation(nil)
                    if let bank {
                        self.ibanPreviewBank = bank
                        self.ibanDetectedLabel.stringValue = "\(bank.displayName) \(L10n.t("erkannt", "detected"))"
                        self.ibanDetectedRow.isHidden = false
                        self.searchHelperLabel.stringValue = ""
                        self.ibanNotFoundMailButton.isHidden = true
                        self.searchContinueButton?.isEnabled = true
                    } else {
                        self.ibanPreviewBank = nil
                        self.ibanDetectedRow.isHidden = true
                        self.searchHelperLabel.stringValue = L10n.t("Ungültige IBAN – bitte prüfen", "Invalid IBAN – please check")
                        self.searchHelperLabel.textColor = .secondaryLabelColor
                        self.ibanNotFoundMailButton.isHidden = false
                        self.searchContinueButton?.isEnabled = false
                    }
                }
            }
        }
    }

    @objc private func openEbonHelp() {
        NSWorkspace.shared.open(URL(string: "https://www.simplebanking.de/ebons")!)
    }

    @objc private func openSupportMail() {
        NSWorkspace.shared.open(URL(string: "mailto:support@simplebanking.de?subject=IBAN")!)
    }

    // MARK: - Actions: Credentials

    @objc private func onCredentialsBack() {
        credentialsStatusLabel.stringValue = ""
        credentialsStatusLabel.isHidden = true
        discoverResult = nil
        render(step: .bankSearch)
    }

    @objc private func onCredentialsConnect() {
        let user = userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = passField.stringValue

        AppLogger.log(
            "SetupUI connect tapped userLen=\(user.count) passLen=\(pass.count)",
            category: "SetupUI"
        )

        credentialsStatusLabel.stringValue = ""
        credentialsStatusLabel.isHidden = true

        let bankName = discoverResult?.displayName ?? selectedConnection?.displayName
        let payload = CredentialsPanel.Result(
            iban: "",
            userId: user,
            password: pass,
            bankName: bankName
        )
        let options = SetupConnectOptions(
            diagnosticsEnabled: diagnosticsLoggingEnabled
        )
        beginConnection(with: payload, selectedBankName: bankName, options: options)
    }

    private func beginConnection(
        with payload: CredentialsPanel.Result,
        selectedBankName: String?,
        options: SetupConnectOptions
    ) {
        guard let masterPassword = collectedMasterPassword else { return }

        AppLogger.log(
            "SetupUI beginConnection selectedBank=\(selectedBankName ?? "-") diagnostics=\(options.diagnosticsEnabled)",
            category: "SetupUI"
        )
        render(step: .connecting)
        let action = connectAction
        connectTask?.cancel()

        var optionsWithProgress = options
        optionsWithProgress.onProgress = { [weak self] progress in
            Self.enqueueOnMainRunLoop { [weak self] in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.updateProgress(progress)
                }
            }
        }
        optionsWithProgress.onPickAccount = { [weak self] accounts in
            return await withCheckedContinuation { (cont: CheckedContinuation<[RoutexModels.Account]?, Never>) in
                Self.enqueueOnMainRunLoop { [weak self] in
                    guard let self else {
                        cont.resume(returning: nil)
                        return
                    }
                    MainActor.assumeIsolated {
                        self.accountPickerAccounts = accounts
                        self.accountPickerContinuation = cont
                        self.render(step: .accountPicker)
                    }
                }
            }
        }

        connectTask = Task.detached(priority: .userInitiated) { [weak self] in
            AppLogger.log("SetupUI connect task started", category: "SetupUI")
            do {
                AppLogger.log("SetupUI connectAction invoke", category: "SetupUI")
                let bank = try await action(payload, selectedBankName, optionsWithProgress, masterPassword)
                AppLogger.log("SetupUI connectAction success bank=\(bank.displayName)", category: "SetupUI")
                guard !Task.isCancelled else { return }
                Self.enqueueOnMainRunLoop { [weak self] in
                    guard let self else { return }
                    MainActor.assumeIsolated {
                        self.handleConnectSuccess(bank, masterPassword: masterPassword)
                    }
                }
            } catch is CancellationError {
                AppLogger.log("SetupUI connect task cancelled", category: "SetupUI", level: "WARN")
                return
            } catch {
                let setupError = error as? SetupConnectActionError
                let message = setupError?.message ?? error.localizedDescription
                let diagnosticsLogURL = setupError?.diagnosticsLogURL
                AppLogger.log("SetupUI connectAction failed error=\(message)", category: "SetupUI", level: "ERROR")
                guard !Task.isCancelled else { return }
                Self.enqueueOnMainRunLoop { [weak self] in
                    guard let self else { return }
                    MainActor.assumeIsolated {
                        self.handleConnectFailure(message: message, diagnosticsLogURL: diagnosticsLogURL)
                    }
                }
            }
        }
    }

    // MARK: - Actions: Connecting

    @objc private func onCancelConnection() {
        connectTask?.cancel()
        render(step: .credentials)
    }

    // MARK: - Actions: Onboarding

    @objc private func onOnboardingBack() {
        guard case .onboarding(let page) = step else { return }
        if page > 0 {
            render(step: .onboarding(page: page - 1))
        }
    }

    @objc private func onOnboardingNext(_ sender: NSButton) {
        guard case .onboarding(let page) = step else { return }
        // Save nickname from page 0
        if page == 0 {
            let text = nicknameTextField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            collectedNickname = text.isEmpty ? nil : text
        }
        // Zweitkonto: nur Seite 0, dann fertig — die Theme-Auswahl gehört nicht dazu,
        // wer ein zweites Konto anlegt, hat sein Aussehen längst gewählt.
        let totalPages = existingMasterPassword != nil ? 1 : 4
        if page < totalPages - 1 {
            render(step: .onboarding(page: page + 1))
        } else {
            // Last page: done
            if let pw = collectedMasterPassword, let bank = completedBank {
                outcome = .realBanking(masterPassword: pw, bank: bank)
            }
            NSApp.stopModal(withCode: .stop)
        }
    }

    // MARK: - Connect Result Handling

    /// Der Grund steht jetzt in `Hauptthread` — dort, wo auch alle anderen ihn
    /// finden, die aus dem modalen Assistenten heraus Arbeit starten.
    nonisolated private static func enqueueOnMainRunLoop(_ block: @escaping @Sendable () -> Void) {
        Hauptthread.sprung(block)
    }

    private func handleConnectSuccess(_ bank: DiscoveredBank, masterPassword: String) {
        hasFailedOnce = false
        latestDiagnosticsLogURL = nil
        completedBank = bank
        collectedMasterPassword = masterPassword

        // Jetzt steht die Bank, also kann das Vorhaben fortschreiben. Über die IBAN,
        // weil der Nutzer im Kontoauswahl-Schritt abwählen darf; und die ganze Bank
        // dazu, damit ein Eintrag, den er nicht mehr wollte, nicht für immer offen
        // bleibt und der Assistent bei jedem Start erneut danach fragt.
        if !MoneyMoneyVorhaben.offene.isEmpty {
            // Welche Konten dieser Bank der Verlauf betrifft.
            //
            // Zuerst die Kontoauswahl des Assistenten — dort darf der Nutzer
            // abwählen. Sie erscheint aber **nicht immer**: Nennt die Bank nur ein
            // Konto, fragt der Verbindungsweg gar nicht, und dann stand hier eine
            // leere Menge. Der Verlauf blieb aus — ohne Fehler, ohne Zeile im
            // Protokoll. Gemessen am 11.11.2026: Bank verbunden, 233 Buchungen vom
            // Abruf, die 1.800 aus MoneyMoney nie angekommen.
            let uebernommene = MoneyMoneyVorhaben.zuUebernehmen(
                gewaehlt: mmZuletztGewaehlteIbans,
                bankKennung: bank.id,
                offene: MoneyMoneyVorhaben.offene)
            MoneyMoneyVorhaben.abhaken(ibans: uebernommene)
            if let verbindungsId = bank.id {
                MoneyMoneyVorhaben.bankAbhaken(verbindungsId: verbindungsId)
            }
            mmZuletztGewaehlteIbans = []
            // Der Verlauf selbst wird NICHT hier nachgetragen: Den Slot, in den er
            // gehört, legt erst der Aufrufer an, nachdem `runModal` zurückgekehrt
            // ist. Ein Nachtrag an dieser Stelle fand nie einen Slot. Die Ablage
            // und das Vorhaben überleben den Assistenten, `MoneyMoneyNachtrag`
            // holt es danach.
        }
        // Always show page 0 (success + nickname input) — for second account it's the only page.
        render(step: .onboarding(page: 0))
    }

    private func handleConnectFailure(message: String, diagnosticsLogURL: URL?) {
        hasFailedOnce = true
        if let diagnosticsLogURL {
            latestDiagnosticsLogURL = diagnosticsLogURL
        }
        approvalSpinner.stopAnimation(nil)
        var displayMessage = message
        if diagnosticsLogURL != nil {
            displayMessage += "\n\(t("Diagnoseprotokoll wurde erstellt.", "Diagnostic log has been created."))"
        }
        credentialsStatusLabel.stringValue = displayMessage
        credentialsStatusLabel.textColor = .systemRed
        credentialsStatusLabel.isHidden = false
        render(step: .credentials)
    }

    // MARK: - Diagnostics

    private func makeDiagnosticsSection() -> NSView {
        diagnosticsToggle.state = diagnosticsLoggingEnabled ? .on : .off

        let title = NSTextField(labelWithString: t("Fehlerdiagnose", "Error diagnostics"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor

        if let latestDiagnosticsLogURL {
            diagnosticsLogPathLabel.stringValue = "\(t("Letztes Protokoll", "Latest log")): \(latestDiagnosticsLogURL.lastPathComponent)"
            diagnosticsLogPathLabel.isHidden = false
        } else {
            diagnosticsLogPathLabel.stringValue = ""
            diagnosticsLogPathLabel.isHidden = true
        }

        diagnosticsOpenFolderButton.isEnabled = FileManager.default.fileExists(atPath: AppLogger.logDirectoryURL.path)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 6
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(diagnosticsToggle)
        stack.addArrangedSubview(diagnosticsPrivacyLabel)
        stack.addArrangedSubview(diagnosticsDeliveryLabel)
        if !diagnosticsLogPathLabel.isHidden {
            stack.addArrangedSubview(diagnosticsLogPathLabel)
        }
        stack.addArrangedSubview(diagnosticsOpenFolderButton)
        // „Problem melden"-Button nur wenn ein Pending-Report existiert (= im
        // Setup-Warmup ist ein UnexpectedError gecaptured worden). User klickt
        // → NSAlert mit Privacy-Hinweis + Mail-Composer mit Trace-Attachment.
        if ErrorReportStore.shared.pendingReport != nil {
            stack.addArrangedSubview(reportProblemButton)
        }
        return stack
    }

    @objc private func onDiagnosticsToggleChanged() {
        diagnosticsLoggingEnabled = diagnosticsToggle.state == .on
    }

    @objc private func onReportProblem() {
        ErrorReportStore.shared.presentManually()
    }

    @objc private func onOpenDiagnosticsFolder() {
        let rootDir = AppLogger.logDirectoryURL
        // Try to select the latest log file directly; fall back to opening the root folder.
        if let latestDiagnosticsLogURL,
           FileManager.default.fileExists(atPath: latestDiagnosticsLogURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([latestDiagnosticsLogURL])
        } else if FileManager.default.fileExists(atPath: rootDir.path) {
            NSWorkspace.shared.open(rootDir)
        } else {
            // Create directory so it can be opened.
            try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(rootDir)
        }
    }
}

// MARK: - Backward-compatibility typealias
typealias SetupFlowPanel = SetupWizardPanel
