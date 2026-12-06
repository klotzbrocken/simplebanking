import Foundation

/// Meldet Lastschriften von Gläubigern, die bei diesem Konto noch nie abgebucht haben.
///
/// Anlass: Datenlecks, bei denen Name, Anschrift und IBAN abfließen (Dezember 2026).
/// Damit lässt sich eine fremde Lastschrift einreichen, und die fällt nur auf, wenn man
/// die Umsätze liest. Die Karte „Neue Lastschrift" in der Umsatzliste sieht man erst
/// beim Öffnen, und der Push bei neuen Buchungen meldet nur die neueste eines Abrufs.
///
/// Erkannt wird ein Gläubiger an der **Gläubiger-ID**, sonst an IBAN, sonst am Namen.
/// Die IBAN allein reicht nicht: Wer über einen Zahlungsdienstleister einzieht, bucht
/// über dessen IBAN ab, und die kennt die App oft schon. Gemessen am 05.12.2026 liefert
/// eine Sparkasse die ID bei 90 % der Lastschriften, andere Banken selten oder nie.
///
/// shortcut: Zahlungsdienstleister wie PayPal ziehen alles über eine Gläubiger-ID ein; eine fremde Lastschrift über PayPal bleibt unbemerkt. Ändern, wenn sich das als Betrugsweg zeigt.
@MainActor
enum Lastschriftwaechter {

    /// Was je Konto gemerkt wird.
    struct Zustand: Codable, Equatable {
        /// Gläubigerschlüssel, die schon einmal abgebucht haben.
        var bekannt: Set<String> = []
        /// Fingerprints bereits geprüfter Lastschriften, neueste zuletzt.
        var gesehen: [String] = []
    }

    struct Meldung: Equatable {
        let buchung: TransactionsResponse.Transaction
        /// `true`: Gläubiger hat noch nie abgebucht. `false`: bekannt, gemeldet nur im
        /// Wachsam-Modus.
        let fremd: Bool
    }

    // MARK: - Erkennung (rein)

    /// Ist das eine Lastschrift, die ein anderer eingereicht hat?
    ///
    /// Kartenzahlungen laufen bei Sparkasse und Volksbank ebenfalls als Lastschrift
    /// (`SWIFT:DDT;GVC:106`, „CGDD"), sind aber selbst ausgelöst und bleiben draußen.
    static func istLastschrift(_ tx: TransactionsResponse.Transaction) -> Bool {
        guard tx.parsedAmount < 0 else { return false }
        let text = ((tx.additionalInformation ?? "") + " " + (tx.bankTransactionCode ?? "")).uppercased()
        for karte in ["GVC:106", "CGDD", "KARTE", "BARGELD"] where text.contains(karte) { return false }
        if tx.creditorId?.isEmpty == false || tx.mandateId?.isEmpty == false { return true }
        return ["RDDT", "GVC:104", "GVC:105", "LASTSCHRIFT"].contains { text.contains($0) }
    }

    /// Wer da abbucht: Gläubiger-ID, sonst IBAN, sonst Name.
    static func glaeubiger(_ tx: TransactionsResponse.Transaction) -> String? {
        func sauber(_ s: String?) -> String? {
            let t = (s ?? "").filter { !$0.isWhitespace }.uppercased()
            return t.isEmpty ? nil : t
        }
        if let id = sauber(tx.creditorId) { return "id:" + id }
        if let iban = sauber(tx.creditor?.iban) { return "iban:" + iban }
        if let name = sauber(tx.creditor?.name) { return "name:" + name }
        return nil
    }

    /// Prüft die Buchungen eines Abrufs gegen den Zustand eines Kontos.
    ///
    /// Ohne Zustand (erster Lauf, neues Konto) wird alles still als bekannt übernommen.
    /// Lastschriften, die älter als 14 Tage sind, wenn sie zum ersten Mal auftauchen
    /// (längerer Abrufzeitraum, Import), meldet er ebenfalls nicht: Die wären keine
    /// Warnung mehr, sondern Lärm.
    static func pruefen(_ buchungen: [TransactionsResponse.Transaction], zustand: inout Zustand?,
                        wachsam: Bool, heute: Date = Date()) -> [Meldung] {
        let lastschriften = buchungen.filter { istLastschrift($0) && $0.status != "pending" }
        guard var z = zustand else {
            zustand = Zustand(bekannt: Set(lastschriften.compactMap(glaeubiger)),
                              gesehen: lastschriften.map(TransactionRecord.fingerprint(for:)))
            return []
        }
        let grenze = Calendar.current.date(byAdding: .day, value: -14, to: heute) ?? heute
        var gesehen = Set(z.gesehen)
        var meldungen: [Meldung] = []
        // Älteste zuerst, damit zwei Abbuchungen desselben neuen Gläubigers nur einmal als fremd gelten.
        for tx in lastschriften.sorted(by: { ($0.bookingDate ?? "") < ($1.bookingDate ?? "") }) {
            let fp = TransactionRecord.fingerprint(for: tx)
            guard gesehen.insert(fp).inserted else { continue }
            z.gesehen.append(fp)
            let schluessel = glaeubiger(tx)
            let fremd = schluessel.map { !z.bekannt.contains($0) } ?? true
            if let schluessel { z.bekannt.insert(schluessel) }
            let frisch = (tx.bookingDate.flatMap(datum) ?? heute) >= grenze
            if frisch && (fremd || wachsam) { meldungen.append(Meldung(buchung: tx, fremd: fremd)) }
        }
        if z.gesehen.count > 2000 { z.gesehen.removeFirst(z.gesehen.count - 2000) }
        zustand = z
        return meldungen
    }

