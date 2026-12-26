import Foundation

/// Merkt sich, wer bei den eigenen Konten „ich" ist — IBAN und Kontoinhaber.
///
/// **Netz, nicht Mechanismus.** Die Gegenseite einer Buchung wird über das *Vorzeichen*
/// bestimmt (`MerchantResolver.TransactionDirection`); das allein löst den easybank-Fall.
/// Dieses Register fängt nur den Fall ab, dass eine Bank die eigene Seite dort einträgt,
/// wo die Gegenseite stehen müsste. Es kann deshalb ausschließlich **unterdrücken** —
/// einen Namen erfinden kann es nicht.
///
/// Solange nichts registriert ist, antwortet es immer `false`; das Verhalten ist dann
/// exakt wie ohne diese Datei.
///
/// `nonisolated` und über ein Lock geschützt, weil der Resolver auch außerhalb des
/// MainActors läuft: aus `Task.detached` in `BalanceBar.recomputeLeftToPay()` und aus der
/// Datenbank-Migration `backfillMerchantColumns`.
enum OwnPartyRegistry {

    private struct Eintrag {
        let iban: String?
        let inhaber: String?
    }

    private static let sperre = NSLock()
    nonisolated(unsafe) private static var eintraege: [String: Eintrag] = [:]
    nonisolated(unsafe) private static var aenderungen = 0
    /// Steigt mit jeder Änderung. `MerchantResolver` merkt sich Namen nur, solange er gleich bleibt.
    static var stand: Int { sperre.lock(); defer { sperre.unlock() }; return aenderungen }
    /// Auch ein neuer Kontoname zählt: Überträge heißen nach dem Konto.
    static func geaendert() { sperre.lock(); aenderungen += 1; sperre.unlock() }
    /// Inhabernamen, die aus den Buchungen gelernt wurden.
    ///
    /// `BankSlot.ownerName` füllt sich erst bei einem **Kontenabruf**, und den macht
    /// niemand freiwillig. Bis dahin kannte das Register nur IBANs, und alles, was auf
    /// den Namen angewiesen ist, lief leer: die Unterdrückung des Kontoinhabers als
    /// Händler, und Überträge auf eigene Konten bei Banken, die gar nicht in der App
    /// stehen.
    ///
    /// Dabei steht der Name in **jeder eigenen Ausgabe**: Dort sind wir der Debtor.
    /// Getrennt von `eintraege` gehalten, damit `ersetzen` (Slot-Liste als Wahrheit)
    /// das Gelernte nicht bei jedem Slot-Wechsel wegwirft.
    ///
    /// **Gespeichert**, nicht nur im Speicher: Bis 2.3.1 begann jeder Programmstart mit
    /// einem leeren Satz, und bis zum nächsten Abruf galt ein Übertrag auf ein eigenes
    /// Konto außerhalb der App als fremde Zahlung. Nach einem Neustart stand ein
    /// Dauerauftrag an einen Broker unter Abos statt unter Sparen, und „Fixkosten offen"
    /// war zu hoch.
    nonisolated(unsafe) private static var gelernteInhaber: Set<String> =
        Set((speicher.stringArray(forKey: speicherschluessel) ?? []).filter(istVollerName))

    /// Vor- und Nachname, also mindestens zwei Wörter. Als Schuldner steht bei
    /// Kartenzahlungen mitunter „issuer", bei anderen nur ein Nachname.
    /// Ein einzelnes Wort als Kontoinhaber macht jeden
    /// Händler mit diesem Wort zur eigenen Seite.
    private static func istVollerName(_ name: String) -> Bool {
        name.split(whereSeparator: { $0.isWhitespace || $0 == "," }).count >= 2
    }

    private static let speicherschluessel = "ownParty.gelernteInhaber"

    /// Im Testlauf eine Wegwerf-Domain, dasselbe Muster wie `TransactionCategorizer.defaults`.
    nonisolated(unsafe) private static let speicher: UserDefaults = {
        let name = "simplebanking.tests.eigenepartei"
        if NSClassFromString("XCTestCase") != nil, let sandkasten = UserDefaults(suiteName: name) {
            sandkasten.removePersistentDomain(forName: name)
            return sandkasten
        }
        return .standard
    }()

