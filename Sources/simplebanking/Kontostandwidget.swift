import AppKit
import WidgetKit
import WidgetDaten

// MARK: - Kontostand-Widget, Seite der App
//
// Die App legt die Kontostände in den gemeinsamen Ordner der App Group; das Widget
// (`simplebanking-widget`) liest sie von dort. Nichts verlässt den Mac.
//
// **Ab Werk aus.** Das Widget zeigt Salden auf dem Schreibtisch, auch wenn simplebanking
// gesperrt ist. Das entscheidet der Nutzer mit dem Schalter in den Einstellungen; beim
// Ausschalten wird die Datei gelöscht.
@MainActor
enum Kontostandwidget {

    static let schalterKey = "kontostandWidgetAktiv"

    private enum Zustand: Equatable { case unbekannt, aus, an(WidgetSchnappschuss) }
    private static var zuletzt: Zustand = .unbekannt

    /// Welche Konten ins Widget kommen. Rein, damit es sich prüfen lässt.
    ///
    /// Belegkonten (REWE, dm, Amazon) bleiben draußen: In ihrem Saldo-Speicher steht der
    /// letzte Einkauf, kein Kontostand. Konten ohne Saldo ebenso, ein falscher Stand ist
    /// schlimmer als ein fehlender.
    nonisolated static func schnappschuss(slots: [BankSlot],
                                          saldo: (String) -> Double?,
                                          abgerufen: (String) -> Date?,
                                          stufe: (String, Double) -> BalanceSignalLevel = { _, _ in .unknown },
                                          logo: (String) -> String? = { _ in nil },
                                          urteil: (String) -> (text: String, bis: Date)? = { _ in nil })
        -> WidgetSchnappschuss {
        var konten: [WidgetSchnappschuss.Konto] = []
        var zeiten: [Date] = []
        for slot in slots where !slot.isReceiptSlot {
            guard let s = saldo(slot.id) else { continue }
            let u = urteil(slot.id)
            konten.append(.init(id: slot.id,
                                name: slot.nickname?.nilIfEmpty ?? slot.displayName.nilIfEmpty ?? "Konto",
                                saldo: s,
                                waehrung: slot.currency?.nilIfEmpty ?? "EUR",
                                farbe: farbe(slot),
                                stimmung: stimmung(stufe(slot.id, s)),
                                logo: logo(slot.id),
                                urteil: u?.text, urteilBis: u?.bis))
            if let z = abgerufen(slot.id) { zeiten.append(z) }
        }
        return WidgetSchnappschuss(konten: konten, stand: zeiten.min())
    }

    nonisolated static func stimmung(_ level: BalanceSignalLevel) -> WidgetSchnappschuss.Stimmung? {
        switch level {
        case .deepOverdraft: .tief
        case .overdraft: .dispo
        case .low: .niedrig
        case .medium: .mittel
        case .good: .gut
        case .veryGood: .sehrGut
        case .unknown: nil
        }
    }

    nonisolated private static func farbe(_ slot: BankSlot) -> String? {
        if let hex = slot.customColor?.nilIfEmpty { return hex.replacingOccurrences(of: "#", with: "") }
        if slot.isPayPal { return MerchantWash.brandHex(for: .paypal) }
        if let logoId = slot.logoId { return BankLogoAssets.primaryColor(forLogoId: logoId) }
        return nil
    }

    /// Logo als PNG, 128 px: Das Widget darf weder das SVG-Bündel der App noch ihren
    /// Logo-Cache lesen, nur den gemeinsamen Ordner.
    private static func png(_ bild: NSImage) -> Data? {
        let seite = 128
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: seite, pixelsHigh: seite,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // Seitenverhältnis halten, mittig.
        let g = bild.size, f = CGFloat(seite) / max(g.width, g.height, 1)
        let w = g.width * f, h = g.height * f
        bild.draw(in: NSRect(x: (CGFloat(seite) - w) / 2, y: (CGFloat(seite) - h) / 2, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// Schreibt den aktuellen Stand, wenn er sich geändert hat, und stößt das Widget an.
    /// Wird bei jeder Aktualisierung der Menüleiste gerufen, deshalb der Vergleich.
    static func aktualisieren(defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: schalterKey) else {
            guard zuletzt != .aus else { return }
            WidgetDaten.loeschen()
            zuletzt = .aus
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        let slots = MultibankingStore.shared.slots
        var logos: [String: (farbig: NSImage, zeichen: NSImage)] = [:]
        for slot in slots where !slot.isReceiptSlot {
            let brand = BankLogoAssets.resolve(displayName: slot.displayName, logoID: slot.logoId, iban: slot.iban)
            BankLogoStore.shared.preload(brand: brand)
            if let bild = slot.brandLogoImage ?? BankLogoStore.shared.image(for: brand) {
                logos[slot.id] = (bild, BankMark.zeichen(bild, brandId: brand?.id))
            }
        }
        let neu = schnappschuss(
            slots: slots,
            // Aufrunden: Das Widget zeigt denselben glatten Saldo wie die Menüleiste.
            saldo: { id in (defaults.object(forKey: "simplebanking.cachedBalance.\(id)") as? Double)
                .map { Glatt.anzeigeSaldo($0, slotId: id) } },
            abgerufen: { Saldoalter.zeitpunkt(slotId: $0, defaults: defaults) },
            stufe: { slotId, saldo in
                // Dieselben Schwellen je Konto wie Menüleiste und Flyout.
                let cfg = BankSlotSettingsStore.load(slotId: slotId)
                return BalanceSignal.classify(balance: saldo, thresholds: BalanceSignal.normalizedThresholds(
                    deepOverdraft: cfg.balanceSignalDeepOverdraftThreshold,
                    low: cfg.balanceSignalLowUpperBound,
                    medium: cfg.balanceSignalMediumUpperBound,
                    veryGood: cfg.balanceSignalVeryGoodLowerBound))
            },
            logo: { logos[$0] == nil ? nil : "logo-\($0).png" },
            urteil: { ReichweiteStand.shared.lagen[$0]?.kurz })
        guard zuletzt != .an(neu) else { return }
        do {
            // Logos zuerst, damit das Widget beim Neuladen keine Datei vermisst.
            for k in neu.konten {
                guard let name = k.logo, let logo = logos[k.id] else { continue }
                for (bild, dunkel) in [(logo.farbig, false), (logo.zeichen, true)] {
                    if let png = png(bild), let url = WidgetDaten.logoURL(name, dunkel: dunkel) {
                        try png.write(to: url, options: .atomic)
                    }
                }
            }
            try WidgetDaten.schreiben(neu)
            zuletzt = .an(neu)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            // Typisch: ad hoc signierter Entwicklungsbau, dem macOS den Ordner verweigert.
            AppLogger.log("Widget-Datei nicht geschrieben: \(error.localizedDescription)",
                          category: "Widget", level: "WARN")
            zuletzt = .an(neu)   // nicht bei jedem Menüleisten-Takt erneut versuchen
        }
    }
}
