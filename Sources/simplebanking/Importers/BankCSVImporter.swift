import Foundation

/// Liest die CSV-Exporte deutscher Banken.
///
/// **Warum überhaupt, wo es doch eine Schnittstelle gibt:** PSD2 liefert rund 90 Tage.
/// Die Exporte der Banken reichen Jahre zurück — gemessen an vier echten Dateien:
/// Sparkasse 27 Monate, C24 29, bunq 97, Commerzbank 11. Wer die App neu einrichtet,
/// sieht sonst drei Monate und muss warten, bis eine Auswertung etwas taugt.
///
/// **Jede Bank schreibt etwas anderes.** Nicht nur andere Spalten: andere Trennzeichen,
/// andere Kodierung, andere Datumsformate, und dieselbe Information mal als Spalte, mal
/// in einen Textblock gequetscht. Das Format wird deshalb an der **Kopfzeile** erkannt
/// und nicht am Dateinamen; der sagt bei zwei der vier Banken gar nichts.
///
/// **Was bewusst nicht übernommen wird: die Kategorie der Bank.** Sie steht in zwei der
/// Formate, aber sie ist unzuverlässig (dieselbe wiederkehrende Buchung bekam bei einer
/// Bank über sechs Monate drei verschiedene Kategorien) und sie kommt über die
/// Schnittstelle nie — eine importierte Historie trüge sie, alles Neue nicht. Zwei
/// Quellen für dasselbe Feld laufen garantiert auseinander.
enum BankCSVImporter {

    // MARK: - Formate

    enum Format: String, CaseIterable {
        /// Sparkasse, „CSV-CAMT": 18 Spalten, Mandat und Gläubiger-ID als eigene Felder.
        case sparkasseCamt
        /// Sparkasse, „CSV-MT940": 11 Spalten, alles Strukturierte im Verwendungszweck
        /// (`EREF+`, `MREF+`, `CRED+`, `SVWZ+`, `ABWA+`).
        case sparkasseMT940
        case c24
        case bunq
        case commerzbank

        var anzeigename: String {
            switch self {
            case .sparkasseCamt:  return "Sparkasse (CSV-CAMT)"
            case .sparkasseMT940: return "Sparkasse (CSV-MT940)"
            case .c24:            return "C24"
            case .bunq:           return "bunq"
            case .commerzbank:    return "Commerzbank"
            }
        }

        var trenner: Character { self == .c24 ? "," : ";" }
    }

    /// Erkennt das Format an der Kopfzeile.
    ///
    /// Geprüft werden **mehrere** Spaltennamen je Format, nicht einer: „Buchungstag"
    /// allein tragen drei der fünf.
    static func erkenneFormat(kopfzeile: String) -> Format? {
        let k = kopfzeile.replacingOccurrences(of: "\"", with: "").lowercased()
        func hat(_ teile: String...) -> Bool { teile.allSatisfy { k.contains($0) } }

        if hat("auftragskonto", "mandatsreferenz", "glaeubiger id") { return .sparkasseCamt }
        if hat("auftragskonto", "buchungstag", "blz")               { return .sparkasseMT940 }
        if hat("transaktionstyp", "karteneinsatz")                  { return .c24 }
        if hat("interest date", "counterparty")                     { return .bunq }
        if hat("umsatzart", "iban kontoinhaber")                    { return .commerzbank }
        return nil
    }

    // MARK: - Ergebnis

    struct Gelesen {
        let format: Format
        let transaktionen: [TransactionsResponse.Transaction]
        let warnungen: [String]
        /// Das Konto, zu dem die Datei gehört — IBAN oder blanke Kontonummer.
        ///
        /// Vier der fünf Formate nennen es, C24 führt nur die Kontonummer. `nil` heißt
        /// „steht nicht in der Datei", nicht „passt nicht".
        let dateiKonto: String?
    }

    /// Gehört die Datei zu diesem Konto?
    enum Kontopruefung: Equatable {
        case passt
        /// Die Datei nennt kein Konto, oder der Slot hat keine IBAN. Kein Einwand,
        /// aber auch keine Bestätigung.
        case nichtPruefbar
        case anderesKonto(datei: String, slot: String)
    }