    /// Bis wann man eine SEPA-Basislastschrift ohne Begründung zurückgeben kann: 8 Wochen.
    static func rueckgabeBis(_ tx: TransactionsResponse.Transaction) -> Date? {
        guard let d = tx.bookingDate.flatMap(datum) else { return nil }
        return Calendar.current.date(byAdding: .day, value: 56, to: d)
    }

    static func datum(_ iso: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(iso.prefix(10)))
    }

    // MARK: - Gläubigerliste (rein)

    struct Glaeubiger: Identifiable, Equatable {
        let id: String          // Gläubigerschlüssel
        let name: String
        let glaeubigerId: String?
        let anzahl: Int
        let letzte: TransactionsResponse.Transaction
    }

    /// Alle, die abgebucht haben, je Gläubiger zusammengefasst, neueste Abbuchung zuerst.
    static func liste(_ buchungen: [TransactionsResponse.Transaction],
                      name: (TransactionsResponse.Transaction) -> String) -> [Glaeubiger] {
        let gruppen = Dictionary(grouping: buchungen.filter(istLastschrift), by: { glaeubiger($0) ?? "?" })
        return gruppen.map { schluessel, txs in
            let sortiert = txs.sorted { ($0.bookingDate ?? "") > ($1.bookingDate ?? "") }
            let letzte = sortiert[0]
            return Glaeubiger(id: schluessel, name: name(letzte), glaeubigerId: letzte.creditorId,
                              anzahl: txs.count, letzte: letzte)
        }.sorted { ($0.letzte.bookingDate ?? "") > ($1.letzte.bookingDate ?? "") }
    }

    // MARK: - Gespeichertes

    static let aktivSchluessel = "lastschriftWaechter"
    private static let zustandSchluessel = "lastschriftWaechter.zustand"
    private static let wachsamSchluessel = "lastschriftWaechter.wachsamBis"
    private static let geprueftSchluessel = "lastschriftWaechter.geprueft"

    /// Standardmäßig an: Es meldet sich nur, wenn jemand Neues abbucht.
    static var aktiv: Bool {
        UserDefaults.standard.object(forKey: aktivSchluessel) as? Bool ?? true
    }

    /// Wachsam-Modus: Solange gesetzt, meldet jede Lastschrift, auch von Bekannten.
    static var wachsamBis: Date? {
        get {
            guard let d = UserDefaults.standard.object(forKey: wachsamSchluessel) as? Date, d > Date() else { return nil }
            return d
        }
        set { UserDefaults.standard.set(newValue, forKey: wachsamSchluessel) }
    }

    /// Gläubiger, die der Nutzer in der Liste mit „kenne ich" abgehakt hat.
    static var geprueft: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: geprueftSchluessel) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: geprueftSchluessel) }
    }

    /// Prüft einen Abruf und speichert den neuen Stand. Gibt zurück, was zu melden ist.
    static func abrufPruefen(_ buchungen: [TransactionsResponse.Transaction], slotId: String) -> [Meldung] {
        var alle = (UserDefaults.standard.data(forKey: zustandSchluessel))
            .flatMap { try? JSONDecoder().decode([String: Zustand].self, from: $0) } ?? [:]
        var meldungen: [Meldung] = []
        // Im Modus „Alle Konten" tragen die Buchungen ihr Konto selbst.
        for (slot, txs) in Dictionary(grouping: buchungen, by: { $0.slotId ?? slotId }) {
            var z = alle[slot]
            meldungen += pruefen(txs, zustand: &z, wachsam: wachsamBis != nil)
            alle[slot] = z
        }
        if let daten = try? JSONEncoder().encode(alle) {
            UserDefaults.standard.set(daten, forKey: zustandSchluessel)
        }
        return aktiv ? meldungen : []
    }
}
