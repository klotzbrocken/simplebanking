import Foundation

// MARK: - Einnahmen vs. Ausgaben

/// Ein Kalendermonat der Ansicht „Einnahmen vs. Ausgaben".
struct EinAusMonat: Equatable {
    /// Erster Tag des Monats.
    let monat: Date
    var einnahmen: Double
    var ausgaben: Double
    /// Der laufende Monat: Ausgabenbalken blasser, „läuft" statt Saldo.
    let laufend: Bool
    var saldo: Double { einnahmen - ausgaben }
}

enum EinAusDaten {

    /// Zählt diese Buchung in der Summe eines Monats? Die eine Regel für Balancebar, Kalender und Monatsbericht, sonst
    /// nennen sie für denselben Monat verschiedene Ausgaben.
    ///
    /// Heraus fallen Sparraten (Entscheidung vom 21.11.2026): an eine Spar- oder
    /// Anlagemarke außerhalb der App (`istGeparkt`) und Buchungen wiederkehrender Posten
    /// unter „Sparen" oder mit der Marke „Sparrate" (`sparKennungen`). Der Ausgleich der
    /// eigenen Kreditkarte bleibt Ausgabe: Das Geld ist dort schon ausgegeben.
    ///
    /// Überträge zwischen eigenen Konten nur bei „Alle Konten" (`ohneUmbuchungen`), sonst
    /// zählten sie doppelt. Beim einzelnen Konto zählen sie: Ein Ausgabenkonto lebt von
    /// Überweisungen vom Girokonto, und ohne sie stand dort „0 ein", obwohl Geld
    /// eingegangen war.
    static func zaehlt(_ tx: TransactionsResponse.Transaction, sparKennungen: Set<String>, ohneUmbuchungen: Bool) -> Bool {
        if ohneUmbuchungen, TransactionCategorizer.istInterneUmbuchung(tx) { return false }
        return tx.parsedAmount >= 0
            || !(TransactionCategorizer.istGeparkt(tx) || sparKennungen.contains(kennung(tx)) || sparKennungen.contains(tx.stableIdentifier))
    }

    /// Konto und Inhalt: Dieselbe Buchung auf einem anderen Konto ist eine andere.
    static func kennung(_ tx: TransactionsResponse.Transaction) -> String {
        "\(tx.slotId ?? TransactionsDatabase.activeSlotId)|\(TransactionRecord.fingerprint(for: tx))"
    }

    /// Monatspaare der letzten `anzahl` Kalendermonate, der laufende eingeschlossen.
    ///
    /// Monate vor der ältesten Buchung entfallen: Ein leeres Balkenpaar sähe aus wie ein
    /// Monat ohne Geld, nicht wie ein Monat ohne Daten.
    static func monate(buchungen: [TransactionsResponse.Transaction],
                       sparKennungen: Set<String>,
                       ohneUmbuchungen: Bool,
                       anzahl: Int = 6,
                       jetzt: Date = Date()) -> [EinAusMonat] {
        let cal = Calendar.current
        guard anzahl > 0,
              let aktuell = cal.date(from: cal.dateComponents([.year, .month], from: jetzt))
        else { return [] }

        var summen: [Date: (ein: Double, aus: Double)] = [:]
        var aeltester: Date?
        for tx in buchungen {
            guard let tag = tagesdatum(tx),
                  let monat = cal.date(from: cal.dateComponents([.year, .month], from: tag))
            else { continue }
            aeltester = min(aeltester ?? monat, monat)
            guard zaehlt(tx, sparKennungen: sparKennungen, ohneUmbuchungen: ohneUmbuchungen) else { continue }
            let betrag = tx.parsedAmount
            if betrag > 0 {
                summen[monat, default: (0, 0)].ein += betrag
            } else {
                summen[monat, default: (0, 0)].aus += -betrag
            }
        }
        guard let aeltester else { return [] }

        return (0..<anzahl).reversed().compactMap { zurueck -> EinAusMonat? in
            guard let monat = cal.date(byAdding: .month, value: -zurueck, to: aktuell),
                  monat >= aeltester else { return nil }
            let s = summen[monat] ?? (0, 0)
            return EinAusMonat(monat: monat, einnahmen: s.ein, ausgaben: s.aus, laufend: zurueck == 0)
        }
    }

