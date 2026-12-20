import Foundation
import GRDB

extension Notification.Name {
    static let haendlernamenGeaendert = Notification.Name("haendlernamenGeaendert")
}

extension TransactionsResponse.Transaction {
    /// Der Händlername, wie ihn die Bank schickt.
    var haendlerRoh: String { (creditor?.fullName ?? creditor?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private var letztlich: String? { creditor?.ultimate?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }

    /// Ältere Importe schreiben „Booked“ und „Pending“ groß.
    var istVorgemerkt: Bool { status?.lowercased() == "pending" }

    /// Nur Kartenkäufe mit einem belastbaren Merkmal (K01 bis K04). Ausschlüsse der Bank gehen jedem Kartenwort vor.
    var istKartenkauf: Bool {
        let code = bankTransactionCode ?? ""
        guard parsedAmount < 0, reversal != true, status?.lowercased() != "canceled", !hatMandat,
              !["/ICDT/", "/RCDT/", "/IDDT/", "/RDDT/", "/CWDL"].contains(where: code.contains) else { return false }
        var zeilen = (remittanceInformation ?? []) + [additionalInformation].compactMap(\.self)
        if code.contains("/CCRD/POSD") || code.contains("/CCRD/POSP") { zeilen.append(" Kartenzahlung") }
        let bunq = debtor?.bic?.uppercased().hasPrefix("BUNQ") == true
            || debtor?.iban?.filter { !$0.isWhitespace }.uppercased().dropFirst(4).hasPrefix("BUNQ") == true
        guard MerchantNames.isCardPurchase(raw: haendlerRoh, ultimate: letztlich, purpose: zeilen,
                                           bunqCard: bunq && (creditor?.iban ?? "").isEmpty) else { return false }
        let quelle = MerchantResolver.resolve(transaction: self, ohneNutzer: true).source
        return quelle != MerchantResolver.eigenesKontoQuelle && quelle != "cash_pattern"
    }

    private var hatMandat: Bool {
        let m = (mandateId ?? "").uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return !m.isEmpty && !["NOTPROVIDED", "NOTAVAILABLE", "NONREF", "NOTPRESENT", "UNKNOWN"].contains(m.filter(\.isLetter))
    }

    /// `nil` auch bei einem Kartenkauf, der nur den Zahlungsdienst nennt.
    var haendlertext: MerchantFragment? { istKartenkauf ? MerchantNames.fragment(raw: haendlerRoh, ultimate: letztlich) : nil }
}

/// Deine Händlernamen (Lastenheft V2.2). Sie liegen neben den Buchungen und ändern nur Anzeige und Suche:
/// Kategorie, Gruppierung, Abos, Fixkosten und Export bleiben, wie sie sind.
enum Haendlernamen {
    typealias Buchung = TransactionsResponse.Transaction

    /// Was für ein Konto vergeben ist.
    struct Stand: Equatable, Sendable {
        /// „Nur diese Buchung“, nach dem Schlüssel der Zeile.
        fileprivate(set) var einzeln: [String: String] = [:]
        /// Von diesen Buchungen gibt es mehrere gleiche. Schlüssel ohne den Zähler.
        fileprivate(set) var doppelt: Set<String> = []
        fileprivate(set) var gemerkt = MerchantMemory()
        /// Das Gemerkte ist nicht lesbar. Überschrieben wird es nie von selbst.
        fileprivate(set) var defekt = false

        private func unterscheidbar(_ id: String) -> Bool { !doppelt.contains(Haendlernamen.ohneZaehler(id)) }

        /// Eine Vormerkung ist nach der Buchung nicht wiederzuerkennen, zwei gleiche Buchungen nicht zu unterscheiden.
        func aenderbar(_ t: Buchung) -> Bool {
            guard let id = t.dbTxId, t.slotId != nil, !t.istVorgemerkt, t.bookingDate ?? t.valueDate != nil else { return false }
            return unterscheidbar(id) && t.istKartenkauf
        }

        /// Erst die Einzelkorrektur, dann deine bisherigen Regeln, dann das Gemerkte (E01 bis E04). `nil`: der Name der App.
        func name(_ t: Buchung) -> String? {
            guard let id = t.dbTxId, unterscheidbar(id) else { return nil }
            if let name = einzeln[id] { return name }
            guard !gemerkt.rules.isEmpty, let text = t.haendlertext, let name = gemerkt.name(for: text),
                  !["tx_override", "user_rule"].contains(MerchantResolver.resolve(transaction: t).source) else { return nil }
            return name
        }

        /// `merken`: für das Konto. Eine Einzelkorrektur an dieser Buchung zieht dann mit, sonst zeigte sie weiter den alten Namen.
        func geaendert(_ name: String, fuer t: Buchung, merken: Bool) -> Stand? {
            guard aenderbar(t), let id = t.dbTxId, case .success(let sauber) = MerchantNames.check(name) else { return nil }
            var neu = self
            if !merken { neu.einzeln[id] = sauber; return neu }
            let quelle = MerchantResolver.resolve(transaction: t).source
            guard !defekt, quelle != "user_rule", let text = t.haendlertext, neu.gemerkt.confirm(text, name: sauber) else { return nil }
            if einzeln[id] != nil || quelle == "tx_override" { neu.einzeln[id] = sauber }
            return neu
        }

        /// Gezählt wird, was sich wirklich ändert: dieselbe Rechnung wie bei der Anzeige, vorher und nachher.
        func reichweite(bis neu: Stand, fuer t: Buchung, in passende: [Buchung]) -> Reichweite {
            let anders = passende.filter {
                let app = MerchantResolver.anzeigeName($0)
                return (name($0) ?? app) != (neu.name($0) ?? app)
            }
            let diese = anders.contains { $0.dbTxId == t.dbTxId }
            return Reichweite(diese: diese, weitere: anders.count - (diese ? 1 : 0))
        }
    }

    struct Reichweite: Equatable, Sendable {
        let diese: Bool
        let weitere: Int
    }

    // MARK: - Lesen

    private static let sperre = NSLock()
    nonisolated(unsafe) private static var zwischenstand: [String: Stand] = [:]
    nonisolated(unsafe) private static var runde = 0

    /// Nach jeder Änderung an der Datenbank.
    static func verwerfen() {
        sperre.withLock {
            runde &+= 1
            zwischenstand = [:]
        }
    }

    static func stand(_ konto: String) -> Stand {
        let (da, alteRunde) = sperre.withLock { (zwischenstand[konto], runde) }
        if let da { return da }
        do {
            try TransactionsDatabase.migrate()
            let neu = try TransactionsDatabase.makeQueue().read { try lesen($0, konto) }
            sperre.withLock { if runde == alteRunde { zwischenstand[konto] = neu } }
            return neu
        } catch {
            AppLogger.log("Händlernamen nicht gelesen: \(error.localizedDescription)", category: "Database", level: "WARN")
            return Stand()
        }
    }

    /// `nil`: Es gilt der Name der App.
    static func name(_ t: Buchung) -> String? {
        guard let konto = t.slotId, t.dbTxId != nil else { return nil }
        return stand(konto).name(t)
    }

    private static func ohneZaehler(_ id: String) -> String { String(id.prefix { $0 != "#" }) }

    private static func lesen(_ db: Database, _ konto: String) throws -> Stand {
        var s = Stand()
        for r in try Row.fetchAll(db, sql: "SELECT tx_id, own_name FROM transactions WHERE slot_id = ? AND own_name IS NOT NULL",
                                  arguments: [konto]) { s.einzeln[r["tx_id"]] = r["own_name"] }
        s.doppelt = Set(try String.fetchAll(db, sql: "SELECT tx_id FROM transactions WHERE slot_id = ? AND instr(tx_id, '#') > 0",
                                            arguments: [konto]).map(ohneZaehler))
        if let daten = try Data.fetchOne(db, sql: "SELECT content FROM merchant_names WHERE slot_id = ?", arguments: [konto]) {
            if let m = try? JSONDecoder().decode(MerchantMemory.self, from: daten) { s.gemerkt = m } else { s.defekt = true }
        }
        return s
    }

    /// Alle Buchungen des Kontos mit demselben Banktext. Liest das ganze Konto, also nicht auf dem Hauptthread.
    static func passende(_ t: Buchung) throws -> [Buchung] {
        try TransactionsDatabase.makeQueue().read { try passende($0, t) }
    }

    private static func passende(_ db: Database, _ t: Buchung) throws -> [Buchung] {
        guard let konto = t.slotId, let schluessel = t.haendlertext?.key else { return [] }
        let zeilen = try Row.fetchCursor(db, sql: "SELECT tx_id, raw_json FROM transactions WHERE slot_id = ? AND betrag < 0", arguments: [konto])
        return try Array(zeilen.compactMap { zeile -> Buchung? in
            let json: String = zeile["raw_json"]
            guard var b = try? JSONDecoder().decode(Buchung.self, from: Data(json.utf8)) else { return nil }
            (b.slotId, b.dbTxId) = (konto, zeile["tx_id"])
            return b.haendlertext?.key == schluessel ? b : nil
        })
    }

    // MARK: - Ändern

    enum Ergebnis: Sendable { case gespeichert, reichweiteGeaendert, voll, fehler }

    /// `bestaetigt`: die Reichweite, die beim Klicken zu sehen war. `nil` heißt nur diese Buchung.
    static func speichern(_ name: String, fuer t: Buchung, bestaetigt: Reichweite?) -> Ergebnis {
        guard let konto = t.slotId else { return .fehler }
        return schreiben(konto) { db, stand in
            guard let neu = stand.geaendert(name, fuer: t, merken: bestaetigt != nil) else {
                return bestaetigt != nil && stand.gemerkt.isFull ? .voll : .fehler
            }
            if let bestaetigt, stand.reichweite(bis: neu, fuer: t, in: try passende(db, t)) != bestaetigt { return .reichweiteGeaendert }
            stand = neu
            return .gespeichert
        }
    }

    /// Danach gilt wieder das Gemerkte oder der Name der App.
    static func zuruecknehmen(_ t: Buchung) -> Bool {
        guard let konto = t.slotId, let id = t.dbTxId else { return false }
        return schreiben(konto) { _, stand in
            stand.einzeln[id] = nil
            return .gespeichert
        } == .gespeichert
    }

    /// Ohne Schlüssel alles Gemerkte des Kontos, auch Unlesbares. Einzelkorrekturen bleiben.
    static func vergessen(_ schluessel: String? = nil, konto: String) -> Bool {
        schreiben(konto) { _, stand in
            if let schluessel { stand.gemerkt.forget(key: schluessel) } else { (stand.gemerkt, stand.defekt) = (.init(), false) }
            return .gespeichert
        } == .gespeichert
    }

    /// Liest frisch, ändert und schreibt in einem Zug. Bei einem Fehler bleibt alles, wie es war.
    private static func schreiben(_ konto: String, _ aendern: (Database, inout Stand) throws -> Ergebnis) -> Ergebnis {
        struct Abbruch: Error {}
        do {
            let ergebnis = try TransactionsDatabase.makeQueue().write { db in
                let alt = try lesen(db, konto)
                var neu = alt
                let ergebnis = try aendern(db, &neu)
                guard ergebnis == .gespeichert else { return ergebnis }
                for id in Set(alt.einzeln.keys).union(neu.einzeln.keys) where alt.einzeln[id] != neu.einzeln[id] {
                    try db.execute(sql: "UPDATE transactions SET own_name = ? WHERE slot_id = ? AND tx_id = ?",
                                   arguments: [neu.einzeln[id], konto, id])
                    // Die Buchung ist inzwischen weg.
                    guard db.changesCount == 1 else { throw Abbruch() }
                }
                guard neu.gemerkt != alt.gemerkt || neu.defekt != alt.defekt else { return ergebnis }
                if neu.gemerkt.isEmpty {
                    try db.execute(sql: "DELETE FROM merchant_names WHERE slot_id = ?", arguments: [konto])
                } else {
                    try db.execute(sql: "INSERT OR REPLACE INTO merchant_names (slot_id, content) VALUES (?, ?)",
                                   arguments: [konto, try JSONEncoder().encode(neu.gemerkt)])
                }
                return ergebnis
            }
            verwerfen()
            if ergebnis == .gespeichert {
                Task { @MainActor in NotificationCenter.default.post(name: .haendlernamenGeaendert, object: nil) }
            }
            return ergebnis
        } catch {
            AppLogger.log("Händlername nicht gespeichert: \(type(of: error))", category: "Database", level: "ERROR")
            return .fehler
        }
    }

    // MARK: - Für den Editor

    struct Lage: Equatable {
        let name: String
        let bank: String
        let text: MerchantFragment?
        /// Diese eine Buchung ist hier umbenannt.
        let einzeln: Bool
        /// So hieße die Buchung ohne die Einzelkorrektur.
        let danach: String
        /// Ohne Einzelkorrektur und ohne Gemerktes.
        let standard: String
        /// Für den Text gemerkt, auch wenn etwas anderes davorsteht.
        let regel: String?
        /// Eine eigene Regel aus „Regeln verwalten“ trifft. Sie geht dem Gemerkten vor.
        let eigeneRegel: Bool
        let aenderbar: Bool
        let merkbar: Bool
        let defekt: Bool
    }

    /// Nur Kartenzahlungen aus der Datenbank haben eine.
    static func lage(_ t: Buchung) -> Lage? {
        guard let konto = t.slotId, let id = t.dbTxId, t.istKartenkauf else { return nil }
        let s = stand(konto), text = t.haendlertext, standard = MerchantResolver.anzeigeName(t)
        var ohne = s
        ohne.einzeln[id] = nil
        let danach = ohne.name(t) ?? standard, name = s.name(t)
        let eigeneRegel = MerchantResolver.resolve(transaction: t).source == "user_rule", aenderbar = s.aenderbar(t)
        return Lage(name: name ?? standard, bank: t.haendlerRoh.nilIfEmpty ?? t.creditor?.ultimate ?? "", text: text,
                    einzeln: name != nil && s.einzeln[id] != nil, danach: danach, standard: standard,
                    regel: text.flatMap(s.gemerkt.name), eigeneRegel: eigeneRegel, aenderbar: aenderbar,
                    merkbar: aenderbar && !s.defekt && !eigeneRegel && text?.reusable == true, defekt: s.defekt)
    }
}