    /// Vergleicht das Konto aus der Datei mit dem des Slots.
    ///
    /// **Warum das sein muss:** Der Import schreibt in den Slot, der gerade gewählt ist,
    /// und die Datei sagt von sich aus nichts dazu. Wer den Sparkassen-Export in das
    /// C24-Konto lädt, bekommt 3.686 fremde Buchungen, und heraus kommen sie nur noch
    /// über die Datenbank.
    ///
    /// C24 schreibt statt der IBAN die blanke Kontonummer („7929453801"). Die steckt in
    /// der IBAN des Kontos, also zählt auch das Ende als Treffer — besser als die
    /// Prüfung ganz aufzugeben.
    static func pruefeKonto(dateiKonto: String?, slotIban: String?) -> Kontopruefung {
        func sauber(_ w: String?) -> String? {
            let x = (w ?? "").filter { !$0.isWhitespace }.uppercased()
            return x.isEmpty ? nil : x
        }
        guard let datei = sauber(dateiKonto), let slot = sauber(slotIban) else {
            return .nichtPruefbar
        }
        if datei == slot || slot.hasSuffix(datei) || datei.hasSuffix(slot) { return .passt }
        return .anderesKonto(datei: datei, slot: slot)
    }

    /// IBAN gekürzt für Meldungen: Anfang und Ende, Mitte als Punkte.
    static func gekuerzt(_ iban: String) -> String {
        guard iban.count > 12 else { return iban }
        return "\(iban.prefix(8))…\(iban.suffix(4))"
    }

    // MARK: - Lesen

    /// Liest den Dateiinhalt. Rein, damit es ohne Oberfläche prüfbar bleibt.
    static func parse(text roh: String) throws -> Gelesen {
        // Commerzbank mischt CRLF und CR in derselben Datei.
        let text = roh
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let zeilen = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard let kopf = zeilen.first else {
            throw ImportError.parseFailed(localized("Die Datei ist leer.", "The file is empty."))
        }
        guard let format = erkenneFormat(kopfzeile: kopf) else {
            throw ImportError.parseFailed(localized(
                "Dieses CSV-Format kenne ich nicht. Unterstützt werden: "
                    + Format.allCases.map(\.anzeigename).joined(separator: ", ") + ".",
                "Unknown CSV format. Supported: "
                    + Format.allCases.map(\.anzeigename).joined(separator: ", ") + "."))
        }

        let spalten = felder(kopf, trenner: format.trenner).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        var transaktionen: [TransactionsResponse.Transaction] = []
        var warnungen: [String] = []
        var dateiKonto: String? = nil

        for (nummer, zeile) in zeilen.dropFirst().enumerated() {
            let werte = felder(zeile, trenner: format.trenner)
            guard werte.count >= spalten.count - 2 else { continue }  // Leer- oder Fußzeile
            var zeileMap: [String: String] = [:]
            for (i, name) in spalten.enumerated() where i < werte.count {
                zeileMap[name] = werte[i].trimmingCharacters(in: .whitespaces)
            }
            if dateiKonto == nil {
                for name in ["auftragskonto", "iban kontoinhaber", "account", "kontonummer"] {
                    if let w = zeileMap[name], !w.isEmpty { dateiKonto = w; break }
                }
            }
            do {
                if let tx = try buchung(aus: zeileMap, format: format) {
                    transaktionen.append(tx)
                }
            } catch {
                // Eine unlesbare Zeile ist kein Grund, die Datei wegzuwerfen.
                warnungen.append(localized(
                    "Zeile \(nummer + 2) übersprungen: \(error.localizedDescription)",
                    "Line \(nummer + 2) skipped: \(error.localizedDescription)"))
            }
        }
        return Gelesen(format: format, transaktionen: transaktionen,
                       warnungen: warnungen, dateiKonto: dateiKonto)
    }

    // MARK: - Eine Zeile

