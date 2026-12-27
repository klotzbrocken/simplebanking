import Foundation

/// Fixkosten und Abos für den MCP-Server, berechnet von der App.
///
/// **Warum eine Datei und nicht noch eine Rechnung.** Der MCP-Server ist ein eigenes
/// Programm; er liest die Datenbank direkt und kennt weder `FixedCostsAnalyzer` noch
/// `SubscriptionDetector`. Beide dorthin zu kopieren hieße, zwei Auswertungen zu pflegen,
/// die auseinanderlaufen — genau der Fehler, der am 01.10.2026 eine Woche gekostet hat:
/// Ein Bericht, der seine eigene Rechnung aufstellte, erklärte eine Zahl, die nirgends
/// stand. Deshalb rechnet weiterhin nur die App, und zwar dort, wo sie es ohnehin tut
/// (`BalanceBar.recomputeLeftToPay`). Hier wird das Ergebnis nur abgelegt.
///
/// Der Preis ist Aktualität: Was hier steht, ist so frisch wie der letzte Abruf. Deshalb
/// trägt jeder Eintrag seinen Zeitstempel, und die Werkzeuge geben ihn mit heraus.
enum MCPSchnappschuss {

    static var dateiURL: URL {
        let basis = FileManager.default.urls(for: .applicationSupportDirectory,
                                             in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return basis.appendingPathComponent("simplebanking", isDirectory: true)
            .appendingPathComponent("auswertung.json")
    }

    // Formatter je Aufruf statt als globale Konstante: Dieser Pfad läuft ein paar Mal
    // pro Minute, nicht pro Zeile — ein Lock oder `nonisolated(unsafe)` wäre hier
    // Aufwand für nichts.
    private static func iso() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }

    private static func tagesformat() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    /// Als Dezimalzahl, nicht als `Double`. `(v * 100).rounded() / 100` liefert für
    /// 1.234,56 den Wert 1234.5599999999999, und genau so landet er im JSON — ein Modell,
    /// das das vorliest, klingt kaputt.
    private static func gerundet(_ v: Double) -> NSDecimalNumber {
        NSDecimalNumber(string: String(format: "%.2f", v))
    }

