import Foundation

// MARK: - Was die Bank selbst abbucht
//
// Kontoführung, Buchungsposten, Rechnungsabschluss: Die Bank belastet das eigene Konto,
// und weil sie dabei ihr eigener Empfänger ist, steht in den Daten **kein Empfängername**.
// So sieht eine solche Buchung aus (Betrag erfunden):
//
//     2026-01-31   -5,00   Empfänger: —   „Entgeltabrechnung siehe Anlage"
//
// Ein Abgleich gegen den Banknamen — der naheliegende Gedanke — hätte davon nichts
// gefunden. Der Verwendungszweck trägt das Signal, das leere Empfängerfeld bestätigt es.
//
// **Die Zahl landet unter dem Kontostand, also wird hier nicht geraten.** Ein
// Empfängername, der nichts mit der Bank zu tun hat, schließt die Buchung aus: „Mahngebühr
// Stadtwerke" ist eine Rechnung, keine Kontoführung.
enum Bankgebuehren {

    /// Anzeigename und zugleich Gruppenschlüssel in der Fixkosten-Auswertung.
    static let bezeichnung = "Bankgebühren"

    /// Ist die Buchung ein Entgelt der kontoführenden Bank?
    ///
    /// - Parameter bankname: Anzeigename des Kontos. Steht ein Empfänger in der Buchung,
    ///   muss er dazu passen — sonst ist es die Rechnung eines Dritten.
    static func istGebuehr(_ tx: TransactionsResponse.Transaction, bankname: String? = nil) -> Bool {
        var buchung = tx.regelbuchung
        // Ohne Empfänger bucht die Bank bei sich selbst, das ist der Normalfall. Steht einer da, muss er zur Bank gehören.
        let empfaenger = (buchung.gegenseite ?? "").trimmingCharacters(in: .whitespaces)
        guard empfaenger.isEmpty || passtZurBank(empfaenger, bankname: bankname ?? "") else { return false }
        buchung.gegenseite = nil
        return Zahlungsart(buchung) == .gebuehr
    }

    /// Grober Namensabgleich: „Sparkasse Siegen" gegen „SPARKASSE SIEGEN AG" o. ä.
    static func passtZurBank(_ empfaenger: String, bankname: String) -> Bool {
        let a = Set(zerlegen(empfaenger)), b = Set(zerlegen(bankname))
        guard !a.isEmpty, !b.isEmpty else { return false }
        return !a.intersection(b).isEmpty
    }

    private static func zerlegen(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter })
            .map(String.init)
            .filter { $0.count >= 4 && !["bank", "gmbh", "aktiengesellschaft"].contains($0) }
    }

    /// Wie viele gleichartige Belastungen es mindestens braucht.
    ///
    /// **Zwei, nicht drei.** Drei war der erste Entwurf und in der Praxis unerreichbar:
    /// Die Listen zeigen 60 Tage, und darin liegen von einer Monatsgebühr höchstens zwei
    /// Buchungen. Die Sicherung steckt stattdessen in `giltAlsWiederkehrend` — gleicher
    /// Betrag und regelmäßiger Abstand sind ein stärkerer Beleg als drei beliebige Treffer.
    static let mindestens = 2

    /// Trägt die Gruppe genug Beleg, um als laufende Gebühr zu gelten?
    ///
    /// Verlangt wird: mindestens zwei Belastungen, **derselbe Betrag** auf den Cent, und
    /// ein Abstand, der zu einem Rhythmus passt (monatlich bis quartalsweise). Zwei
    /// zufällig gleich benannte Buchungen aus derselben Woche fallen damit heraus.
    static func giltAlsWiederkehrend(_ buchungen: [TransactionsResponse.Transaction]) -> Bool {
        guard buchungen.count >= mindestens else { return false }

        let betraege = buchungen.map { abs($0.parsedAmount) }
        guard let erster = betraege.first,
              betraege.allSatisfy({ abs($0 - erster) < 0.01 }) else { return false }

        let tage = buchungen
            .compactMap { $0.bookingDate ?? $0.valueDate }
            .compactMap { parser.date(from: String($0.prefix(10))) }
            .sorted()
        guard tage.count == buchungen.count else { return false }

        let kalender = Calendar(identifier: .gregorian)
        for (frueher, spaeter) in zip(tage, tage.dropFirst()) {
            let abstand = kalender.dateComponents([.day], from: frueher, to: spaeter).day ?? 0
            guard (20...100).contains(abstand) else { return false }
        }
        return true
    }

    /// Der wiederkehrende Betrag der Bankgebühr — oder `nil`.
    ///
    /// `nil` heißt: **Zeile weglassen.** Es gibt Konten ohne Gebühren, und „Bankgebühren
    /// 0,00 €" wäre dort keine Information, sondern eine Behauptung.
    static func betrag(aus buchungen: [TransactionsResponse.Transaction],
                       bankname: String? = nil) -> Double? {
        let gebuehren = buchungen.filter { istGebuehr($0, bankname: bankname) }
        guard giltAlsWiederkehrend(gebuehren) else { return nil }
        let summe = gebuehren.map { abs($0.parsedAmount) }.reduce(0, +)
        return summe / Double(gebuehren.count)
    }

    nonisolated(unsafe) private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}