    private static func buchung(aus z: [String: String], format: Format)
    throws -> TransactionsResponse.Transaction? {
        func f(_ namen: String...) -> String? {
            for n in namen {
                if let w = z[n.lowercased()], !w.isEmpty { return w }
            }
            return nil
        }

        let betragRoh: String?
        let buchungstag: String?
        var wertstellung: String?
        var zweck: String?
        var buchungstext: String?
        var gegenName: String?
        var gegenIban: String?
        var gegenBic: String?
        var eigeneIban: String?
        var mandat: String?
        var glaeubiger: String?
        var endToEnd: String?
        var ultimate: String?
        var waehrung = "EUR"

        switch format {
        case .sparkasseCamt:
            betragRoh    = f("betrag")
            buchungstag  = f("buchungstag")
            wertstellung = f("valutadatum")
            zweck        = f("verwendungszweck")
            buchungstext = f("buchungstext")
            gegenName    = f("beguenstigter/zahlungspflichtiger")
            gegenIban    = f("kontonummer/iban")
            gegenBic     = f("bic (swift-code)")
            eigeneIban   = f("auftragskonto")
            mandat       = f("mandatsreferenz")
            glaeubiger   = f("glaeubiger id")
            endToEnd     = f("kundenreferenz (end-to-end)")
            waehrung     = f("waehrung") ?? "EUR"

        case .sparkasseMT940:
            betragRoh    = f("betrag")
            buchungstag  = f("buchungstag")
            wertstellung = f("valutadatum")
            buchungstext = f("buchungstext")
            gegenName    = f("beguenstigter/zahlungspflichtiger")
            gegenIban    = f("kontonummer")
            eigeneIban   = f("auftragskonto")
            waehrung     = f("waehrung") ?? "EUR"
            // Hier steckt alles in einem Feld, mit Präfixen getrennt.
            let block = f("verwendungszweck") ?? ""
            zweck      = teil(block, "SVWZ+") ?? block
            endToEnd   = teil(block, "EREF+")
            mandat     = teil(block, "MREF+")
            glaeubiger = teil(block, "CRED+")
            ultimate   = teil(block, "ABWA+")

        case .c24:
            betragRoh    = f("betrag")
            buchungstag  = f("buchungsdatum")
            zweck        = f("verwendungszweck") ?? f("beschreibung")
            buchungstext = f("transaktionstyp")
            gegenName    = f("zahlungsempfänger")
            gegenIban    = f("iban")
            gegenBic     = f("bic")
            // Der Zeitpunkt der Kartenzahlung steht in einer eigenen Spalte. Er gehört
            // zum Verwendungszweck, sonst geht er beim Speichern verloren.
            if let einsatz = f("karteneinsatz") {
                zweck = [zweck, einsatz].compactMap { $0 }.joined(separator: " ")
            }

        case .bunq:
            betragRoh    = f("amount")
            buchungstag  = f("date")
            wertstellung = f("interest date")
            zweck        = f("description")
            gegenName    = f("name")
            gegenIban    = f("counterparty")
            eigeneIban   = f("account")

        case .commerzbank:
            betragRoh    = f("betrag")
            buchungstag  = f("buchungstag")
            wertstellung = f("wertstellung")
            zweck        = f("verwendungszweck")
            buchungstext = f("umsatzart")
            eigeneIban   = f("iban kontoinhaber")
            waehrung     = f("währung") ?? "EUR"
            // Die Gegenseite steht in zwei Spalten, je nach Richtung gefüllt.
            gegenName    = f("empfänger") ?? f("sender")
            // Mandat, Gläubiger und Referenz stecken im Buchungstext, nicht in Spalten.
            let block = f("buchungstext") ?? ""
            mandat     = hinterLabel(block, "Mandatsref:")
            glaeubiger = hinterLabel(block, "Gläubiger-ID:")
            endToEnd   = hinterLabel(block, "End-to-End-Ref.:")
        }

        guard let betragRoh, let betrag = betrag(betragRoh),
              let buchungstag, let datum = datum(buchungstag)
        else { return nil }

        // Die Gegenseite hängt am Vorzeichen: Bei einer Ausgabe sind wir der Zahler,
        // die Gegenseite ist der Empfänger. Die Exporte führen sie in **einer** Spalte.
        let gegenseite = TransactionsResponse.Party(
            name: YaxiService.truncateName(gegenName),
            fullName: gegenName,
            iban: gegenIban,
            bic: gegenBic,
            ultimate: ultimate)
        let eigene = eigeneIban.map {
            TransactionsResponse.Party(name: nil, fullName: nil, iban: $0, bic: nil)
        }
        let hatGegenseite = gegenName != nil || gegenIban != nil

        return TransactionsResponse.Transaction(
            bookingDate: datum,
            valueDate: wertstellung.flatMap(datum(_:)) ?? datum,
            status: "booked",
            endToEndId: endToEnd,
            amount: TransactionsResponse.Amount(
                currency: waehrung.isEmpty ? "EUR" : waehrung,
                amount: String(format: "%.2f", betrag).replacingOccurrences(of: ".", with: ",")),
            creditor: betrag < 0 ? (hatGegenseite ? gegenseite : nil) : eigene,
            debtor:   betrag < 0 ? eigene : (hatGegenseite ? gegenseite : nil),
            remittanceInformation: zweck.map { [$0] },
            additionalInformation: buchungstext,
            purposeCode: nil,
            mandateId: mandat,
            creditorId: glaeubiger)
    }

    // MARK: - Werkzeug