    /// Kennungen der Buchungen, die zu einem Posten unter „Sparen" gehören. Dieselbe
    /// Regel wie „Abos & Verträge" (Zuordnung des Nutzers, sonst Vorschlag). Dazu die, die
    /// der Nutzer einzeln als Sparrate markiert hat.
    static func sparKennungen(liste: [SubscriptionCandidate], zuordnung: RecurringAssignments) -> Set<String> {
        var set = SavingsBookmarks.alle
        for c in liste where Verpflichtungen.reiter(c, zuordnung: zuordnung) == .sparen {
            for tx in c.matchedTransactions { set.insert(kennung(tx)) }
        }
        return set
    }

    private static func tagesdatum(_ tx: TransactionsResponse.Transaction) -> Date? {
        let s = tx.bookingDate ?? tx.valueDate ?? ""
        guard s.count >= 10 else { return nil }
        let teile = s.prefix(10).split(separator: "-")
        guard teile.count == 3, let j = Int(teile[0]), let m = Int(teile[1]), let t = Int(teile[2]) else { return nil }
        return Calendar.current.date(from: DateComponents(year: j, month: m, day: t))
    }
}

// MARK: - Bis zum Gehalt

/// Eine offene Abbuchung auf der Zeitleiste „Bis zum Gehalt".
struct BisGehaltPunkt: Equatable {
    let datum: Date
    let name: String
    let betrag: Double
    /// Posten unter „Sparen": neutral gezeichnet, nicht in der Summe.
    let sparen: Bool
}

struct BisGehalt: Equatable {
    /// Nächster Gehaltseingang (Zyklusende aus `LeftToPayCalculator.cycleBounds`).
    let gehaltAm: Date
    /// `salaryAmount` aus den Konto-Einstellungen; `nil`, wenn keiner eingetragen ist.
    let gehalt: Double?
    /// Wurde je ein Gehaltseingang gefunden? Ohne zeigt die Ansicht einen Hinweis statt
    /// einer Linie bis zu einem Gehaltstag, den es nicht gibt.
    let gehaltErkannt: Bool
    /// Nach Datum, Überfälliges auf „heute" gezogen.
    let punkte: [BisGehaltPunkt]
    /// **Dieselbe Zahl** wie „Fixkosten offen": `Offen.kosten`, nicht nachgerechnet.
    let summe: Double
    var anzahlKosten: Int { punkte.filter { !$0.sparen }.count }
}

enum BisGehaltDaten {

    /// Aus dem Ergebnis von `LeftToPayCalculator.offen`, das „Fixkosten offen" schon
    /// gerechnet hat. Keine zweite Rechnung: Summe und Fälligkeiten kommen von dort.
    static func aus(offen: LeftToPayCalculator.Offen,
                    zuordnung: RecurringAssignments,
                    gehaltAm: Date,
                    gehaltsbetrag: Int,
                    gehaltErkannt: Bool,
                    heute: Date = Date()) -> BisGehalt {
        let start = Calendar.current.startOfDay(for: heute)
        let punkte = offen.posten.flatMap { k in
            (offen.faellig[k.id] ?? [start]).map { termin in
                BisGehaltPunkt(datum: max(termin, start),
                               name: k.displayName,
                               betrag: abs(k.lastAmount),
                               sparen: Verpflichtungen.reiter(k, zuordnung: zuordnung) == .sparen)
            }
        }
        .sorted { $0.datum < $1.datum }
        return BisGehalt(gehaltAm: gehaltAm,
                         gehalt: gehaltsbetrag > 0 ? Double(gehaltsbetrag) : nil,
                         gehaltErkannt: gehaltErkannt || gehaltsbetrag > 0,
                         punkte: punkte,
                         summe: offen.kosten)
    }
}
