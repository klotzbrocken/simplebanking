import AppKit
import SwiftUI

/// Hosts the unified `DashboardView` in a themed, resizable `NSPanel` — mirrors the
/// `TransactionsPanel` hosting pattern. One instance, reused; `show(tab:…)` deep-links to a tab.
@MainActor
final class DashboardPanel: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private let model: DashboardModel

    var isVisible: Bool { panel.isVisible }

    // Feste Fenstergröße = maximierte Umsatzliste (TransactionsPanel im Breit-Modus).
    static let defaultWidth: CGFloat = TransactionsPanel.wideWidth     // 840
    static let defaultHeight: CGFloat = TransactionsPanel.panelHeight  // 620

    override init() {
        model = DashboardModel()
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.defaultWidth, height: Self.defaultHeight),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.title = "Dashboard"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = NSColor(name: nil) { appearance in
            let theme = ThemeManager.shared.currentTheme
            return appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
                ? theme.panelDarkColor
                : theme.panelLightColor
        }
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        if #available(macOS 11.0, *) {
            panel.toolbarStyle = .unifiedCompact
        }
        panel.collectionBehavior = [.fullScreenNone, .managed]
        panel.isReleasedWhenClosed = false
        // Da die Titelleiste transparent/versteckt ist: auch per Fenster-Hintergrund verschiebbar.
        panel.isMovableByWindowBackground = true
        panel.delegate = self

        let host = NSHostingView(rootView: DashboardView(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        // Der Host darf die Fenstergröße NICHT steuern — sonst springt das Fenster beim Tab-Wechsel
        // auf die Idealgröße des neuen Tab-Inhalts zurück. Größe kommt allein vom (resizable) Panel.
        if #available(macOS 13.0, *) {
            host.sizingOptions = []
        }
        let content = NSView()
        content.addSubview(host)
        panel.contentView = content
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            host.topAnchor.constraint(equalTo: content.topAnchor),
            host.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    /// Open (or re-focus) the dashboard at `tab`, refreshing the data snapshot.
    func show(tab: DashboardTab,
              transactions: [TransactionsResponse.Transaction],
              balance: Double?,
              slot: BankSlot?,
              isUnified: Bool) {
        model.apply(transactions: transactions, balance: balance, slot: slot, isUnified: isUnified)
        model.tab = tab
        if !panel.isVisible {
            clampAndCenterToScreen()
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Aktualisiert den Daten-/Bank-Snapshot eines bereits geöffneten Dashboards
    /// (z.B. nach einem Slot-Wechsel/Refresh) — Bank, Saldo und Transaktionen atomar.
    func refresh(transactions: [TransactionsResponse.Transaction], balance: Double?,
                 slot: BankSlot?, isUnified: Bool) {
        guard panel.isVisible else { return }
        model.apply(transactions: transactions, balance: balance, slot: slot, isUnified: isUnified)
    }

    /// So groß wie die breite Umsatzliste, kleiner nur auf kleinen Bildschirmen. Gilt auch für die Einstellungen.
    static func inhaltsgroesse(auf schirm: NSScreen?) -> NSSize {
        let sichtbar = (schirm ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        return NSSize(width: min(defaultWidth, sichtbar.width - 24), height: min(defaultHeight, sichtbar.height - 24))
    }

    /// Feste Größe + zentriert.
    private func clampAndCenterToScreen() {
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = Self.inhaltsgroesse(auf: panel.screen)
        panel.setContentSize(size)
        panel.contentMinSize = size
        panel.contentMaxSize = size   // fix: keine manuelle Größenänderung nötig/möglich
        let frame = panel.frame
        panel.setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2))
    }

    func close() {
        panel.orderOut(nil)
    }
}