    /// Zerlegt eine CSV-Zeile und achtet dabei auf Anführungszeichen.
    ///
    /// Ein Verwendungszweck enthält Semikolons und Kommata; ein blankes `split` zerlegt
    /// genau an diesen Stellen eine Zeile in zu viele Felder, und alles danach rutscht
    /// in die falsche Spalte.
    static func felder(_ zeile: String, trenner: Character) -> [String] {
        var ergebnis: [String] = []
        var aktuell = ""
        var inAnfuehrung = false
        let zeichen = Array(zeile)
        var i = 0
        while i < zeichen.count {
            let c = zeichen[i]
            if c == "\"" {
                // Doppeltes Anführungszeichen innerhalb eines Feldes ist ein echtes.
                if inAnfuehrung, i + 1 < zeichen.count, zeichen[i + 1] == "\"" {
                    aktuell.append("\""); i += 2; continue
                }
                inAnfuehrung.toggle()
            } else if c == trenner, !inAnfuehrung {
                ergebnis.append(aktuell); aktuell = ""
            } else {
                aktuell.append(c)
            }
            i += 1
        }
        ergebnis.append(aktuell)
        return ergebnis
    }

    /// Der Wert hinter einem MT940-Präfix, bis zum nächsten Präfix.
    ///
    /// Die Präfixe stehen ohne Trennzeichen hintereinander:
    /// `EREF+1234MREF+ABCCRED+DE98ZZZSVWZ+Rechnung 7`.
    static func teil(_ block: String, _ praefix: String) -> String? {
        guard let start = block.range(of: praefix) else { return nil }
        let rest = block[start.upperBound...]
        let naechste = ["EREF+", "MREF+", "CRED+", "SVWZ+", "ABWA+", "KREF+", "DEBT+", "COAM+", "OAMT+"]
            .compactMap { rest.range(of: $0)?.lowerBound }
            .min()
        let wert = String(rest[rest.startIndex..<(naechste ?? rest.endIndex)])
        let sauber = wert.trimmingCharacters(in: .whitespacesAndNewlines)
        return sauber.isEmpty ? nil : sauber
    }

    /// Der Wert hinter einem ausgeschriebenen Label, bis zum nächsten Label oder Ende.
    ///
    /// Commerzbank schreibt `Mandatsref: J9K8 Gläubiger-ID: NL48ZZZ…` in einen Fließtext.
    static func hinterLabel(_ block: String, _ label: String) -> String? {
        guard let start = block.range(of: label) else { return nil }
        let rest = block[start.upperBound...].trimmingCharacters(in: .whitespaces)
        let wert = rest.split(separator: " ", maxSplits: 1).first.map(String.init) ?? rest
        let sauber = wert.trimmingCharacters(in: .whitespacesAndNewlines)
        return sauber.isEmpty || sauber == "NOTPROVIDED" ? nil : sauber
    }

