import AppKit
import SwiftUI

// MARK: - WhatsNewSheet
//
// Zeigt eine kuratierte Liste von User-sichtbaren Highlights nach einem
// Versions-Update. Trigger: `CFBundleShortVersionString` ≠ dem persistierten
// `simplebanking.lastSeenWhatsNewVersion`. Wird nicht auf Erst-Installation
// gezeigt — der InitialSetupExtensionSheet handled Onboarding separat.
//
// Highlight-Liste pro Version per Hand kuratiert in `WhatsNewContent.highlights`.

@MainActor
enum WhatsNewTrigger {

    private static let storageKey = "simplebanking.lastSeenWhatsNewVersion"

    /// Liefert true wenn die Sheet beim aktuellen Launch gezeigt werden soll.
    /// Setzt das Flag NICHT — der Caller markiert nach erfolgter Anzeige.
    ///
    /// `isExistingUser`: true wenn dieser Mac bereits Credentials hat, also
    /// kein Erst-Setup. Wichtig für das ALLERERSTE Release mit WhatsNew-Sheet
    /// (1.5.0): bestehende User haben dort auch `lastSeen == nil`, weil
    /// das Feature neu ist. Ohne diese Unterscheidung würde 1.5.0 still
    /// markiert und nie angezeigt.
    static func shouldShowOnLaunch(isExistingUser: Bool) -> Bool {
        guard let current = currentVersion() else { return false }
        let lastSeen = UserDefaults.standard.string(forKey: storageKey)
        if lastSeen == nil {
            if isExistingUser {
                // Bestehende Installation + nie WhatsNew gesehen → das erste
                // Release mit Sheet-Feature. Anzeigen, falls Highlights da sind.
                return WhatsNewContent.highlights(for: current) != nil
            } else {
                // Echter Erst-Setup: Onboarding übernimmt. Flag setzen, damit
                // wir beim ersten Update danach NICHT noch das aktuelle Sheet
                // zeigen (dessen Inhalt der User schon im Setup gesehen hat).
                UserDefaults.standard.set(current, forKey: storageKey)
                return false
            }
        }
        if lastSeen == current { return false }
        if let lastSeen, WhatsNewContent.gleicherInhalt(lastSeen, current) { return false }
        return WhatsNewContent.highlights(for: current) != nil
    }

    static func markShown() {
        guard let current = currentVersion() else { return }
        UserDefaults.standard.set(current, forKey: storageKey)
    }

    static func currentVersion() -> String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }
}

/// Bewusst nicht modal: Unter `runModal` sperrte das Fenster die ganze App, auch wenn es
/// gar nicht zu sehen war. Entsperren und Beenden taten dann nichts (Issue #20).
@MainActor
final class WhatsNewPanel: NSObject, NSWindowDelegate {

    let panel: NSPanel
    private let version: String
    private let onClose: () -> Void

