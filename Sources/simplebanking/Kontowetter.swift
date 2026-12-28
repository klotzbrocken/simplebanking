import SwiftUI

/// Kein Wetterbericht: sechs Zeichen für die sechs Stufen des Kontostands, mit denselben Grenzen wie seine Farbe und denselben
/// Bildern wie auf dem iPhone (`App/Wetterzeichen.swift`).
struct Wetterzeichen: View {
    let stufe: BalanceSignalLevel
    let groesse: CGFloat
    /// In Flyout und Umsatzliste mit den Farben eines gewählten Themes.
    var mitTheme = false

    static func symbol(_ stufe: BalanceSignalLevel) -> String? {
        switch stufe {
        case .veryGood: "sun.max.fill"
        case .good: "cloud.sun.fill"
        case .medium: "cloud.fill"
        case .low: "cloud.rain.fill"
        case .overdraft: "cloud.bolt.fill"
        case .deepOverdraft: "cloud.bolt.rain.fill"
        case .unknown: nil
        }
    }

    static func text(_ stufe: BalanceSignalLevel) -> String {
        let stil = BalanceSignal.style(for: stufe)
        return L10n.t(stil.statusTextDE, stil.statusTextEN)
    }

    /// Wolke und Niederschlag, bei der Sonne beides gleich.
    private var farben: (Color, Color) {
        if mitTheme, !ThemeManager.shared.currentTheme.isDefault {
            let ton: Color = switch stufe {
            case .good, .veryGood, .unknown: .themedIncome
            case .low, .medium: .themedMidBand
            case .overdraft, .deepOverdraft: .themedExpense
            }
            return (stufe == .veryGood ? ton : ton.opacity(0.6), ton)
        }
        let sonne = SpendSignal.dyn(light: "D9A354", dark: "E4BA78")
        return switch stufe {
        case .veryGood, .unknown: (sonne, sonne)
        case .good: (SpendSignal.dyn(light: "7FAE93", dark: "A9CDB8"), sonne)
        case .low, .medium: (SpendSignal.dyn(light: "B59B5A", dark: "CBB98C"), SpendSignal.dyn(light: "66500F", dark: "F0CB8A"))
        case .overdraft, .deepOverdraft: (SpendSignal.dyn(light: "CF7F84", dark: "C99A9C"), SpendSignal.dyn(light: "B0242C", dark: "E58A8A"))
        }
    }

    var body: some View {
        if let symbol = Self.symbol(stufe) {
            Image(systemName: symbol)
                .resizable().scaledToFit()
                .symbolRenderingMode(.palette).foregroundStyle(farben.0, farben.1)
                .frame(width: groesse, height: groesse)
                .accessibilityLabel(Text(Self.text(stufe)))
        }
    }
}

/// Das Zeichen auf der Fläche des Kontorings, ab Werk an. Klick öffnet die Prognose.
struct Kontowetter: View {
    static let schalterKey = "kontowetterAktiv"
    /// Wer die Ringfläche belegt, umbaut oder weglässt, ist das Theme. Es geht vor, wie beim Ring.
    @MainActor static var moeglich: Bool { ThemeChrome.accountRingEnabled && !ThemeChrome.ringImageActive && !ThemeChrome.lofi }

    /// Wer den Ring ausgeblendet hat, bevor das Wetter ab Werk an war (2.6.1), wollte den Platz leer. Er bleibt es.
    static func lassLeerenPlatzLeer(_ d: UserDefaults = .standard) {
        if d.object(forKey: schalterKey) == nil, d.object(forKey: "monthRingEnabled") as? Bool == false { d.set(false, forKey: schalterKey) }
    }

    let stufe: BalanceSignalLevel
    let prognose: () -> Void

    var body: some View {
        // Ohne Kontostand kein Wetter, der Platz bleibt.
        Button(action: prognose) {
            Wetterzeichen(stufe: stufe, groesse: 54, mitTheme: true).frame(width: 72, height: 72).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(stufe == .unknown)
        .beschriftet(L10n.t("Kontowetter", "Account weather"), wert: Wetterzeichen.text(stufe),
                     hinweis: L10n.t("Kontowetter: \(Wetterzeichen.text(stufe)). Klick zeigt die Prognose.", "Account weather: \(Wetterzeichen.text(stufe)). Click for the forecast."))
    }
}