    /// Trägt ein Konto ein. Mehrfachaufruf überschreibt — die Slot-Liste ist die Wahrheit.
    static func registrieren(slotId: String, iban: String?, inhaber: String?) {
        sperre.lock(); defer { sperre.unlock() }
        eintraege[slotId] = Eintrag(iban: normalisierteIban(iban), inhaber: normalisierterName(inhaber))
        aenderungen += 1
    }

    /// Ersetzt den gesamten Bestand — für den Aufruf beim Laden der Slots.
    static func ersetzen(_ konten: [(slotId: String, iban: String?, inhaber: String?)]) {
        sperre.lock(); defer { sperre.unlock() }
        eintraege = Dictionary(uniqueKeysWithValues: konten.map {
            ($0.slotId, Eintrag(iban: normalisierteIban($0.iban), inhaber: normalisierterName($0.inhaber)))
        })
        aenderungen += 1
    }

    static func leeren() {
        sperre.lock()
        eintraege = [:]
        gelernteInhaber = []
        gelernteBics = [:]
        aenderungen += 1
        sperre.unlock()
        // Nie unter der Sperre schreiben, siehe `lerneInhaber`.
        speicher.removeObject(forKey: speicherschluessel)
        speicher.removeObject(forKey: bicSchluessel)
    }

    /// BIC eines eigenen Kontos → dessen IBAN, gelernt aus eigenen Ausgaben, die beides
    /// tragen. Manche Banken (ING) liefern bei einem Eingang vom eigenen Girokonto nur
    /// Name und BIC, keine IBAN; ohne diese Zuordnung hieß der Übertrag „Unbekannt"
    /// (gemeldet am 27.11.2026). Schlüssel sind die ersten acht Zeichen: „WELADED1SIE"
    /// und „WELADED1XXX" bezeichnen dasselbe Institut.
    nonisolated(unsafe) private static var gelernteBics: [String: String] =
        (speicher.dictionary(forKey: bicSchluessel) as? [String: String]) ?? [:]
    private static let bicSchluessel = "ownParty.gelernteBics"

    private static func bicSchluessel(_ bic: String?) -> String? {
        guard let bic = bic?.filter({ !$0.isWhitespace }).uppercased(), bic.count >= 8 else { return nil }
        return String(bic.prefix(8))
    }

    /// Markiert eine BIC, hinter der mehrere eigene Konten stehen (sieben Konten bei
    /// derselben Sparkasse, 03.12.2026). Dort sagt die BIC nicht, welches Konto gemeint ist.
    private static let mehrdeutig = ""

    /// Die IBAN des eigenen Kontos zu dieser BIC, falls gelernt und eindeutig.
    static func eigeneIban(zuBic bic: String?) -> String? {
        guard let schluessel = bicSchluessel(bic) else { return nil }
        sperre.lock(); defer { sperre.unlock() }
        guard let iban = gelernteBics[schluessel], iban != mehrdeutig else { return nil }
        return iban
    }

