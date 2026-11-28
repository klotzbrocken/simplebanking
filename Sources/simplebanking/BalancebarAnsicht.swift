import Foundation

/// Die drei Ansichten der Balancebar (Konzept `docs/konzepte/balancebar-umschalter`).
///
/// Der Kontostand bleibt in jeder Ansicht stehen; was daneben steht, wechselt. Gemerkt
/// wird **eine** Wahl für Flyout und Umsatzliste (Entscheidung vom 22.11.2026; vorher
/// getrennt, und das Flyout zeigte „Bis zum Geldeingang", die Liste „Ein/Aus").
enum BalancebarAnsicht: Int, CaseIterable, Equatable {
    case gehalt = 0
    case einAus = 1
    case bisGehalt = 2

    static let schluessel = "balancebarAnsicht"

    var titel: String {
        switch self {
        case .gehalt:    return L10n.t("Gehalt und Kalender", "Salary and calendar")
        case .einAus:    return L10n.t("Einnahmen und Ausgaben", "Income and spending")
        case .bisGehalt: return L10n.t("Bis zum Geldeingang", "Until next income")
        }
    }

    /// Welche Ansichten es an dieser Stelle gibt.
    ///
    /// - „Alle Konten" und PayPal: ohne „Bis zum Gehalt". Über mehrere Konten gibt es
    ///   keinen gemeinsamen Gehaltstag (dieselbe Haltung wie `forceClassic`), PayPal hat
    ///   gar keinen. Entscheidung vom 21.11.2026.
    /// - Ein gestaltetes Theme: nur Ansicht 1. Die Zeichnungen von 2 und 3 kennen weder
    ///   die BTX-Schrift noch deren feste Zeilenhöhen.
    static func verfuegbar(alleKonten: Bool, paypal: Bool, gestaltet: Bool) -> [BalancebarAnsicht] {
        if gestaltet { return [.gehalt] }
        if alleKonten || paypal { return [.gehalt, .einAus] }
        return allCases
    }

    /// Was gezeigt wird. Eine gemerkte Ansicht, die es hier nicht gibt, zeigt Ansicht 1,
    /// ohne den gemerkten Wert zu überschreiben: Zurück beim Einzelkonto steht wieder
    /// die gewählte Ansicht da.
    static func wirksam(_ gemerkt: Int, verfuegbar: [BalancebarAnsicht]) -> BalancebarAnsicht {
        let a = BalancebarAnsicht(rawValue: gemerkt) ?? .gehalt
        return verfuegbar.contains(a) ? a : .gehalt
    }

    /// Klick auf die Zone: die nächste verfügbare Ansicht, nach der letzten die erste.
    static func naechste(nach a: BalancebarAnsicht, verfuegbar: [BalancebarAnsicht]) -> BalancebarAnsicht {
        guard let i = verfuegbar.firstIndex(of: a), !verfuegbar.isEmpty else { return .gehalt }
        return verfuegbar[(i + 1) % verfuegbar.count]
    }
}