    /// Deutscher Betrag, auch mit Währungszeichen und Tausenderpunkt.
    static func betrag(_ roh: String) -> Double? {
        let gefiltert = roh
            .replacingOccurrences(of: "€", with: "")
            .replacingOccurrences(of: "\u{00a0}", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !gefiltert.isEmpty else { return nil }
        // Ein Punkt ist nur dann ein Dezimaltrenner, wenn es kein Komma gibt (bunq
        // schreibt „200,00", andere Quellen „200.00").
        let normalisiert = gefiltert.contains(",")
            ? gefiltert.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            : gefiltert
        return Double(normalisiert)
    }

    /// Datum in die Speicherform `yyyy-MM-dd`.
    ///
    /// Die **Form** entscheidet, nicht die Reihenfolge der Versuche. `DateFormatter` ist
    /// nachsichtiger, als man denkt: Mit dem Muster `yyyy-MM-dd` liest er „18.11.26"
    /// klaglos als das Jahr 18 — und schreibt dann „0018-11-26" in die Datenbank, wo es
    /// jede Auswertung aus dem Fenster wirft. Also erst nach dem Trennzeichen sortieren
    /// und dann genau ein Muster anwenden.
    static func datum(_ roh: String) -> String? {
        let wert = roh.trimmingCharacters(in: .whitespaces)
        guard !wert.isEmpty else { return nil }

        let muster: String
        if wert.contains("-") {
            muster = "yyyy-MM-dd"
        } else if wert.contains(".") {
            // „18.11.26" gegen „16.11.2026": der letzte Teil sagt es.
            let teile = wert.split(separator: ".")
            guard teile.count == 3 else { return nil }
            muster = teile[2].count == 4 ? "dd.MM.yyyy" : "dd.MM.yy"
        } else {
            return nil
        }

        let ein = DateFormatter()
        ein.locale = Locale(identifier: "en_US_POSIX")
        ein.timeZone = TimeZone(identifier: "Europe/Berlin")
        ein.dateFormat = muster
        ein.isLenient = false
        guard let d = ein.date(from: wert) else { return nil }

        let aus = DateFormatter()
        aus.locale = ein.locale
        aus.timeZone = ein.timeZone
        aus.dateFormat = "yyyy-MM-dd"
        return aus.string(from: d)
    }

    /// Text aus den Rohdaten. UTF-8 zuerst, dann die westeuropäische Kodierung —
    /// die Sparkasse liefert ihre Exporte in ISO-8859-1, und als UTF-8 gelesen
    /// zerfallen daran alle Umlaute.
    static func text(aus daten: Data) -> String? {
        if let s = String(data: daten, encoding: .utf8) {
            return s.hasPrefix("\u{feff}") ? String(s.dropFirst()) : s
        }
        return String(data: daten, encoding: .isoLatin1)
    }

    /// Dieselbe Hilfsfunktion wie in den anderen Importern — bewusst je Importer
    /// eigen, sie ist drei Zeilen und spart keinen Namen ein.
    private static func localized(_ de: String, _ en: String) -> String {
        L10n.t(de, en)
    }

    // MARK: - Datei

    @MainActor
    static func importFile(url: URL, slotId: String) throws -> ImportResult {
        let daten: Data
        do { daten = try Data(contentsOf: url) }
        catch { throw ImportError.parseFailed(error.localizedDescription) }

        guard let roh = text(aus: daten) else {
            throw ImportError.parseFailed(localized(
                "Die Datei ließ sich nicht lesen (unbekannte Zeichenkodierung).",
                "Could not read the file (unknown text encoding)."))
        }
        let gelesen = try parse(text: roh)

        // Vor dem ersten geschriebenen Byte: Gehört die Datei zu diesem Konto?
        //
        // Der Import schreibt in den Slot, der gerade gewählt ist, und die Datei sagt
        // von sich aus nichts dazu. Rückgängig geht das nur über die Datenbank, also
        // wird hier abgebrochen und nicht gewarnt.
        let slotIban = MultibankingStore.shared.slots.first { $0.id == slotId }?.iban
        var hinweise = gelesen.warnungen
        switch pruefeKonto(dateiKonto: gelesen.dateiKonto, slotIban: slotIban) {
        case .passt:
            break
        case .nichtPruefbar:
            hinweise.append(localized(
                "Die Datei nennt kein Konto. Ob sie zu diesem gehört, ließ sich nicht prüfen.",
                "The file names no account. Could not verify it belongs to this one."))
        case .anderesKonto(let datei, let slot):
            throw ImportError.parseFailed(localized(
                "Diese Datei gehört zu Konto \(gekuerzt(datei)), ausgewählt ist aber "
                    + "\(gekuerzt(slot)). Wähle das passende Konto, dann noch einmal.",
                "This file belongs to account \(gekuerzt(datei)), but \(gekuerzt(slot)) "
                    + "is selected. Pick the matching account and try again."))
        }

        guard !gelesen.transaktionen.isEmpty else {
            return ImportResult(inserted: 0, duplicates: 0, warnings: [localized(
                "Keine Buchungen in der Datei gefunden (\(gelesen.format.anzeigename)).",
                "No transactions found in the file (\(gelesen.format.anzeigename)).")]
                + hinweise)
        }

        let vorher = TransactionsDatabase.activeSlotId
        TransactionsDatabase.activeSlotId = slotId
        defer { TransactionsDatabase.activeSlotId = vorher }

        let zahlVorher = (try? TransactionsDatabase.loadTransactions(days: 3650).count) ?? 0
        do {
            try TransactionsDatabase.upsert(transactions: gelesen.transaktionen,
                                            purgeStalePending: false)
        } catch {
            throw ImportError.databaseFailed(error.localizedDescription)
        }
        let zahlNachher = (try? TransactionsDatabase.loadTransactions(days: 3650).count) ?? zahlVorher
        let neu = max(0, zahlNachher - zahlVorher)

        AppLogger.log(
            "CSV-Import (\(gelesen.format.rawValue)): gelesen=\(gelesen.transaktionen.count) neu=\(neu)",
            category: "Import")
        return ImportResult(inserted: neu,
                            duplicates: max(0, gelesen.transaktionen.count - neu),
                            warnings: hinweise)
    }
}