    /// Schreibt den Stand **eines** Kontos und lässt die übrigen stehen.
    ///
    /// `recomputeLeftToPay` läuft je nach Ansicht nur über das aktive Konto. Würde hier
    /// die ganze Datei ersetzt, verschwänden die anderen Konten bei jedem Abruf und
    /// kämen erst beim nächsten Kontowechsel zurück.
    static func schreibe(slotId: String,
                         bankName: String?,
                         gehaltstag: Int?,
                         zyklusStart: Date,
                         zyklusEnde: Date,
                         liste: [SubscriptionCandidate],
                         offen: LeftToPayCalculator.Offen,
                         zuordnung: RecurringAssignments,
                         buchungen: [TransactionsResponse.Transaction] = [],
                         lage: Reichweite.Lage? = nil) {
        // Dieselbe Liste wie „Abos & Verträge" und „Fixkosten offen" (`Verpflichtungen`).
        // Bis 2.3.1 kamen `fixed_costs` und die Summen aus einem zweiten Erkenner, ohne
        // Daueraufträge der Bank und ohne die Trennung mehrerer Verträge; `sb fixed`
        // und die App nannten verschiedene Zahlen für dieselben Buchungen.
        let tag = tagesformat()
        let offeneIds = Set(offen.posten.map(\.id)), amWochenende = liste.buchenAmWochenende

        func eintrag(_ k: SubscriptionCandidate) -> [String: Any] {
            let reiter = Verpflichtungen.reiter(k, zuordnung: zuordnung)
            let letzteBuchung = k.matchedTransactions.compactMap { $0.bookingDate ?? $0.valueDate }.max()
            var e: [String: Any] = [
                "name": k.displayName,
                "merchant": k.displayName,
                "group_key": k.id,
                // Der Betrag, den die App-Zeile zeigt. Bis 2.3.1 der Mittelwert, und
                // `sb subs` wich nach jeder Preisänderung von der App ab.
                "amount_eur": gerundet(k.lastAmount),
                "last_amount_eur": gerundet(k.lastAmount),
                "average_eur": gerundet(k.averageAmount),
                "monthly_eur": gerundet(Verpflichtungen.monatsbetrag(k)),
                "frequency": k.cadence.rawValue,
                "occurrences": k.occurrences,
                // Vertrag mit CLI und MCP (`CLIAuswertungTests`): verschiedene Monate mit
                // Buchung, und eine Sicherheit von 0 bis 1 statt der Punktzahl.
                "months": Set(k.matchedTransactions.compactMap { ($0.bookingDate ?? $0.valueDate)?.prefix(7) }).count,
                "confidence": gerundet(min(Double(k.confidence) / 10, 1)),
                "category": k.category.rawValue,
                "tab": reiter.rawValue,
                "confirmed": Verpflichtungen.istBestaetigt(k, zuordnung: zuordnung),
                "from_bank": k.vonDerBank,
                "open_this_cycle": offeneIds.contains(k.id),
                "last_date": letzteBuchung.map { String($0.prefix(10)) } ?? NSNull()
            ]
            // Ohne Takt kein Termin. Vorher stand hier für Unregelmäßiges das Datum der
            // letzten Buchung, also ein Tag in der Vergangenheit.
            // Auch keiner, wenn der letzte so lange verstrichen ist, dass nichts mehr kommt.
            e["next_due"] = k.naechsteBuchung(amWochenende: amWochenende).map(tag.string) ?? NSNull()
            if let c = k.cancellationEntry {
                e["cancellation_url"] = c.url.absoluteString
                if let n = c.note { e["cancellation_note"] = n }
            }
            return e
        }

        let bestaetigt = liste.filter { Verpflichtungen.istBestaetigt($0, zuordnung: zuordnung) }
        let kosten = bestaetigt.filter { Verpflichtungen.fixkostenReiter.contains(Verpflichtungen.reiter($0, zuordnung: zuordnung)) }
        let sparen = bestaetigt.filter { Verpflichtungen.reiter($0, zuordnung: zuordnung) == .sparen }

        /// „Reicht mein Geld?“, wie die App es zeigt. Ohne Urteil fehlt der Eintrag.
        func urteil(_ v: Vorschau, _ lage: Reichweite.Lage, bis: Date, gehalt: Bool) -> [String: Any] {
            func euro(_ cent: Int) -> NSDecimalNumber { gerundet(Double(cent) / 100) }
            var e: [String: Any] = ["verdict": ["reicht": "enough", "knapp": "tight", "reichtNicht": "not_enough"][v.urteil.rawValue] ?? "",
                                    "until": tag.string(from: bis), "days": v.tage, "buffer_eur": euro(lage.pufferCent), "excluded_large_payments": v.grosse.count]
            e["enough_in_10_periods"] = v.vonZehn
            let zahlen: [String: Any]
            if gehalt {
                zahlen = ["free_eur": euro(v.frei), "usual_spending_from_eur": euro(v.alltag.von), "usual_spending_to_eur": euro(v.alltag.bis),
                          "expected_spending_eur": euro(v.mittel), "expected_income_eur": euro(v.kommt)]
            } else {
                let t = v.tief(puffer: lage.pufferCent)
                zahlen = ["lowest_balance_eur": euro(t.stand), "lowest_balance_from_eur": euro(t.von), "lowest_balance_to_eur": euro(t.bis),
                          "lowest_on": Calendar.current.date(byAdding: .day, value: v.engster, to: lage.heute).map(tag.string) ?? ""]
            }
            return e.merging(zahlen) { a, _ in a }
        }

        var konto: [String: Any] = [
            "bank_name": bankName ?? "",
            "updated_at": iso().string(from: Date()),
            "cycle_start": tag.string(from: zyklusStart),
            "cycle_end": tag.string(from: zyklusEnde),
            "monthly_total_eur": gerundet(kosten.reduce(0) { $0 + Verpflichtungen.monatsbetrag($1) }),
            "savings_monthly_eur": gerundet(sparen.reduce(0) { $0 + Verpflichtungen.monatsbetrag($1) }),
            "open_total_eur": gerundet(offen.kosten),
            "open_savings_eur": gerundet(offen.sparen),
            "fixed_costs": kosten.map(eintrag),
            "subscriptions": liste.map(eintrag),
            "not_counted": nichtGezaehlt(buchungen, sparKennungen: EinAusDaten.sparKennungen(liste: liste, zuordnung: zuordnung))
        ]
        konto["salary_day"] = gehaltstag
        if let lage, let monatsende = Calendar.current.date(byAdding: .day, value: 30, to: lage.heute) {
            if let v = lage.vorschau, let termin = lage.termin { konto["forecast_until_salary"] = urteil(v, lage, bis: termin, gehalt: true) }
            if let v = lage.termin == nil ? lage.vorschau : lage.monat { konto["forecast_30_days"] = urteil(v, lage, bis: monatsende, gehalt: false) }
        }

        var wurzel: [String: Any] = ["schema": 1, "slots": [String: Any]()]
        if let daten = try? Data(contentsOf: dateiURL),
           let vorhanden = try? JSONSerialization.jsonObject(with: daten) as? [String: Any] {
            wurzel = vorhanden
        }
        var slots = wurzel["slots"] as? [String: Any] ?? [:]
        slots[slotId] = konto
        wurzel["slots"] = slots
        wurzel["schema"] = 1

        do {
            try FileManager.default.createDirectory(
                at: dateiURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let daten = try JSONSerialization.data(withJSONObject: wurzel,
                                                   options: [.prettyPrinted, .sortedKeys])
            try daten.write(to: dateiURL, options: .atomic)
        } catch {
            AppLogger.log("Auswertungs-Schnappschuss nicht geschrieben: \(error.localizedDescription)",
                          category: "MCP", level: "WARN")
        }
    }

    /// Was in Monatssummen nicht zählt, je Buchung mit Grund: `savings` nie, `own_transfer` (zwischen eigenen Konten) nicht
    /// über alle Konten zusammen. Dieselbe Regel wie Balancebar, Kalender und Bericht. Ohne sie nannten `sb summary` und die
    /// KI für denselben Monat andere Ausgaben als die App.
    static func nichtGezaehlt(_ buchungen: [TransactionsResponse.Transaction], sparKennungen: Set<String>) -> [String: String] {
        buchungen.reduce(into: [:]) { gruende, tx in
            guard let id = tx.dbTxId else { return }
            if !EinAusDaten.zaehlt(tx, sparKennungen: sparKennungen, ohneUmbuchungen: false) {
                gruende[id] = "savings"
            } else if TransactionCategorizer.istInterneUmbuchung(tx) {
                gruende[id] = "own_transfer"
            }
        }
    }

    /// Bankname je Konto. Gebraucht, wenn die Kontoliste verloren ging (`MultibankingStore`).
    static func bankNamen() -> [String: String] {
        guard let daten = try? Data(contentsOf: dateiURL),
              let wurzel = try? JSONSerialization.jsonObject(with: daten) as? [String: Any],
              let slots = wurzel["slots"] as? [String: [String: Any]] else { return [:] }
        return slots.compactMapValues { ($0["bank_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// Räumt Konten weg, die es nicht mehr gibt. Ohne das bliebe ein gelöschtes Konto
    /// für einen Agenten sichtbar — mit Händlernamen und Beträgen.
    static func entferne(slotId: String) {
        guard let daten = try? Data(contentsOf: dateiURL),
              var wurzel = try? JSONSerialization.jsonObject(with: daten) as? [String: Any],
              var slots = wurzel["slots"] as? [String: Any],
              slots.removeValue(forKey: slotId) != nil else { return }
        wurzel["slots"] = slots
        if let neu = try? JSONSerialization.data(withJSONObject: wurzel,
                                                 options: [.prettyPrinted, .sortedKeys]) {
            try? neu.write(to: dateiURL, options: .atomic)
        }
    }
}