    init(version: String, onClose: @escaping () -> Void) {
        self.version = version
        self.onClose = onClose
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 540),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Neu in simplebanking"
        panel.isFloatingPanel = true
        panel.level = .floating
        // Ein NSPanel blendet sich sonst aus, sobald eine andere App vorn ist.
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 480, height: 540)
        panel.maxSize = NSSize(width: 480, height: 540)
        super.init()
        panel.delegate = self
    }

    func show() {
        let view = WhatsNewSheet(
            version: version,
            highlights: WhatsNewContent.highlights(for: version) ?? [],
            onClose: { [weak self] in self?.panel.close() }
        )
        let host = NSHostingView(rootView: view)
        host.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(host)
        panel.contentView = content
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            host.topAnchor.constraint(equalTo: content.topAnchor),
            host.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        NSApp.activate(ignoringOtherApps: true)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

// MARK: - SwiftUI sheet

struct WhatsNewItem: Identifiable {
    let id = UUID()
    let icon: String      // SF Symbol
    let tint: Color
    let title: String
    let description: String
}

@MainActor
struct WhatsNewSheet: View {

    let version: String
    let highlights: [WhatsNewItem]
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            // Mit sichtbarer Leiste: Bei acht Einträgen sieht man drei auf einmal, und
            // ohne Leiste ist nicht erkennbar, dass darunter noch etwas kommt.
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(highlights) { item in
                        highlightCard(item)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)
            }
            Divider().opacity(0.5)
            footer
        }
        .frame(width: 480, height: 540)
        .background(Color.panelBackground)
    }

    private var header: some View {
        HStack(spacing: 12) {
            appIconView
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("Neu in simplebanking", "What's new in simplebanking"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.sbTextSecondary)
                Text("Version \(version)")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.sbTextPrimary)
            }
            Spacer()
            Button(action: { onClose() }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundColor(.sbTextSecondary.opacity(0.6))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private var appIconView: some View {
        if let icon = AppIconLoader.load() {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: 36, height: 36)
        } else {
            Image(systemName: "creditcard.fill")
                .font(.system(size: 24))
                .foregroundColor(.sbBlueStrong)
                .frame(width: 36, height: 36)
        }
    }

    private func highlightCard(_ item: WhatsNewItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(item.tint.opacity(0.15))
                    .frame(width: 36, height: 36)
                Image(systemName: item.icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(item.tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.sbTextPrimary)
                Text(item.description)
                    .font(.system(size: 12))
                    .foregroundColor(.sbTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10).fill(Color.sbSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10).stroke(Color.sbBorder, lineWidth: 0.5)
        )
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Nur wer noch nicht eingetragen ist — sonst fragt jedes Update erneut.
            if !NewsletterSignup.hasSubscribed {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("Das war neu. Künftig per Mail erfahren?",
                                "That's what's new. Want it by email next time?"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.sbTextPrimary)
                    NewsletterSignupView(source: "whatsnew-\(version)", zeigeUeberschrift: false)
                }
                Divider().opacity(0.4)
            }
            footerButtons
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(Color.panelBackground)
    }

    private var footerButtons: some View {
        HStack(spacing: 10) {
            Link(destination: Unterstuetzen.github) {
                Text(L10n.t("Auf GitHub unterstützen ⭐", "Support on GitHub ⭐"))
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .foregroundColor(.sbTextPrimary)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.yellow.opacity(0.2)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.yellow, lineWidth: 1))
            }
            Spacer()
            Button(action: { onClose() }) {
                Text(L10n.t("Loslegen", "Get started"))
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .foregroundColor(.white)
                    .background(
                        RoundedRectangle(cornerRadius: 8).fill(Color.sbBlueStrong)
                    )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Per-version highlight content

@MainActor
enum WhatsNewContent {

    /// Liefert nil wenn für diese Version keine Highlights kuratiert wurden
    /// — dann zeigt der Trigger keine Sheet (still update).
    /// Zwei Versionen mit derselben Liste, etwa ein Fehlerbehebungs-Release, das die
    /// Highlights der Vorversion weiterreicht. Dann gibt es kein zweites Fenster.
    static func gleicherInhalt(_ a: String, _ b: String) -> Bool {
        guard let alt = highlights(for: a), let neu = highlights(for: b) else { return false }
        return alt.map(\.title) == neu.map(\.title)
    }

    static func highlights(for version: String) -> [WhatsNewItem]? {
        switch version {
        case "2.6.1":
            // Das Wetter vorneweg. 2.6.0 gab es nur von Hand, fast alle kommen von 2.5.2 und sehen darunter das Übrige.
            return [kontowetter] + v260
        case "2.6.0":
            return v260
        case "2.5.2":
            // Nur zwei Neuerungen; darunter 2.5.1, das am selben Tag erschien.
            return v252 + [kontostandWidget] + v250
        case "2.5.1":
            // Das Widget vorneweg; wer von 2.4 kommt, sieht darunter, was 2.5 brachte.
            return [kontostandWidget] + v250
        case "2.5.0":
            return v250
        case "2.4.0":
            return v240
        case "2.3.0":
            return v230
        case "2.2.2":
            return v222
        case "2.2.1":
            return v221
        case "2.2.0":
            return v220
        case "2.0.9":
            return v209
        case "2.0.7":
            return v207
        case "2.0.6":
            return v206
        case "2.0.5":
            return v205
        case "2.0.3":
            return v203
        case "2.0.2":
            return v202
        case "2.0.1":
            return v201
        case "1.5.0":
            return v150
        default:
            return nil
        }
    }

    private static let kontowetter = WhatsNewItem(
        icon: "cloud.sun.fill",
        tint: .sbOrangeStrong,
        title: L10n.t("Das Kontowetter löst den Ring ab",
                      "Account weather takes over from the ring"),
        description: L10n.t(
            "Neben dem Kontostand steht jetzt das Wetter, von Sonne bis Gewitter, im Flyout und in der Umsatzliste. Es wechselt mit der Farbe des Kontostands, ein Klick öffnet die Prognose. Den Ring holst du in den Einstellungen unter \u{201E}Finanzen\u{201C} zurück.",
            "Next to your balance you now see the weather, from sun to thunderstorm, in the flyout and the transaction list. It changes with the color of the balance, and a click opens the forecast. To get the ring back, go to \u{201C}Finance\u{201D} in Settings."
        )
    )

    private static let v260: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "eurosign.circle",
            tint: .sbGreenStrong,
            title: L10n.t("Reicht mein Geld bis zum Gehalt?",
                          "Will my money last until payday?"),
            description: L10n.t(
                "Vor dem freien Betrag steht jetzt ein Zeichen: \u{201E}Reicht\u{201C}, \u{201E}Knapp\u{201C} oder \u{201E}Reicht wohl nicht\u{201C}. Gerechnet wird mit allem Festen und einem normalen Alltag, einmalige große Ausgaben stehen extra daneben. Ein Klick zeigt die Rechnung und beantwortet \u{201E}Kann ich mir das leisten?\u{201C}.",
                "A sign in front of the free amount now says \u{201C}Enough\u{201D}, \u{201C}Tight\u{201D} or \u{201C}Probably not enough\u{201D}. It counts everything fixed plus normal everyday spending, and lists large one-off expenses separately. Click it for the calculation and for \u{201C}Can I afford it?\u{201D}."
            )
        ),
        WhatsNewItem(
            icon: "chart.xyaxis.line",
            tint: .sbBlueStrong,
            title: L10n.t("Prognose und Finanzstatus",
                          "Forecast and financial health"),
            description: L10n.t(
                "In den Auswertungen zeigt die Prognose den Kontostand der nächsten 30 Tage, mit Tiefpunkt und erwarteten Zahlungen. Der Finanzstatus sagt in einem Wort, wie es steht, und nennt vier Gründe dafür. Er ersetzt den Financial Health Score, der mit jedem Gehaltseingang sprang.",
                "In Reports, the forecast shows your balance for the next 30 days, with its low point and expected payments. Financial health says in one word how things stand and gives four reasons. It replaces the Financial Health Score, which jumped with every salary."
            )
        ),
        WhatsNewItem(
            icon: "exclamationmark.magnifyingglass",
            tint: .sbOrangeStrong,
            title: L10n.t("Wo zahle ich zu viel?",
                          "Where am I paying too much?"),
            description: L10n.t(
                "In \u{201E}Abos & Verträge\u{201C} steht, was in den letzten zwölf Monaten auffiel: teurere Verträge mit den Mehrkosten im Jahr, Gebühren und Zinsen, wohl doppelt Abgebuchtes, Tage im Minus und mehrere Verträge derselben Art. Verglichen wird nur mit deinen eigenen Buchungen.",
                "\u{201C}Subscriptions & contracts\u{201D} shows what stood out over the past twelve months: contracts that went up and the extra cost per year, fees and interest, likely double charges, days overdrawn and several contracts of the same kind. It only looks at your own transactions."
            )
        ),
        WhatsNewItem(
            icon: "bell.badge",
            tint: .sbOrangeStrong,
            title: L10n.t("Die Glocke sagt, was zu tun ist",
                          "The bell says what needs doing"),
            description: L10n.t(
                "Sie meldet jetzt auch, wenn eine Zahlung zurückging, ein regelmäßiger Eingang fehlt, eine erwartete Erstattung ausbleibt oder das Geld wohl nicht bis zum Gehalt reicht. Wichtiges kommt als Mitteilung, höchstens einmal am Tag. Jeder Hinweis lässt sich stumm schalten.",
                "It now also tells you when a payment bounced, a regular income is missing, an expected refund has not arrived or your money probably won\u{2019}t last until payday. Important hints come as a notification, once a day at most. Every hint can be muted."
            )
        ),
        WhatsNewItem(
            icon: "tag",
            tint: .sbGreenStrong,
            title: L10n.t("Eine Kategorie gilt für den Händler",
                          "A category applies to the merchant"),
            description: L10n.t(
                "Änderst du bei einer Buchung die Kategorie, bekommen sie alle Buchungen dieses Händlers, auch künftige. Ohne den Haken gilt sie nur für diese eine. Ein Fragezeichen heißt: nur vermutet. \u{201E}Händler einordnen\u{201C} hinter der Glocke fragt nach den häufigsten davon.",
                "Change the category of a transaction and every transaction from that merchant follows, future ones too. Untick the box to change just this one. A question mark means it is only a guess. \u{201C}Sort merchants\u{201D} behind the bell asks about the most common ones."
            )
        ),
        WhatsNewItem(
            icon: "paperplane",
            tint: .sbGreenStrong,
            title: L10n.t("simplesend sagt, was danach bleibt",
                          "simplesend shows what is left afterwards"),
            description: L10n.t(
                "Vor dem Senden siehst du den Stand danach und eine Warnung, wenn es unter deinen Puffer oder in den Dispo geht. Aus einer Rechnung liest simplesend auch, ob sie schon bezahlt ist oder abgebucht wird. Echtzeit ist ein einfacher Schalter, \u{201E}Nur Echtzeit\u{201C} entfällt.",
                "Before sending you see the balance afterwards, with a warning if it drops below your buffer or into the overdraft. From an invoice, simplesend also reads whether it is already paid or will be debited. Instant is now a simple switch, insisting on instant is gone."
            )
        ),
        WhatsNewItem(
            icon: "rectangle.3.group",
            tint: .sbBlueStrong,
            title: L10n.t("Flyout, Liste und Einstellungen aufgeräumt",
                          "Flyout, list and settings tidied up"),
            description: L10n.t(
                "Die Farbe des Kontostands füllt das ganze Flyout, die Liste kommt ohne Trennlinien aus. In der Leiste bleiben fünf Symbole, \u{201E}Aktualisieren\u{201C} steht jetzt hinter \u{201E}Mehr\u{201C}. Die Einstellungen sind so groß wie die Auswertungen und haben eine Suche.",
                "The color of your balance fills the whole flyout, and the list no longer needs divider lines. The bar keeps five icons, and \u{201C}Refresh\u{201D} is now behind \u{201C}More\u{201D}. Settings are as large as the reports and come with a search."
            )
        ),
        WhatsNewItem(
            icon: "arrow.down.to.line",
            tint: .sbBlueStrong,
            title: L10n.t("Aufrunden zeigt glatte Beträge",
                          "Round-up shows even amounts"),
            description: L10n.t(
                "Ist es an, steht der Kontostand abgerundet da. Im Senden-Menü liegt der Rest als Übertrag aufs Sparkonto bereit, nach dem Gehalt auch das Glätten auf volle 50 €. ⌥ gedrückt halten zeigt alles exakt. Einschalten in den Einstellungen unter \u{201E}Konten\u{201C}.",
                "When it is on, your balance is shown rounded down. The send menu offers the rest as a transfer to your savings account and, after payday, evens out to a full €50. Hold ⌥ to see exact amounts. Turn it on in Settings under \u{201C}Accounts\u{201D}."
            )
        ),
        WhatsNewItem(
            icon: "wrench.and.screwdriver",
            tint: .sbOrangeStrong,
            title: L10n.t("Dieselbe Frage, dieselbe Antwort",
                          "Same question, same answer"),
            description: L10n.t(
                "Gehaltstag, Fixkosten und Monatssummen rechnen jetzt überall gleich, darum können sich Beträge etwas ändern. Vorgemerkte Kartenzahlungen der ING stehen am Tag des Kaufs. Im Dunkelmodus sind Bankzeichen einfarbig und gut lesbar. Alles Weitere steht im Changelog auf GitHub.",
                "Payday, fixed costs and monthly totals are now calculated the same way everywhere, so some amounts may shift a little. Pending ING card payments sit on the day of purchase. In dark mode, bank icons are one color and easy to read. The rest is in the changelog on GitHub."
            )
        )
    ]

    private static let v252: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "paperplane",
            tint: .sbGreenStrong,
            title: L10n.t("Überweisungen auch normal statt in Echtzeit",
                          "Send regular transfers, not only instant ones"),
            description: L10n.t(
                "Im Überweisungsdialog wählst du unter \u{201E}Ausführung\u{201C}: \u{201E}Automatisch\u{201C} versucht wie bisher Echtzeit und sonst normal, \u{201E}Nur Echtzeit\u{201C} bricht ab, wenn die Bank es nicht kann, \u{201E}Normal\u{201C} versucht Echtzeit gar nicht erst.",
                "In the transfer dialog, pick a \u{201C}Speed\u{201D}: the automatic setting tries instant first and falls back to regular, as before. You can also insist on instant, or send a regular transfer without trying instant at all."
            )
        ),
        WhatsNewItem(
            icon: "lock.shield",
            tint: .sbOrangeStrong,
            title: L10n.t("Ein falsches Passwort geht nur einmal an die Bank",
                          "A wrong password goes to your bank only once"),
            description: L10n.t(
                "Lehnt die Bank deine Zugangsdaten ab, schickt die App sie nicht von selbst noch einmal. Das schützt vor einer Sperre. Automatisch abgerufen wird das Konto erst wieder, wenn du neue Zugangsdaten hinterlegst oder selbst aktualisierst.",
                "If your bank rejects your login, the app no longer sends it again on its own. That protects you from being locked out. Automatic refresh resumes once you enter new credentials or refresh the account yourself."
            )
        )
    ]

    /// 2.5.0. Sieben Einträge, höchstens rund 300 Zeichen. Die MCP-Einzelheiten
    /// stehen nur im CHANGELOG, sie sind für Entwickler.
    private static let kontostandWidget = WhatsNewItem(
        icon: "square.grid.2x2",
        tint: .sbBlueStrong,
        title: L10n.t("Kontostand als Widget", "Balance as a widget"),
        description: L10n.t(
            "Deine Kontostände auf dem Schreibtisch oder in der Mitteilungszentrale, alle zusammen oder ein einzelnes Konto, mit Money-Mood. Einschalten unter Einstellungen, Verhalten, dann per Rechtsklick auf den Schreibtisch hinzufügen. Die Zahlen bleiben auf diesem Mac.",
            "Your balances on the desktop or in Notification Center, all together or one account, with Money Mood. Turn it on in Settings, Behavior, then add it by right-clicking the desktop. The numbers stay on this Mac."
        )
    )

    private static let v250: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "checkmark.shield",
            tint: .sbOrangeStrong,
            title: L10n.t("Neue Lastschriften melden sich",
                          "New direct debits speak up"),
            description: L10n.t(
                "Bucht jemand zum ersten Mal per Lastschrift ab, kommt eine Mitteilung, samt Frist für die Rückgabe. Ein Klick darauf öffnet die neue Liste \u{201E}Lastschriften\u{201C} mit allen, die abgebucht haben. Nach einem Datenleck meldet \u{201E}Wachsam\u{201C} sechs Monate lang jede Lastschrift.",
                "The first time someone collects a direct debit from your account, you get a notification, with the deadline to send it back. A click opens the new \u{201C}Direct debits\u{201D} list with everyone who has collected. After a data leak, \u{201C}On alert\u{201D} reports every debit for six months."
            )
        ),
        WhatsNewItem(
            icon: "sparkles",
            tint: .sbBlueStrong,
            title: L10n.t("Mit KI verbinden",
                          "Connect to AI"),
            description: L10n.t(
                "Einstellungen, Erweiterungen verbindet Claude Desktop, Claude Code und Codex mit einem Klick. Jeder Client bekommt einen eigenen Zugang, du siehst, was er lesen darf, und \u{201E}Trennen\u{201C} nimmt ihn wieder weg. Von Hand musst du nichts mehr eintragen.",
                "Settings, Extensions connects Claude Desktop, Claude Code and Codex in one click. Each client gets its own access, you see what it may read, and \u{201C}Disconnect\u{201D} takes it away again. Nothing to type in by hand any more."
            )
        ),
        WhatsNewItem(
            icon: "dock.rectangle",
            tint: .sbBlueStrong,
            title: L10n.t("Die Umsatzliste hat eine schwebende Leiste",
                          "The transaction list has a floating bar"),
            description: L10n.t(
                "Suche, Filter, Kategorien, Dashboard, Posteingang, Senden und Aktualisieren stehen jetzt in einer Leiste, die unten über der Liste schwebt. Öffnest du Suche oder Filter, wächst sie um eine Zeile nach oben. Im breiten Fenster steht sie senkrecht am rechten Rand.",
                "Search, filters, categories, dashboard, inbox, send and refresh now sit in one bar floating above the bottom of the list. Open search or filters and it grows by a row. In the wide window it stands upright at the right edge."
            )
        ),
        WhatsNewItem(
            icon: "paperplane",
            tint: .sbGreenStrong,
            title: L10n.t("simplesend sagt, worauf die Bank wartet",
                          "simplesend says what your bank is waiting for"),
            description: L10n.t(
                "Wartet die Bank auf deine Freigabe in der TAN-App, steht das jetzt da, statt nur \u{201E}Übertrage an Bank…\u{201C}. Gewartet wird so lange, wie die Bank die Freigabe offen hält. Läuft sie ab, heißt es klar \u{201E}fehlgeschlagen\u{201C}.",
                "When your bank waits for approval in its TAN app, simplesend now says so instead of just \u{201C}Sending to bank…\u{201D}. It waits as long as the bank keeps the approval open, and if it runs out, the result clearly reads \u{201C}failed\u{201D}."
            )
        ),
        WhatsNewItem(
            icon: "calendar",
            tint: .sbGreenStrong,
            title: L10n.t("Auswertungen aufgeräumt",
                          "Reports tidied up"),
            description: L10n.t(
                "Die Reiter brechen nicht mehr um, jede Auswertung hat eine Fußleiste. Im Kalender steht die Tageszahl oben links, die Händlerlogos haben daneben Platz und ragen nicht mehr in die nächste Zeile.",
                "Tabs no longer wrap, every report ends in a footer. In the calendar the day number sits top left, with room beside it for merchant logos, which no longer spill into the next row."
            )
        ),
        WhatsNewItem(
            icon: "arrow.turn.down.right",
            tint: .sbBlueStrong,
            title: L10n.t("Kleine Wege, klarer",
                          "Shorter paths, clearer words"),
            description: L10n.t(
                "Im Flyout führt \u{201E}Umsätze\u{201C} direkt zur Liste. Die Balancebar sagt \u{201E}Bis 15.12. offen · 400 €\u{201C} statt eines Betrags, der wie ein Kontostand aussah. Eine Kante in der Seitenleiste zeigt, zu welchem Konto die Liste gehört. Die Geldgesundheit rechnet mit \u{201E}1 Monat\u{201C}, \u{201E}3 Monate\u{201C} und \u{201E}Seit Jahresbeginn\u{201C}.",
                "In the flyout, \u{201C}Transactions\u{201D} takes you straight to the list. The balance bar says \u{201C}Due by 15 Dec · €400\u{201D} instead of an amount that looked like a balance. An edge in the sidebar shows which account the list belongs to. Money health uses \u{201C}1 month\u{201D}, \u{201C}3 months\u{201D} and \u{201C}Year to date\u{201D}."
            )
        ),
        WhatsNewItem(
            icon: "wrench.and.screwdriver",
            tint: .sbOrangeStrong,
            title: L10n.t("Behoben",
                          "Fixed"),
            description: L10n.t(
                "Bei mehreren Konten derselben Bank konnte die App beim Öffnen einfrieren. Eine Buchung, deren Text die Bank später änderte, stand doppelt da. Kreditraten mit \u{201E}Rückzahlung\u{201C} im Text fehlten in den Fixkosten, und Unterhalt zählt jetzt als Verbindlichkeit statt als Abo.",
                "With several accounts at the same bank, the app could freeze on opening. A transaction whose text the bank changed later showed up twice. Loan payments with \u{201C}Rückzahlung\u{201D} in their text were missing from fixed costs, and maintenance payments now count as a liability instead of a subscription."
            )
        ),
    ]

    /// 2.4.0. Sieben Einträge, kurz wie seit 2.3.0. Bank-Themen stehen als
    /// Fehlerbehebung bei der Bank, nicht als Geschichte eines Nutzers.
    private static let v240: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "rectangle.split.3x1",
            tint: .sbBlueStrong,
            title: L10n.t("Die Balancebar zeigt mehr",
                          "The balance bar shows more"),
            description: L10n.t(
                "Ein Klick auf die Leiste neben dem Kontostand wechselt zwischen drei Ansichten: Gehalt und Kalender wie bisher, Einnahmen gegen Ausgaben je Monat und die offenen Abbuchungen bis zum nächsten Geldeingang. Ein Klick auf den Kontostand selbst löst weiter den Ripple aus.",
                "A click on the bar next to your balance switches between three views: salary and calendar as before, income against spending per month, and the open debits until the next money comes in. A click on the balance itself still triggers the ripple."
            )
        ),
        WhatsNewItem(
            icon: "folder",
            tint: .sbBlueStrong,
            title: L10n.t("Konten in Gruppen",
                          "Accounts in groups"),
            description: L10n.t(
                "In der Seitenleiste lassen sich Konten gruppieren, etwa privat und geschäftlich: Rechtsklick auf ein Konto, \u{201E}Neue Gruppe mit diesem Konto\u{201C}. Gruppen klappen auf und zu und zeigen ihre Summe. Die Reihenfolge der Konten änderst du per Drag & Drop.",
                "Group accounts in the sidebar, say private and business: right-click an account, \u{201C}New group with this account\u{201D}. Groups fold open and shut and show their total. Reorder accounts by drag and drop."
            )
        ),
        WhatsNewItem(
            icon: "repeat",
            tint: .sbGreenStrong,
            title: L10n.t("Abos & Verträge erkennen genauer",
                          "Subscriptions and contracts, recognised more precisely"),
            description: L10n.t(
                "Zwei Verträge beim selben Anbieter stehen jetzt getrennt, gekündigte Abos verschwinden aus der Liste. Versicherungen landen unter \u{201E}Verträge\u{201C}, Kreditraten unter \u{201E}Verbindlichkeiten\u{201C}. Überträge auf eigene Konten stehen unter \u{201E}Sparen\u{201C} und zählen nicht als Ausgabe.",
                "Two contracts with the same provider now stand apart, and cancelled subscriptions leave the list. Insurance goes under \u{201C}Contracts\u{201D}, loan payments under \u{201C}Liabilities\u{201D}. Transfers to your own accounts sit under \u{201C}Savings\u{201D} and do not count as spending."
            )
        ),
        WhatsNewItem(
            icon: "text.magnifyingglass",
            tint: .sbGreenStrong,
            title: L10n.t("Lesbare Händlernamen",
                          "Readable merchant names"),
            description: L10n.t(
                "\u{201E}01234 McDonalds//Musterstadt/DE\u{201C} heißt jetzt einfach McDonalds. Hinter Stripe steht der eigentliche Laden, und Überträge auf eigene Konten tragen den Namen des Kontos statt \u{201E}Unbekannt\u{201C}. Woher ein Name kommt, zeigt der Rohdatensatz in den Buchungsdetails.",
                "\u{201C}01234 McDonalds//Musterstadt/DE\u{201D} is now simply McDonalds. Behind Stripe you see the actual shop, and transfers to your own accounts carry the account's name instead of \u{201C}Unknown\u{201D}. Where a name comes from is shown by the raw record in the transaction details."
            )
        ),
        WhatsNewItem(
            icon: "tag",
            tint: .sbOrangeStrong,
            title: L10n.t("Kategorie einmal ändern, immer richtig",
                          "Change a category once, right every time"),
            description: L10n.t(
                "Wer in den Buchungsdetails die Kategorie ändert, kann die Wahl direkt als Regel für alle Buchungen dieses Händlers übernehmen oder den Standard wiederherstellen. Doppelte Regeln entstehen dabei nicht mehr.",
                "Change the category in the transaction details and you can turn your choice into a rule for every transaction from this merchant, or restore the default. Duplicate rules no longer pile up."
            )
        ),
        WhatsNewItem(
            icon: "tablecells",
            tint: .sbOrangeStrong,
            title: L10n.t("Ältere Umsätze aus der CSV-Datei der Bank",
                          "Older transactions from your bank's CSV file"),
            description: L10n.t(
                "Über die Schnittstelle liefern die meisten Banken nur rund 90 Tage. Ältere Umsätze holst du jetzt aus dem CSV-Export deiner Bank: Einstellungen, Konto, \u{201E}Umsätze importieren\u{201C}.",
                "Over their interface most banks only hand out about 90 days. Older transactions now come from your bank's CSV export: Settings, account, \u{201C}Import transactions\u{201D}."
            )
        ),
        WhatsNewItem(
            icon: "building.columns",
            tint: .sbBlueStrong,
            title: L10n.t("Banco Sabadell verbindet sich",
                          "Banco Sabadell connects"),
            description: L10n.t(
                "Bei Banken, die nach der Anmeldung eine zweite Seite für die Zustimmung öffnen, blieb die Einrichtung hängen, etwa bei Banco Sabadell. Die zweite Seite ging nie auf. Das ist behoben.",
                "With banks that open a second page for consent after you log in, such as Banco Sabadell, setup got stuck: the second page never opened. That is fixed."
            )
        ),
    ]

    /// 2.2.2. Eine Karte, ein Fehler — aber einer, der jeden traf, der Historie
    /// importiert hat, und zwar unsichtbar: Es gab keine Fehlermeldung, nur keine
    /// Umsätze. Wer deshalb glaubt, sein Import sei schiefgegangen, soll hier lesen,
    /// dass er es nicht war und was jetzt zu tun ist.
    /// 2.3.0. Kurze Texte, höchstens 300 Zeichen: Das Fenster wird gelesen, wenn es
    /// aufgeht, und nicht studiert. Die älteren Einträge unten sind länger, sie stammen
    /// aus der Zeit davor. `WhatsNewInhaltTests` hält die Grenze fest.
    ///
    /// Auswahlregel wie immer: nur, was jemand auch merkt. Die Länderflagge aus dem
    /// echten Feld, die SDK-Zeile im Fehlerreport und die Version des CLI stehen
    /// deshalb nicht hier.
    private static let v230: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "sidebar.left",
            tint: .sbBlueStrong,
            title: L10n.t("Eine Seitenleiste im großen Fenster",
                          "A sidebar in the large window"),
            description: L10n.t(
                "Das große Fenster hat links eine Leiste: Konten mit Saldo, Kategorien als Filter, Auswertungen und Geld senden. Auf geht sie mit ⌘⌥S oder dem Knopf neben der Ampel. Ist sie offen, erscheint eine Auswertung rechts daneben statt in einem zweiten Fenster. Der schmale Schnellblick bleibt, wie er war.",
                "The large window has a sidebar: accounts with balance, categories as a filter, reports and sending money. Open it with ⌘⌥S or the button next to the traffic lights. With it open, a report appears beside it instead of in a second window. The narrow quick look stays as it was."
            )
        ),
        WhatsNewItem(
            icon: "arrow.up.left.and.arrow.down.right",
            tint: .sbBlueStrong,
            title: L10n.t("Das große Fenster lässt sich ziehen",
                          "The large window can be resized"),
            description: L10n.t(
                "Das große Fenster lässt sich breiter und höher ziehen, mit und ohne Seitenleiste, nur nicht unter die Vorgabe. Die gezogene Größe übersteht jetzt auch den Neustart; bisher kam nur die Position zurück.",
                "The large window can be dragged wider and taller, with or without the sidebar, just not below its default size. The size you set now survives a restart; until now only the position came back."
            )
        ),
        WhatsNewItem(
            icon: "theatermasks",
            tint: .sbGreenStrong,
            title: L10n.t("Die Demo hält dich nicht mehr fest",
                          "The demo no longer holds on to you"),
            description: L10n.t(
                "Eine echte Bank einzurichten beendete den Demo-Modus nicht, nach dem Neustart war das eigene Konto wieder weg. Jede Einrichtung verlässt die Demo jetzt von selbst, und solange eine läuft, steht „🎭 Demo\u{201C} in der Kontostand-Karte und über der Umsatzliste.",
                "Setting up a real bank did not end demo mode, and after a restart your own account was gone again. Every setup now leaves the demo by itself, and while one is running, “🎭 Demo” sits in the balance card and above the transaction list."
            )
        ),
        WhatsNewItem(
            icon: "hand.draw",
            tint: .sbGreenStrong,
            title: L10n.t("Die Karte auf dem Schreibtisch lässt sich wieder verschieben",
                          "The card on your desktop can be moved again"),
            description: L10n.t(
                "Einmal abgelegt, klebte die Kontostand-Karte auf dem Schreibtisch fest. Jetzt lässt sie sich jederzeit anfassen und verschieben. Ein Klick bleibt ein Klick, und wer auf einem Knopf zieht, bewegt den Knopf und nicht das Fenster.",
                "Once dropped, the balance card on your desktop was stuck. You can now pick it up and move it any time. A click stays a click, and dragging on a button moves the button, not the window."
            )
        ),
    ]

    private static let v222: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "calendar.badge.clock",
            tint: .sbBlueStrong,
            title: L10n.t("Importierte Historie ist jetzt auch zu sehen",
                          "Imported history is now actually visible"),
            description: L10n.t(
                "Wer Umsätze aus MoneyMoney, einer OFX- oder einer CAMT.053-Datei übernommen hat, bekam die richtige Zahl gemeldet – und sah danach trotzdem nur die letzten Wochen. Die Buchungen waren vollständig da; die Liste fragt die Datenbank aber nur so weit zurück, wie ihr Zeitraum reicht, und der blieb beim Import unverändert. Nichts ist dabei verloren gegangen. **Den Import einfach noch einmal starten**: Er bringt nichts Neues herein, zieht den Zeitraum aber auf den Verlauf, der schon liegt – danach steht alles in der Liste, im Export und in der Kategorisierung. Der Abrufzeitraum der Bank bleibt davon unberührt.",
                "If you imported transactions from MoneyMoney, an OFX or a CAMT.053 file, you were told the right number – and then still only saw the last few weeks. The entries were all there; the list only queries the database as far back as its own range reaches, and importing never widened it. Nothing was lost. **Just run the import again**: it brings in nothing new, but widens the range to the history already stored – after that everything shows up in the list, the export and in categorisation. How far back the bank itself is queried is unaffected."
            )
        ),
    ]

    /// 2.2.0. Trägt auch den Inhalt der übersprungenen 2.1.0 — die ist nie
    /// erschienen, also hat sie niemand gesehen, und ein `case "2.1.0"` hätte für
    /// immer ins Leere gezeigt: Kein „Was ist neu"-Fenster, und mit ihm auch nicht
    /// die Newsletter-Anmeldung in dessen Fuß. Nichts wäre fehlgeschlagen, es wäre
    /// nur nichts passiert.
    ///
    /// Dieselbe Auswahlregel wie immer — nur, was jemand auch merkt. Der Kontoname
    /// auf der Kachel und der benannte Schritt in der Einrichtung stehen deshalb
    /// nicht hier: Beides fällt erst auf, wenn man es daneben legt.
    private static let v221: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "square.and.arrow.down",
            tint: .sbBlueStrong,
            title: L10n.t("MoneyMoney-Umstieg auch nachtr\u{00E4}glich",
                          "Switch from MoneyMoney later, too"),
            description: L10n.t(
                "Der Umstieg aus MoneyMoney war bisher Teil der Ersteinrichtung \u{2014} wer simplebanking schon benutzte und seinen Verlauf erst sp\u{00E4}ter mitnehmen wollte, h\u{00E4}tte alles l\u{00F6}schen und neu anlegen m\u{00FC}ssen. Jetzt steht er in **Einstellungen \u{2192} Konten**: ein Blatt f\u{00FC}r alle Konten, weil eine MoneyMoney-Datenbank mit *einem* Kennwort ge\u{00F6}ffnet wird. \u{00DC}bernommen wird nur, was \u{00E4}lter ist als die \u{00E4}lteste Buchung, die das Konto schon hat \u{2014} die vorhandenen Ums\u{00E4}tze bleiben unber\u{00FC}hrt. Konten, die hier nicht verbunden sind, werden mit Grund abgesagt, statt stillschweigend zu fehlen. Das Kennwort wird wie bisher nur zum Entschl\u{00FC}sseln gebraucht und nicht gespeichert.",
                "Importing from MoneyMoney used to be part of first-time setup only \u{2014} if you already used simplebanking and wanted your history later, you would have had to delete everything and start over. It now lives in **Settings \u{2192} Accounts**: one sheet for all accounts, because a MoneyMoney database opens with *one* password. Only entries older than the account's oldest existing booking are imported \u{2014} what is already there stays untouched. Accounts not connected here are declined with a reason instead of quietly missing. The password is still only used to decrypt and is never stored."
            )
        ),
        WhatsNewItem(
            icon: "hourglass",
            tint: .sbBlueStrong,
            title: L10n.t("„Verfügbar“ unter dem Kontostand",
                          "“Available” below your balance"),
            description: L10n.t(
                "Manche Banken – die ING etwa – geben über ihre Schnittstelle nur den **gebuchten** Saldo heraus, zeigen in ihrer eigenen App aber den Stand abzüglich schon vorgemerkter Abbuchungen. Dann stehen zwei Zahlen nebeneinander, und keine ist falsch. simplebanking rechnet die zweite jetzt selbst und zeigt sie als weitere Position im Untertitel unter dem Saldo – im Flyout wie in der Umsatzliste, über dasselbe Symbol wie Fixkosten und Bankgebühren. Sie erscheint nur, wenn etwas vorgemerkt ist. Vorgemerkte **Eingänge** zählen bewusst nicht: Ein erwarteter Betrag ist nicht zugesagt. Die große Zahl bleibt, was die Bank sagt.",
                "Some banks – ING among them – only hand out the **booked** balance over their interface, while their own app shows the balance minus payments that are already pending. Two numbers side by side, and neither is wrong. simplebanking now works out the second one itself and shows it as another position in the subtitle below your balance – in the flyout and in the transaction list, behind the same icon as recurring costs and bank fees. It only appears when something is pending. Pending **incoming** amounts deliberately do not count: money that is expected is not money that is promised. The big number stays what the bank says."
            )
        ),
    ]

    private static let v220: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "square.and.arrow.down",
            tint: .sbBlueStrong,
            title: L10n.t("Umstieg von MoneyMoney \u{2014} in einem Zug",
                          "Switching from MoneyMoney \u{2014} in one go"),
            description: L10n.t(
                "Wer von MoneyMoney kommt, musste bisher mit einem leeren Verlauf anfangen: Die Bank liefert \u{00FC}ber Open Banking nur die letzten 90 Tage, alles davor lag in MoneyMoney und blieb dort. Die Einrichtung bietet den Umstieg jetzt selbst an, wenn sie eine MoneyMoney-Datenbank findet \u{2014} **Konten, der ganze Umsatzverlauf und die erste Ebene deiner Kategorien**, und zwar nur f\u{00FC}r die Konten, die \u{00FC}ber Open Banking \u{00FC}berhaupt erreichbar sind; Depots und Offline-Konten sagt sie ausdr\u{00FC}cklich ab, mit Grund. Deine eigenen Kategorien werden angelegt, nicht auf unsere vierzehn gebogen, und die Kontonamen aus MoneyMoney werden die Kurznamen. Dein MoneyMoney-Kennwort braucht sie zum Entschl\u{00FC}sseln und **speichert es nicht**; gelesen wird nur, nie zur\u{00FC}ckgeschrieben. Importiert wird allein, was \u{00E4}lter ist als der Zeitraum der Bank \u{2014} nichts liegt doppelt.",
                "Switching from MoneyMoney used to mean starting with an empty history: over Open Banking your bank only hands out the last 90 days, and everything before that stayed in MoneyMoney. Setup now offers the switch itself when it finds a MoneyMoney database \u{2014} **accounts, your whole transaction history and the first level of your categories** \u{2014} and only for the accounts that Open Banking can actually reach; portfolios and offline accounts are declined explicitly, with a reason. Your own categories are created rather than squeezed into our fourteen, and your MoneyMoney account names become the nicknames. Your MoneyMoney password is needed to decrypt and is **never stored**; the database is only read, never written back. Only what predates your bank's window is imported \u{2014} nothing lands twice."
            )
        ),
        WhatsNewItem(
            icon: "arrow.down.circle",
            tint: .sbBlueStrong,
            title: L10n.t("Die App sagt selbst, wenn eine neue Fassung da ist",
                          "The app now tells you when a new version is out"),
            description: L10n.t(
                "Bisher prüfte simplebanking nur auf Zuruf \u{2014} Men\u{00FC} \u{2192} \u{201E}Nach Updates suchen\u{2026}\u{201C}. Wer nie nachsah, erfuhr nie von einer Aktualisierung. Liegt jetzt eine neue Fassung bereit, steht rechts neben dem Saldo ein \u{21BB}, und im Flyout erscheint \u{00FC}ber der Karte ein Band mit der Fassungsnummer. **Kein Fenster springt auf**, nichts wird im Hintergrund installiert \u{2014} der Hinweis wartet, bis du hinsiehst. Hat das Konto etwas zu melden, hat das Vorrang: Geld geht vor Software.",
                "Until now simplebanking only checked when asked \u{2014} Menu \u{2192} \u{201C}Check for Updates\u{2026}\u{201D}. Anyone who never looked never heard about an update. When a new version is ready you now get a \u{21BB} next to your balance and a band above the card in the flyout naming the version. **No window pops up**, nothing installs in the background \u{2014} the hint waits until you look. If your account has news, that comes first: money before software."
            )
        ),
        WhatsNewItem(
            icon: "accessibility",
            tint: .sbBlueStrong,
            title: L10n.t("Mit VoiceOver bedienbar",
                          "Usable with VoiceOver"),
            description: L10n.t(
                "Das Men\u{00FC}leisten-Symbol war mit VoiceOver erreichbar, aber nicht bedienbar \u{2014} VO+Leertaste bewirkte nichts, es ging weder Men\u{00FC} noch Fenster auf. *Gemeldet von einem blinden Nutzer, der macOS nur \u{00FC}ber Tastatur und VoiceOver bedient.* Jetzt \u{00F6}ffnet ein Druck ohne Maus das Men\u{00FC}leisten-Men\u{00FC}, und das erreicht neu auch Kontostand, Ums\u{00E4}tze und das Ein- und Ausblenden des Saldos \u{2014} letzteres ging bisher **nur** mit der Maus. Das Symbol sagt \u{201E}simplebanking, Kontostand \u{2026}\u{201C} statt einer nackten Zahl, ein ausgeblendeter Saldo wird **nie** vorgelesen, und rund 50 Symbolkn\u{00F6}pfe, die Kontokacheln und die Wischaktionen in der Umsatzliste tragen jetzt Namen, Zustand und Tastaturweg.",
                "The menu bar item was reachable with VoiceOver but not operable \u{2014} VO+Space did nothing, no menu and no window opened. *Reported by a blind user who drives macOS entirely by keyboard and VoiceOver.* A press without a mouse now opens the menu bar menu, and that menu newly reaches your balance, your transactions and hiding or showing the balance \u{2014} the last of which previously needed the **mouse**. The item announces \u{201C}simplebanking, balance \u{2026}\u{201D} instead of a bare number, a hidden balance is **never** spoken, and some 50 icon buttons, the account tiles and the swipe actions in the transaction list now carry names, state and a keyboard route."
            )
        ),
        WhatsNewItem(
            icon: "calendar.badge.clock",
            tint: .sbBlueStrong,
            title: L10n.t("Dauerauftr\u{00E4}ge kommen von der Bank",
                          "Standing orders now come from your bank"),
            description: L10n.t(
                "\u{201E}Abos & Vertr\u{00E4}ge\u{201C} erkannte Wiederkehr allein an der Vergangenheit und brauchte daf\u{00FC}r mindestens zwei Buchungen \u{2014} ein Dauerauftrag, der erst n\u{00E4}chsten Monat das erste Mal l\u{00E4}uft, war unsichtbar, und bei den \u{00FC}brigen war der Betrag ein Mittelwert. Der Knopf \u{201E}Dauerauftr\u{00E4}ge\u{201C} fragt sie jetzt direkt beim Institut ab, mit vereinbartem Betrag, Takt und **n\u{00E4}chstem** Termin. Der Abruf l\u{00E4}uft nur auf Klick, weil er je nach Bank eine Freigabe kosten kann.",
                "\u{201C}Subscriptions & contracts\u{201D} spotted recurrence only from the past and needed at least two bookings for it \u{2014} a standing order first due next month was invisible, and for the rest the amount was an average. The \u{201C}Standing orders\u{201D} button now asks your bank directly, with the agreed amount, interval and **next** date. It runs on click only, because depending on the bank it can cost an approval."
            )
        ),
        WhatsNewItem(
            icon: "rectangle.and.hand.point.up.left",
            tint: .sbGreenStrong,
            title: L10n.t("Mehr als sieben Konten sind wieder erreichbar",
                          "More than seven accounts are reachable again"),
            description: L10n.t(
                "Ab acht Konten passte die Reihe der Kontosymbole nicht mehr ins Flyout \u{2014} und sie wurde an **beiden** Enden abgeschnitten, unter Umst\u{00E4}nden samt dem gerade aktiven Konto. *Gemeldet von einem Nutzer mit zehn Konten.* Die Reihe l\u{00E4}sst sich jetzt quer scrollen, blendet ihre R\u{00E4}nder aus, wenn etwas \u{00FC}berl\u{00E4}uft, und holt das aktive Konto von selbst in den Blick. Weil nicht jede Maus quer scrollen kann, gibt es den Kontowechsel zus\u{00E4}tzlich im Men\u{00FC} der Men\u{00FC}leiste unter \u{201E}Konto\u{201C} \u{2014} mit Haken am aktiven und \u{201E}Alle Konten\u{201C}.",
                "From eight accounts on, the row of account symbols no longer fitted the flyout \u{2014} and it was cut off at **both** ends, sometimes including the account you were looking at. *Reported by a user with ten accounts.* The row now scrolls sideways, fades its edges when something overflows, and brings the active account into view by itself. Because not every mouse can scroll sideways, switching accounts is also in the menu bar menu under \u{201C}Account\u{201D} \u{2014} with a checkmark on the active one and \u{201C}All accounts\u{201D}."
            )
        ),
        WhatsNewItem(
            icon: "lock.rotation",
            tint: .sbGreenStrong,
            title: L10n.t("Eine abgebrochene Freigabe l\u{00E4}sst sich neu ansto\u{00DF}en",
                          "An interrupted approval can be restarted"),
            description: L10n.t(
                "Wer das Freigabe-Fenster seiner Bank versehentlich schloss, kam bis zum Programmneustart nicht mehr an sein Konto: \u{201E}Aktualisieren\u{201C}, das \u{21BB} und das Herunterziehen der Liste taten nichts, \u{00FC}ber der Umsatzliste stand nur \u{201E}Die Bank wartet noch auf deine Freigabe\u{201C}. Jetzt gibt es **\u{201E}Freigabe neu ansto\u{00DF}en\u{201C}** \u{2014} \u{00FC}ber der Umsatzliste und im Men\u{00FC} der Men\u{00FC}leiste, dort auch bei geschlossener Liste. Ein Klick beendet das Warten und \u{00F6}ffnet eine neue Freigabe; deine Bankverbindung bleibt bestehen, es kostet keinen QR-Scan. Wer das Fenster schlie\u{00DF}t und in der Banking-App best\u{00E4}tigt, bekommt seine Daten wie bisher von selbst.",
                "If you accidentally closed your bank's approval window, your account was unreachable until you quit the app: \u{201C}Refresh\u{201D}, the \u{21BB} and pull-to-refresh did nothing, and the transaction list only said the bank was still waiting for your approval. Now there is **\u{201C}Restart approval\u{201D}** \u{2014} above the transaction list and in the menu bar menu, the latter even when the list is closed. One click ends the wait and opens a fresh approval; your bank connection stays, and it costs no QR scan. Close the window and confirm in your banking app instead, and your data still arrives on its own."
            )
        ),
        WhatsNewItem(
            icon: "wrench.and.screwdriver",
            tint: .sbGreenStrong,
            title: L10n.t("\u{201E}Failed to resume installing update\u{201C} r\u{00E4}umt sich selbst weg",
                          "\u{201C}Failed to resume installing update\u{201D} now clears itself"),
            description: L10n.t(
                "Bleibt von einer fr\u{00FC}heren Aktualisierung ein Fortschritts-Agent zur\u{00FC}ck, meldet er \u{201E}es l\u{00E4}uft bereits eine Installation\u{201C}, kann aber keine Daten dazu liefern \u{2014} und jeder weitere Versuch endet an derselben Stelle. *Gemeldet von einem Nutzer mit 2.0.7; an Signatur und Appcast lag es nachweislich nicht.* Die App erkennt diesen einen Abbruch jetzt selbst, r\u{00E4}umt den Rest weg und pr\u{00FC}ft einmal neu. Andere Abbr\u{00FC}che bleiben unangetastet \u{2014} eine abgelehnte Signatur heilt kein Aufr\u{00E4}umen.",
                "If a progress agent from an earlier update stays behind, it reports \u{201C}an installation is already running\u{201D} but can no longer supply any data for it \u{2014} and every further attempt ends in the same place. *Reported by a user on 2.0.7; it demonstrably was not the signature or the appcast.* The app now recognises this one failure, clears the leftovers and checks once more. Other failures are left alone \u{2014} no amount of cleanup fixes a rejected signature."
            )
        ),
        WhatsNewItem(
            icon: "tag",
            tint: .sbBlueStrong,
            title: L10n.t("Eigene Kategorien",
                          "Your own categories"),
            description: L10n.t(
                "Die 14 Kategorien waren fest \u{2014} nicht umbenennbar, nichts hinzuzuf\u{00FC}gen. *Gemeldet von einem Tester, der von MoneyMoney kommt und dort einen eigenen Kategoriebaum pflegt.* Unter Einstellungen \u{2192} Finanzen \u{2192} **Kategorien** legst Du jetzt eigene an, mit Namen und Symbol, und benennst die eingebauten um. Sie stehen \u{00FC}berall, wo die eingebauten stehen: im Auswahlmen\u{00FC} einer Buchung, in den Regeln, in der Suche, im Monatsbericht, bei `sb` \u{2014} und die KI-Zuordnung kennt sie auch. Bestehende Zuordnungen bleiben erhalten, Umbenennen eingeschlossen.",
                "The 14 categories were fixed \u{2014} no renaming, nothing to add. *Reported by a tester coming from MoneyMoney, where he keeps his own category tree.* Settings \u{2192} Finance \u{2192} **Categories** now lets you add your own, with a name and a symbol, and rename the built-in ones. They appear everywhere the built-in ones do: in a transaction's menu, in your rules, in search, in the monthly report, in `sb` \u{2014} and the AI assignment knows them too. Existing assignments are preserved, renaming included."
            )
        ),
        WhatsNewItem(
            icon: "capsule.fill",
            tint: .sbBlueStrong,
            title: L10n.t("Die Kategorie steht jetzt in der Zeile \u{2014} farbig",
                          "Your category now sits in the row \u{2014} in colour"),
            description: L10n.t(
                "Jede Buchung wird kategorisiert, nur bekam das kaum jemand zu sehen: Die Anzeige war ab Werk **aus**, und eingeschaltet stand sie als graues Etikett unter dem H\u{00E4}ndlernamen. Jetzt ist sie an, und im breiten Fenster steht die Kategorie farbig get\u{00F6}nt direkt neben dem H\u{00E4}ndler \u{2014} zu erkennen, ohne sie zu lesen. Gek\u{00FC}rzt wird der Verwendungszweck, nie die Kapsel; im schmalen Flyout bleibt sie unter dem Namen. Die Palette kennt **kein Gr\u{00FC}n, kein Orange und kein Rot**: Die drei geh\u{00F6}ren deinem Saldo und den Betr\u{00E4}gen, und eine Kapsel in Saldo-Farbe l\u{00E4}se sich als Warnung. Unter Einstellungen \u{2192} Finanzen \u{2192} Kategorien w\u{00E4}hlst du die Farbe je Kategorie selbst, auch f\u{00FC}r die eingebauten. Das Tag-Symbol \u{00FC}ber der Liste schaltet das Ganze wie bisher ab.",
                "Every transaction gets a category, but hardly anyone ever saw one: the display was **off** by default, and switched on it sat below the merchant as a grey label. It is on now, and in the wide window your category sits right next to the merchant in colour \u{2014} recognisable without reading it. The remittance text is what gets truncated, never the capsule; in the narrow flyout it stays below the name. The palette has **no green, no orange and no red**: those three belong to your balance and your amounts, and a capsule in a balance colour would read as a warning. Settings \u{2192} Finance \u{2192} Categories lets you pick the colour per category, the built-in ones included. The tag icon above the list still switches it all off."
            )
        ),
        WhatsNewItem(
            icon: "sidebar.squares.right",
            tint: .sbGreenStrong,
            title: L10n.t("Die Details einer Buchung blieben nicht offen",
                          "A transaction's details would not stay open"),
            description: L10n.t(
                "Ein Klick auf eine Buchung \u{00F6}ffnete die Details \u{2014} und schloss sie im selben Moment wieder. *Gemeldet am 11.11.2026.* Dahinter steckte mehr als ein zuckendes Fenster: Schon das \u{00D6}ffnen schrieb die angezeigte Kategorie als **von Hand gesetzt** in die Datenbank, und die neu aufgebaute Liste riss das Fenster mit. Eine so gesetzte Kategorie ist von einer wirklich gew\u{00E4}hlten nicht mehr zu unterscheiden und folgt keiner Regel mehr. Jetzt wird nur geschrieben, was Du selbst \u{00E4}nderst. Und weil im selben Atemzug gefragt wurde, wo man eigene Kategorien anlegt: Neben \u{201E}Kategorie\u{201C} steht jetzt ein **+**, das genau dorthin f\u{00FC}hrt.",
                "Clicking a transaction opened its details \u{2014} and closed them again in the same instant. *Reported on 11 November 2026.* There was more to it than a flickering window: merely opening it wrote the displayed category into the database as **manually set**, and rebuilding the list tore the window down with it. A category set that way is indistinguishable from one you really chose and no longer follows any rule. Now only what you change yourself is written. And since the same report asked where custom categories are created: next to \u{201C}Category\u{201D} there is now a **+** that leads exactly there."
            )
        ),
        WhatsNewItem(
            icon: "lock.square",
            tint: .sbGreenStrong,
            title: L10n.t("Das TAN-Verfahren l\u{00E4}sst sich festlegen",
                          "You can now pin your TAN method"),
            description: L10n.t(
                "Fragt die Bank, welches Verfahren sie nehmen soll, hat die App diese R\u{00FC}ckfrage immer selbst beantwortet \u{2014} App-Freigabe zuerst, sonst der erste Eintrag. Wer pushTAN registriert hat, aber am Schreibtisch sitzt und chipTAN benutzen will, bekam trotzdem pushTAN, jedes Mal. Unter Einstellungen \u{2192} Konten steht jetzt **TAN-Verfahren**, mit dem, was Deine Bank zuletzt angeboten hat. \u{201E}Automatisch\u{201C} bleibt die Vorgabe \u{2014} wer nichts einstellt, merkt keinen Unterschied. Die Verfahren erscheinen erst, nachdem die Bank einmal danach gefragt hat; vorher kennt die App sie nicht.",
                "When your bank asks which method to use, the app always answered for you \u{2014} app approval first, otherwise the first entry on the list. Anyone with pushTAN registered who was sitting at their desk and wanted chipTAN got pushTAN anyway, every time. Settings \u{2192} Accounts now has **TAN method**, listing what your bank last offered. \u{201C}Automatic\u{201D} stays the default \u{2014} change nothing and nothing changes. The methods only appear once your bank has asked for one; before that the app does not know them."
            )
        )
    ]

    /// 2.0.9. Zehn Punkte, weil 2.0.8 hier mit eingefaltet ist und die Runde lang wurde.
    /// Die Auswahlregel bleibt dieselbe: nur, was jemand auch merkt — eine Überweisung, die
    /// zwei Tage brauchte, ein Kontostand hinter dem der Banking-App, eine Freigabe, zu der
    /// kein Weg mehr führte, eine Buchung, die zweimal dasteht, eine Summe, die um die Hälfte
    /// zu hoch war. Der Rest der Runde ist Innenarbeit und steht im Änderungsprotokoll.
    private static let v209: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "hand.raised",
            tint: .sbBlueStrong,
            title: L10n.t("Keine Bankseite mehr ohne dein Zutun",
                          "No bank page opens without you"),
            description: L10n.t(
                "Ist die Zustimmung einer Bank abgelaufen, sprang bisher ungefragt deren Anmeldeseite auf – beim turnusmäßigen Abruf, beim Programmstart, beim Entsperren. Das ist vorbei: Eine Bankseite geht nur auf, wenn du unmittelbar davor etwas angeklickt hast. Im Hintergrund bleibt der Abruf stehen, du bekommst eine Mitteilung mit dem Namen der Bank, und Saldo und Umsätze bleiben sichtbar. \u{201E}Aktualisieren\u{201C} nimmt den Faden wieder auf.",
                "When a bank's consent had expired, its login page used to open unasked – on the scheduled fetch, at startup, on unlock. No longer: a bank page opens only if you clicked something right before. In the background the fetch simply stops, you get a notification naming the bank, and your balance and transactions stay visible. \u{201C}Refresh\u{201D} picks it up again."
            )
        ),
        WhatsNewItem(
            icon: "bolt.horizontal",
            tint: .sbBlueStrong,
            title: L10n.t("\u{00DC}berweisungen gehen wieder in Echtzeit",
                          "Transfers go out in real time again"),
            description: L10n.t(
                "Jede \u{00DC}berweisung wurde als gew\u{00F6}hnliche SEPA-\u{00DC}berweisung verschickt \u{2014} ein bis zwei Tage \u{2014}, auch bei Banken, die Echtzeit beherrschen; im Aufruf stand das langsame Produkt fest verdrahtet. Jetzt wird Echtzeit versucht und still auf die gew\u{00F6}hnliche \u{00DC}berweisung zur\u{00FC}ckgefallen, wo die Bank sie nicht kann. Wer Echtzeit ausdr\u{00FC}cklich anfordert, bekommt wie bisher eine klare Absage statt einer langsamen Zahlung.",
                "Every transfer went out as an ordinary SEPA transfer \u{2014} one to two days \u{2014} even at banks that do real time; the slow product was hard-wired into the call. Real time is now attempted, falling back silently to the ordinary transfer where the bank cannot do it. Ask for real time explicitly and you still get a clear refusal rather than a slow payment."
            )
        ),
        WhatsNewItem(
            icon: "clock.badge.exclamationmark",
            tint: .sbBlueStrong,
            title: L10n.t("Der Kontostand hing hinter der Banking-App zur\u{00FC}ck",
                          "The balance lagged behind your banking app"),
            description: L10n.t(
                "Liefert eine Bank mehrere Salden, nahm simplebanking den ersten gebuchten \u{2014} bei der Postbank den Tagesabschluss von gestern, w\u{00E4}hrend daneben ein aktuellerer Stand lag. Jetzt entscheidet das Datum: der j\u{00FC}ngste Saldo, der nicht in der Zukunft liegt und keine Dispo-Linie enth\u{00E4}lt. Die Ums\u{00E4}tze waren immer richtig, nur die Zahl dar\u{00FC}ber nicht.",
                "When a bank returns several balances, simplebanking took the first booked one \u{2014} at Postbank yesterday's closing figure, while a more recent one sat right beside it. The date now decides: the newest balance that is not in the future and carries no overdraft line. The transactions were always right; only the figure above them was not."
            )
        ),
        WhatsNewItem(
            icon: "arrow.clockwise.circle",
            tint: .sbGreenStrong,
            title: L10n.t("Freigabe aus der Umsatzliste holen",
                          "Getting an approval from the transaction list"),
            description: L10n.t(
                "Stand \u{201E}Freigabe erforderlich\u{201C} \u{00FC}ber der Umsatzliste, f\u{00FC}hrte von dort kein Weg mehr zur Bank: Das \u{21BB} und das Herunterziehen galten als Hintergrundabruf, und der \u{00F6}ffnet \u{2014} siehe oben \u{2014} bewusst keine Bankseite. Beides z\u{00E4}hlt jetzt als dein Zutun, und die Meldung sagt, dass ein Klick auf Aktualisieren gen\u{00FC}gt.",
                "With \u{201C}Approval required\u{201D} above the transaction list, there was no way from there back to the bank: the \u{21BB} and pull-to-refresh counted as a background fetch, and those \u{2014} see above \u{2014} deliberately open no bank page. Both now count as your own action, and the message says a click on refresh is all it takes."
            )
        ),
        WhatsNewItem(
            icon: "doc.on.doc",
            tint: .sbBlueStrong,
            title: L10n.t("Zwei gleiche Buchungen bleiben zwei",
                          "Two identical bookings stay two"),
            description: L10n.t(
                "Steht dieselbe Buchung zweimal im Abruf – zweimal derselbe Automat, zwei gleiche Tickets –, teilten sich beide Zeilen bisher Notiz, Beleg und Markierung, und was an der zweiten hing, war nicht erreichbar. Jede Zeile hat jetzt ihre eigene Kennung. Betrifft auch den Export und die gemerkten Sparraten; Gemerktes bleibt gemerkt.",
                "When the same booking appears twice in one fetch – the same vending machine, two identical tickets – both rows used to share their note, receipt and flag, and whatever belonged to the second was unreachable. Each row now carries its own identity. This also covers the export and saved savings entries; what you marked stays marked."
            )
        ),
        WhatsNewItem(
            icon: "photo.badge.checkmark",
            tint: .sbGreenStrong,
            title: L10n.t("Ein eigenes Händler-Logo bleibt stehen",
                          "Your own merchant logo stays put"),
            description: L10n.t(
                "Ein Logo, das du selbst gesetzt hast, konnte kurz darauf wieder durch eines aus dem Netz ersetzt werden – manchmal gleich beim Start, ohne dass du etwas getan hattest. Eigene Logos haben jetzt Vorrang. Nebenbei: Die Hamburger Sparkasse trug das Zeichen von comdirect.",
                "A logo you set yourself could be replaced by one from the internet moments later – sometimes right at startup, without you doing anything. Your own logos now take precedence. Also: Hamburger Sparkasse was showing comdirect's mark."
            )
        ),
        WhatsNewItem(
            icon: "calendar.badge.minus",
            tint: .sbGreenStrong,
            title: L10n.t("\u{201E}Noch offen\u{201C} war zu hoch",
                          "\u{201C}Still to pay\u{201D} was too high"),
            description: L10n.t(
                "Drei Dinge rechneten die Summe nach oben. Ein Einkauf \u{00FC}ber PayPal, Klarna oder Mollie wurde als Abo beim Zahlungsdienstleister gez\u{00E4}hlt, wenn im Verwendungszweck kein Shop stand \u{2014} zwei fremde Eink\u{00E4}ufe ergaben so einen \u{201E}monatlichen\u{201C} Posten \u{00FC}ber mehrere hundert Euro. Zwei Buchungen galten als regelm\u{00E4}\u{00DF}ig, auch wenn die Betr\u{00E4}ge um das Doppelte auseinanderlagen; jetzt m\u{00FC}ssen sie nahezu gleich sein. Und ein Abo, dessen Abbuchung schon vor dem laufenden Gehaltszyklus ausblieb, lief ewig weiter mit.",
                "Three things pushed the figure up. A purchase made through PayPal, Klarna or Mollie was counted as a subscription to the payment processor whenever the remittance info named no shop \u{2014} two unrelated purchases could become a \u{201C}monthly\u{201D} item of several hundred euros. Two bookings counted as regular even when the amounts differed by a factor of two; they now have to be near-identical. And a subscription whose charge had already failed to appear before the current salary cycle kept counting forever."
            )
        ),
        WhatsNewItem(
            icon: "textformat.123",
            tint: .sbOrangeStrong,
            title: L10n.t("Zwei Anzeigefehler",
                          "Two display bugs"),
            description: L10n.t(
                "In der Men\u{00FC}leiste sa\u{00DF} der Tausenderpunkt eine Stelle zu weit links \u{2014} aus 12.345 wurde 1.2345, bei siebenstelligen Betr\u{00E4}gen stand sogar ein Punkt vorneweg. Und in den Einstellungen lief Text links aus dem Fenster, sobald eine einzige Zeile zu breit war; sie riss die ganze Spalte mit.",
                "In the menu bar the thousands separator sat one digit too far left \u{2014} 12,345 came out as 1,2345, and seven-digit amounts even started with a separator. And in settings, text ran off the left edge of the window as soon as a single row was too wide; it dragged the whole column along."
            )
        ),
        WhatsNewItem(
            icon: "terminal",
            tint: .sbBlueStrong,
            title: L10n.t("Fixkosten und Abos f\u{00FC}r Assistenten und Terminal",
                          "Fixed costs and subscriptions for assistants and the terminal"),
            description: L10n.t(
                "Claude und andere Assistenten k\u{00F6}nnen jetzt Fixkosten und Abos abfragen, auf der Kommandozeile gibt es daf\u{00FC}r \u{201E}sb fixed\u{201C} und \u{201E}sb subs\u{201C}. Gerechnet wird weiterhin nur in der App \u{2014} beide lesen deren Ergebnis, damit nicht zwei Auswertungen auseinanderlaufen. Und \u{201E}\u{00DC}berweisung vorbereiten\u{201C} ist zur\u{00FC}ck: Es legt eine Zahlung zum Pr\u{00FC}fen an, ohne sie zu senden, und steht mit aktiver simplesend-Lizenz bereit.",
                "Claude and other assistants can now ask for your fixed costs and subscriptions; on the command line that is \u{201C}sb fixed\u{201D} and \u{201C}sb subs\u{201D}. The figures are still computed only in the app \u{2014} both read its result, so two analyses cannot drift apart. And \u{201C}prepare transfer\u{201D} is back: it drafts a payment for you to check without sending it, and is available with an active simplesend licence."
            )
        ),
        WhatsNewItem(
            icon: "externaldrive.badge.exclamationmark",
            tint: .sbOrangeStrong,
            title: L10n.t("Die Sicherung sagt, was sie ausgelassen hat",
                          "The backup says what it left out"),
            description: L10n.t(
                "Sehr große oder unlesbare Belege blieben draußen, gemeldet wurde trotzdem nur \u{201E}Sicherung abgelegt\u{201C} – nach einem Rechnerwechsel fehlten sie dann. Die Meldung nennt jetzt, was nicht mitkam. Lässt sich eine Bankverbindung nicht lesen, bricht die Sicherung ab, statt das Konto stillschweigend zu verlieren. Und das Einspielen prüft vorher, ob der Platz reicht.",
                "Very large or unreadable receipts were left out while the message still said only “Backup saved” – after moving to a new Mac they were missing. The message now names what did not travel. If an account's credentials cannot be read, the backup stops instead of silently losing it. And restoring checks beforehand whether there is enough space."
            )
        ),
    ]

    /// 2.0.7. Ein Fehler, ein Eintrag. Er traf nur, wer ING, bunq, N26 oder Revolut als
    /// allererstes Konto verband — also niemanden, der dieses Fenster liest. Es steht
    /// trotzdem hier, weil jemand es weitergeben können soll.
    private static let v207: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "lock.open.trianglebadge.exclamationmark",
            tint: .sbBlueStrong,
            title: L10n.t("Erste Bank mit Freigabe im Browser ließ sich nicht einrichten",
                          "Connecting a browser-approval bank as your first account failed"),
            description: L10n.t(
                "Wer ING, bunq, N26 oder Revolut als erstes Konto verbinden wollte, sah den Assistenten bei \u{201E}Sicherheitsfreigabe\u{201C} stehenbleiben – kein Browser-Fenster, keine Meldung. Ein zweites Konto hinzuzufügen war nie betroffen. Behoben; der Fehler kam mit 2.0.5 herein.",
                "Anyone connecting ING, bunq, N26 or Revolut as their first account saw the wizard stall at the security approval step – no browser window, no message. Adding a second account was never affected. Fixed; the fault arrived with 2.0.5."
            )
        ),
    ]

    /// 2.0.6. Zwei behobene Fehler, beide in der Ersteinrichtung — also in einem Teil der
    /// App, den die meisten Leser dieses Fensters nie wieder sehen. Trotzdem stehen sie
    /// hier: Wer die Einrichtung abgebrochen hat, weil sie nicht weiterging, soll lesen
    /// können, dass es nicht an ihm lag.
    private static let v206: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "checkmark.circle.badge.questionmark",
            tint: .sbBlueStrong,
            title: L10n.t("Die Ersteinrichtung geht wieder zu Ende",
                          "Setting up your first account works again"),
            description: L10n.t(
                "Der letzte Schritt des Assistenten – die Theme-Auswahl – hatte keinen Knopf zum Bestätigen. Weiter kam man weder mit der Maus noch mit der Tastatur, und weil erst dieser Schritt das Konto wegschreibt, war die ganze Einrichtung danach verloren. Nur die allererste Bankverbindung war betroffen; ein zweites Konto hinzuzufügen überspringt diese Seite. Jetzt stehen dort \u{201E}Zurück\u{201C} und \u{201E}Fertig\u{201C}, und die Eingabetaste bestätigt.",
                "The wizard's last step – choosing a theme – had no button to confirm. Neither mouse nor keyboard got you any further, and since that step is what actually saves the account, the whole setup was lost. Only the very first bank connection was affected; adding a second account skips that page. It now has \u{201C}Back\u{201D} and \u{201C}Done\u{201D}, and Return confirms."
            )
        ),
        WhatsNewItem(
            icon: "circle.lefthalf.filled",
            tint: .sbOrangeStrong,
            title: L10n.t("Dunkelmodus: unlesbare Zeile am Ende der Einrichtung",
                          "Dark mode: an unreadable line at the end of setup"),
            description: L10n.t(
                "Die Zeile, die die verbundene Bank nennt, wurde im Dunkelmodus schwarz auf dunklem Grund gezeichnet. Ursache war eine Systemfarbe, die beim Aufbau des Fensters auf das helle Erscheinungsbild festgelegt wurde und danach nicht mehr mitwechselte.",
                "The line naming the connected bank was drawn black on a dark background in dark mode. A system colour had been pinned to the light appearance while the window was built and stopped adapting after that."
            )
        ),
    ]

    /// 2.0.3. Auswahlregel unverändert: nur, was jemand auch merkt. Der Umstieg auf die
    /// neue Banking-Bibliothek steht deshalb nicht drin — er ist die größte Änderung
    /// dieser Runde und für den Nutzer vollständig unsichtbar.
    private static let v205: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "macwindow.badge.plus",
            tint: .sbBlueStrong,
            title: L10n.t("Bank-Freigabe im eigenen Fenster",
                          "Bank approval in its own window"),
            description: L10n.t(
                "Die Freigabe-Seite der Bank öffnet nicht mehr in Safari, sondern in einem eigenen Fenster ohne Cookies und Verlauf – jeder Durchlauf startet leer. Damit ist der ING-Fehler \u{201E}Request Header Or Cookie Too Large\u{201C} vom Tisch, an dem Umsätze und Neueinrichtungen scheiterten. Wer Safari zurück will: Einstellungen → Allgemein.",
                "The bank's approval page no longer opens in Safari but in its own window without cookies or history – every run starts clean. That settles the ING error \u{201C}Request Header Or Cookie Too Large\u{201D} that blocked transactions and new setups. Prefer Safari? Settings → General."
            )
        ),
        WhatsNewItem(
            icon: "arrow.clockwise",
            tint: .sbGreenStrong,
            title: L10n.t("Aktualisieren wirkt wieder sofort",
                          "Refresh works again, right away"),
            description: L10n.t(
                "Wartete ein Konto auf die Freigabe im Browser, standen bis zu drei Minuten lang alle Konten still – Herunterziehen, das ↻ und der Klick aufs Symbol taten nichts, und nur ein Neustart half. Das Warten bremst jetzt nur noch das Konto, um das es geht.",
                "While one account waited for browser approval, every account stalled for up to three minutes – pull-to-refresh, the ↻ button and clicking the icon did nothing, and only a restart helped. That wait now only holds up the account it belongs to."
            )
        ),
        WhatsNewItem(
            icon: "photo.on.rectangle.angled",
            tint: .sbOrangeStrong,
            title: L10n.t("Schärfere Händler-Logos",
                          "Sharper merchant logos"),
            description: L10n.t(
                "Alte Logos waren winzige Favicons, und die neuen, großen wurden erst beim Zeichnen verkleinert – Kanten fransten aus, „DHL\u{201C} war nicht mehr zu lesen. Jetzt rechnet die App jedes Logo in genau der Pixelzahl, in der es erscheint, und breite Marken wie dm werden nicht mehr angeschnitten.",
                "Old logos were tiny favicons, and the new large ones were only scaled down while drawing – edges frayed and \u{201C}DHL\u{201D} became unreadable. Every logo is now rendered at exactly the pixel size it appears at, and wide marks like dm are no longer cropped."
            )
        ),
    ]

    private static let v203: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "antenna.radiowaves.left.and.right",
            tint: .sbRedStrong,
            title: L10n.t("Verbindung zu den Banken wiederhergestellt",
                          "Bank connections restored"),
            description: L10n.t(
                "Seit dem 21. September meldeten alle Konten \u{201E}offline\u{201C}: Der Schlüssel, mit dem simplebanking sich beim Bankdienst ausweist, war abgelaufen. Diese Version trägt den neuen. Ohne das Update bleibt jede Bank stumm – deshalb steht dieser Punkt ganz oben.",
                "Since September 21 every account reported \u{201C}offline\u{201D}: the key simplebanking uses to identify itself to the banking service had expired. This version carries the new one. Without the update every bank stays silent – which is why this comes first."
            )
        ),
        WhatsNewItem(
            icon: "cursorarrow.click.2",
            tint: .sbBlueStrong,
            title: L10n.t("Doppelklick auf das Menüleisten-Symbol geht wieder",
                          "Double-clicking the menu bar icon works again"),
            description: L10n.t(
                "Auf dem neuen macOS öffnete ein Doppelklick nur das Flyout und schloss es gleich wieder, statt die Umsatzliste zu zeigen. Das System zählt zwei schnelle Klicks dort nicht mehr als einen Doppelklick – simplebanking zählt jetzt selbst.",
                "On the new macOS a double-click only opened the flyout and closed it again instead of showing the transaction list. The system no longer counts two quick clicks there as a double-click – simplebanking now counts for itself."
            )
        ),
        WhatsNewItem(
            icon: "questionmark.circle",
            tint: .sbOrangeStrong,
            title: L10n.t("Überweisung: \u{201E}fehlgeschlagen\u{201C} nur, wenn es sicher ist",
                          "Transfers: \u{201C}failed\u{201D} only when it is certain"),
            description: L10n.t(
                "Brach die Verbindung nach dem Senden ab, meldete die App \u{201E}Senden fehlgeschlagen\u{201C} – obwohl die Bank den Auftrag längst haben konnte. Wer daraufhin erneut sendete, zahlte doppelt. Jetzt heißt es in dem Fall \u{201E}Status unklar\u{201C}, und die Schnellüberweisung bietet keinen Weg zurück ins ausgefüllte Formular.",
                "If the connection dropped after sending, the app reported \u{201C}send failed\u{201D} – even though the bank might already have the order. Anyone who sent again paid twice. It now says \u{201C}status unclear\u{201D} in that case, and the quick transfer offers no way back into the filled-in form."
            )
        ),
        WhatsNewItem(
            icon: "arrow.left.arrow.right",
            tint: .sbGreenStrong,
            title: L10n.t("Umsätze landen im richtigen Konto",
                          "Transactions land in the right account"),
            description: L10n.t(
                "Wer während eines PayPal-Abrufs die Bank wechselte, fand die Umsätze unter der falschen – und beim nächsten Abruf doppelt unter der richtigen. Außerdem bleiben zwei gleiche Buchungen am selben Tag jetzt beide erhalten, und erledigte Vormerkungen verschwinden auch dann, wenn der Abruf sonst nichts Neues bringt.",
                "Switching banks during a PayPal refresh put the transactions under the wrong one – and duplicated them under the right one on the next refresh. Two identical bookings on the same day are now both kept, and settled pending entries disappear even when a refresh brings nothing else new."
            )
        ),
        WhatsNewItem(
            icon: "sparkles",
            tint: .sbBlueStrong,
            title: L10n.t("KI-Kategorisierung läuft wieder",
                          "AI categorization works again"),
            description: L10n.t(
                "Sie sprach ein Claude-Modell an, das Anthropic im Februar abgeschaltet hatte, und verschluckte den Fehler – es sah aus, als würde sie nie starten. Jetzt Claude Haiku 4.5, und jeder Lauf steht im Protokoll.",
                "It called a Claude model Anthropic retired in February and swallowed the error – it looked as if it never started. Now Claude Haiku 4.5, and every run is logged."
            )
        ),
        WhatsNewItem(
            icon: "slider.horizontal.3",
            tint: .sbOrangeStrong,
            title: L10n.t("Menü und Einstellungen aufgeräumt",
                          "Menu and settings tidied up"),
            description: L10n.t(
                "\u{201E}Nach Updates suchen\u{201C} und \u{201E}Beenden\u{201C} stehen jetzt auch in Einstellungen → Allgemein. Diagnose versenden und Logs öffnen liegen im Bank-Diagnose-Fenster, wo sie hingehören. In den Buchungsdetails stehen IBAN und BIC einzeilig mit Kopierknopf, und eine Vorlage in der Schnellüberweisung öffnet nicht mehr die Vorschlagsliste.",
                "\u{201C}Check for updates\u{201D} and \u{201C}Quit\u{201D} now also live in Settings → General. Sending diagnostics and opening logs moved into the Bank Diagnostics window where they belong. Transaction details show IBAN and BIC on one line with a copy button, and picking a template in the quick transfer no longer pops the suggestion list."
            )
        ),
        WhatsNewItem(
            icon: "photo.on.rectangle",
            tint: .sbGreenStrong,
            title: L10n.t("Händler-Logos: mitgelieferte zuerst, Rest von logo.dev",
                          "Merchant logos: bundled first, the rest from logo.dev"),
            description: L10n.t(
                "Die gebündelten Logos werden jetzt vor jedem Netzaufruf genutzt, vier Händler sind neu dabei. Alles andere kommt von logo.dev statt vom Favicon – höchstens drei Abrufe am Tag, 30 Tage gemerkt. Neuer Schalter unter Zugänge, falls du gar keine Händlerdomain ins Netz schicken willst.",
                "Bundled logos are now used before any network request, with four more merchants included. Everything else comes from logo.dev instead of the favicon – at most three requests a day, remembered for 30 days. A new switch under Access if you don't want any merchant domain sent out at all."
            )
        ),
        WhatsNewItem(
            icon: "plus.circle",
            tint: .sbBlueStrong,
            title: L10n.t("Außerdem neu", "Also new"),
            description: L10n.t(
                "Kurzbefehle und Spotlight-Aktionen für Kontostand und Umsätze. Sicherung und Wiederherstellung unter Einstellungen → Konten. Rechnungen mit SEPA-QR-Code aufs Fenster ziehen. Rückholfrist bei Lastschriften. Und simplebanking in Raycast.",
                "Shortcuts and Spotlight actions for balance and transactions. Backup and restore under Settings → Accounts. Drop invoices with a SEPA QR code on the window. Claw-back period for direct debits. And simplebanking in Raycast."
            )
        ),
    ]

    /// 2.0.2. Dieselbe Auswahlregel wie bei 2.0.1: nur, was jemand auch merkt. Die
    /// beiden neuen Theme-Schlüssel stehen deshalb zusammen in einem Punkt — für einen
    /// Nutzer ohne eigenes Theme ändert sich dadurch nichts, für den Theme-Bauer ist es
    /// der Grund, in THEMES.md zu schauen.
    private static let v202: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "checkmark.shield",
            tint: .sbBlueStrong,
            title: L10n.t("Keine zweite TAN für einen Serverfehler",
                          "No second TAN for a server hiccup"),
            description: L10n.t(
                "Antwortete die Bank mit einem Fehler ohne Begründung, hielt simplebanking die Zustimmung für abgelaufen, warf sie weg und fragte eine neue TAN ab – die dann am selben Fehler scheiterte. Jetzt wird erst unverändert wiederholt; das kostet keine Freigabe.",
                "When the bank returned an error without a reason, simplebanking assumed your consent had expired, discarded it and asked for a fresh TAN – which then failed on the very same error. It now simply retries first, at no cost to you."
            )
        ),
        WhatsNewItem(
            icon: "circle.dotted",
            tint: .sbGreenStrong,
            title: L10n.t("Der Kontoring ist im Flyout zurück",
                          "The account ring is back in the flyout"),
            description: L10n.t(
                "Er war seit 2.0 verschwunden, während die Einstellungen weiter versprachen, dass er „im Flyout und in der Umsatzliste“ erscheint. Beide Fenster folgen jetzt demselben Schalter.",
                "It had been gone since 2.0, while settings kept promising it appears \"in the flyout and the transaction list\". Both windows now follow the same switch."
            )
        ),
        WhatsNewItem(
            icon: "qrcode",
            tint: .sbGreenStrong,
            title: L10n.t("bunq verlangt nicht mehr bei jedem Abruf einen QR-Scan",
                          "bunq no longer asks for a QR scan on every refresh"),
            description: L10n.t(
                "Bei Banken, die im Browser freigegeben werden – bunq, N26, Revolut – warf simplebanking die erteilte Zustimmung nach einem unklaren Serverfehler weg. Anders als bei Banken mit Zugangsdaten wächst sie dort nicht nach: Sie entsteht nur bei der Einrichtung. Einmal verworfen, fing jeder Abruf wieder von vorn an. Bestehende bunq-Verbindungen müssen einmalig neu eingerichtet werden.",
                "For banks approved in the browser – bunq, N26, Revolut – simplebanking discarded your consent after an unclear server error. Unlike with credential-based banks it does not come back: it is only created during setup. Once discarded, every refresh started over. Existing bunq connections need to be set up once more."
            )
        ),
        WhatsNewItem(
            icon: "paintpalette",
            tint: .sbOrangeStrong,
            title: L10n.t("Themes importieren – und mehr Spielraum beim Bauen",
                          "Import themes – and more room to build them"),
            description: L10n.t(
                "Einstellungen → Verhalten → „Theme importieren …“ nimmt eine einzelne .cfg oder ein ZIP mit Hintergrundbild, Logo und Ringgrafik und aktiviert es sofort. Wer selbst baut: Der Kontoring lässt sich weglassen oder durch eine eigene Grafik ersetzen, Textkommandos ziehen keine größeren Schriftgrade mehr nach sich, und die Farbe der Bedien-Symbole ist einstellbar.",
                "Settings → Behaviour → \"Import theme …\" takes a single .cfg or a ZIP with wallpaper, logo and ring graphic, and activates it right away. If you build your own: the account ring can be dropped or replaced by a graphic, text controls no longer drag larger type sizes along, and the colour of the control icons is now yours to set."
            )
        ),
        WhatsNewItem(
            icon: "arrow.up.right",
            tint: .sbBlueStrong,
            title: L10n.t("Neu im Labor: Veränderung neben dem Kontostand",
                          "New in Labs: change next to your balance"),
            description: L10n.t(
                "Klein neben dem Saldo, etwa „▼ 4,2 %“: wie der Kontostand gegenüber demselben Tag im Vormonat steht. Bewusst kalendarisch und nicht „vor 30 Tagen“ – so liegt jeder monatliche Posten wie Gehalt oder Miete genau einmal im Vergleich. Standardmäßig aus, einzuschalten unter Einstellungen → Labor.",
                "Small, next to your balance, like \"▼ 4.2 %\": how it compares to the same day a month ago. Deliberately calendar-based rather than \"30 days ago\" – that way every monthly item like salary or rent falls inside the window exactly once. Off by default; switch it on under Settings → Labs."
            )
        ),
    ]

    /// 2.0.1 ist ein reines Fehlerbehebungs-Release. Aufgenommen wird nur, was jemand
    /// auch gemerkt hat — die Reparaturen an Zustellwegen und Protokollen bleiben
    /// draußen, die interessieren niemanden außerhalb des Codes.
    private static let v201: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "keyboard",
            tint: .sbBlueStrong,
            title: L10n.t("TAN-Eingabe erscheint sofort",
                          "TAN entry shows up right away"),
            description: L10n.t(
                "Bei Banken mit Tipp-TAN kam das Eingabefeld erst, wenn man die Einrichtung abbrach – die TAN war dann abgelaufen. Und im Titel steht jetzt die Bank, die wirklich fragt.",
                "With typed-TAN banks the input field only appeared once you cancelled setup – by then the TAN had expired. And the title now names the bank actually asking."
            )
        ),
        WhatsNewItem(
            icon: "building.columns",
            tint: .sbGreenStrong,
            title: L10n.t("Konten lassen sich wieder entfernen",
                          "Accounts can be removed again"),
            description: L10n.t(
                "Ein abgebrochener Händler-Login hinterließ ein Konto, das sich weder löschen noch zurücksetzen ließ. Beides behoben – und das letzte Konto ist jetzt ebenfalls entfernbar.",
                "An aborted merchant login left behind an account that could neither be deleted nor reset. Both fixed – and the last remaining account can now be removed too."
            )
        ),
        WhatsNewItem(
            icon: "menubar.rectangle",
            tint: .sbOrangeStrong,
            title: L10n.t("Bank-Logo in der Menüleiste",
                          "Bank logo in the menu bar"),
            description: L10n.t(
                "Statt eines €-Platzhalters erscheint das Logo deiner Bank – jetzt für alle 192 Banken aus dem Katalog. Und das Flyout reagiert auf den ersten Klick.",
                "Instead of a € placeholder you get your bank's logo – now for all 192 banks in the catalog. And the flyout responds to the first click."
            )
        ),
    ]

    private static let v150: [WhatsNewItem] = [
        WhatsNewItem(
            icon: "paperplane.fill",
            tint: .sbBlueStrong,
            title: L10n.t("simplesend – direkt aus simplebanking",
                          "simplesend – straight from simplebanking"),
            description: L10n.t(
                "SEPA-Überweisungen mit Vorlagen, Favoriten, Sende-Verzögerung als Sicherheitsnetz und optionaler PDF-Quittung per E-Mail an den Empfänger.",
                "SEPA transfers with templates, favorites, send-delay as a safety net, and optional PDF receipt by email to the recipient."
            )
        ),
        WhatsNewItem(
            icon: "doc.on.clipboard",
            tint: .sbGreenStrong,
            title: L10n.t("IBAN aus Zwischenablage",
                          "IBAN from clipboard"),
            description: L10n.t(
                "Kopierst du eine IBAN, erkennt simplebanking sie automatisch und bietet sie beim Senden an – ein Klick zum Einfügen.",
                "Copy an IBAN anywhere, simplebanking detects it and offers to paste it when sending – one click."
            )
        ),
        WhatsNewItem(
            icon: "sparkles",
            tint: .sbOrangeStrong,
            title: L10n.t("Einrichtungs-Tour",
                          "Setup tour"),
            description: L10n.t(
                "Nach dem ersten Bank-Connect führen wir dich durch fünf Settings: Gehaltstag, Dispo-Limit, App-Schutz, Dock-Modus und KI-Agenten-Freigabe.",
                "After your first bank connect, we walk you through five settings: payday, overdraft, app protection, dock mode, and AI-agent access."
            )
        ),
        WhatsNewItem(
            icon: "stethoscope",
            tint: .sbRedStrong,
            title: L10n.t("Bank-Diagnose-Assistent",
                          "Bank diagnostics assistant"),
            description: L10n.t(
                "Probiert alle Konten einzeln, sammelt Logs + YAXI-Traces und schickt dem Support ein fertiges Mail-Bundle. Hilft, wenn ein Bank-Refresh streikt.",
                "Probes every account, collects logs + YAXI traces, and sends support a ready-made email bundle. For when a bank refresh acts up."
            )
        ),
        WhatsNewItem(
            icon: "bolt.fill",
            tint: .sbBlueStrong,
            title: L10n.t("Schneller bei vielen Umsätzen",
                          "Faster with many transactions"),
            description: L10n.t(
                "Such-, Abo- und Fixkosten-Indizes laufen jetzt im Hintergrund – kein UI-Hänger mehr beim Slot-Wechsel oder nach Auto-Refresh, auch bei 5.000+ Buchungen.",
                "Search, subscription, and fixed-cost indexes now run in the background – no more UI hiccups on slot switch or auto-refresh, even at 5,000+ transactions."
            )
        ),
    ]
}