    /// Lernt den Kontoinhaber aus einer eigenen **Ausgabe**: Dort sind wir der Debtor.
    ///
    /// Nur bei Ausgaben, und nur wenn die Debtor-IBAN zu einem eingetragenen Konto
    /// gehört. Beides zusammen schließt aus, dass ein fremder Zahler zum Kontoinhaber
    /// erklärt wird — der stünde bei einer Ausgabe nie auf dieser Seite.
    static func lerneInhaber(ausAusgabe betrag: Double, debtorName: String?, debtorIban: String?,
                             debtorBic: String? = nil) {
        guard betrag < 0, let iban = normalisierteIban(debtorIban) else { return }
        var bicsNeu: [String: String]? = nil
        var namenNeu: [String]? = nil
        sperre.lock()
        if eintraege.values.contains(where: { $0.iban == iban }) {
            if let bic = bicSchluessel(debtorBic) {
                // Einmal mehrdeutig, immer mehrdeutig. Bis 2.4.0 sprang der Eintrag bei
                // mehreren Konten derselben Bank mit jeder Buchung um und schrieb jedes Mal.
                let alt = gelernteBics[bic]
                let neu = (alt == nil || alt == iban) ? iban : mehrdeutig
                if alt != neu { gelernteBics[bic] = neu; bicsNeu = gelernteBics }
            }
            // Nur bei einem neuen Namen schreiben; das passiert einmal, nicht je Buchung.
            if let name = normalisierterName(debtorName), istVollerName(name),
               gelernteInhaber.insert(name).inserted {
                namenNeu = gelernteInhaber.sorted()
            }
            if bicsNeu != nil || namenNeu != nil { aenderungen += 1 }
        }
        sperre.unlock()
        // Erst nach `unlock` schreiben. `UserDefaults.set` benachrichtigt SwiftUI synchron,
        // und die Benachrichtigung wartet auf SwiftUIs Sperre. Hält der Hauptthread die,
        // während er beim Zeichnen der Umsatzliste `istEigeneSeite` fragt, warten beide
        // ewig aufeinander: App eingefroren, gemeldet am 03.12.2026 (Sample).
        // shortcut: zwei gleichzeitige Schreiber können einen älteren Stand speichern; der nächste Abruf lernt ihn neu.
        if let bicsNeu { speicher.set(bicsNeu, forKey: bicSchluessel) }
        if let namenNeu { speicher.set(namenNeu, forKey: speicherschluessel) }
    }

    /// Füllt das Register notfalls selbst aus den gespeicherten Slots.
    ///
    /// `MultibankingStore` spiegelt sie beim Laden hierher, aber eine
    /// Datenbank-Migration kann davor laufen — gemessen am 19.11.2026, trotz
    /// gegenteiliger Reihenfolge im Quelltext. Ein leeres Register beantwortet jede
    /// Frage mit „nein", und das fällt nirgends auf: Überträge blieben „Einkommen".
    static func sicherstellenGefuellt() {
        sperre.lock()
        let leer = eintraege.isEmpty
        sperre.unlock()
        guard leer else { return }
        ersetzen(MultibankingStore.gespeicherteSlots().map { ($0.id, $0.iban, $0.ownerName) })
    }

    /// Ist diese Partei in Wahrheit der Kontoinhaber selbst?
    ///
    /// Geprüft wird gegen **alle** eingetragenen Konten, nicht nur gegen `slotId`: Eine
    /// Umbuchung zwischen zwei eigenen Konten ist aus Sicht beider die eigene Seite, und
    /// der Slot einer Buchung ist beim Backfill nicht immer gesetzt.
    static func istEigeneSeite(name: String?, iban: String?, slotId: String) -> Bool {
        sperre.lock(); defer { sperre.unlock() }
        guard !eintraege.isEmpty else { return false }

        // Die IBAN ist das harte Kriterium — sie ist eindeutig, ein Name ist es nie.
        if let iban = normalisierteIban(iban), !iban.isEmpty,
           eintraege.values.contains(where: { $0.iban == iban }) {
            return true
        }

        // Name nur als zweite Instanz. `truncateName` kürzt eingehende Namen auf zwei
        // Wörter (YaxiService), deshalb wird auf beiden Seiten gleich gekürzt verglichen.
        guard let name = normalisierterName(name), !name.isEmpty else { return false }
        return eintraege.values.contains { $0.inhaber == name } || gelernteInhaber.contains(name)
    }

    // MARK: - Normalisierung

    private static func normalisierteIban(_ iban: String?) -> String? {
        guard let iban else { return nil }
        return iban.filter { !$0.isWhitespace }.uppercased()
    }

    /// Kleinschreibung, gestutzt auf die ersten zwei Wörter — dieselbe Kürzung, die
    /// `YaxiService.truncateName` auf ankommende Namen anwendet. Ohne sie verglichen wir
    /// „Erika Mustermann" mit „Erika Mustermann Dr." und fänden nichts.
    private static func normalisierterName(_ name: String?) -> String? {
        guard let name else { return nil }
        let woerter = name.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .prefix(2)
        return woerter.isEmpty ? nil : woerter.joined(separator: " ")
    }
}
