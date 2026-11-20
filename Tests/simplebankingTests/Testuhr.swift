import Foundation

/// Feste Gegenwart für Tests mit festen Vorrichtungsdaten.
///
/// Seit die Erkennung beendete Posten aussortiert (`SubscriptionDetector.istBeendet`),
/// hängt jedes Ergebnis am Abstand zwischen Buchung und Heute. Eine Vorrichtung mit
/// Daten aus dem Sommer 2026 prüfte ab Herbst sonst nur noch, dass ihre Daten alt sind
/// — und wäre grün aus dem falschen Grund.
func stichtag(_ s: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd"
    return f.date(from: s) ?? Date()
}
