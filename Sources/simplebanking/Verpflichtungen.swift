import Foundation

/// Die wiederkehrenden Zahlungen eines Kontos, so wie „Abos & Verträge" sie zeigt.
///
/// **Eine** Quelle für jede Zahl über wiederkehrende Zahlungen. Bis 2.3.1 rechneten die
/// Abo-Ansicht und die Fixkosten-Zahlen (Flyout „Fixkosten offen", `auswertung.json`,
/// `sb fixed`, MCP) mit zwei verschiedenen Erkennern und kamen an denselben Buchungen zu
/// verschiedenen Ergebnissen: Zwei Verträge beim selben Versicherer zählten im Flyout
/// einmal, abgerufene Daueraufträge kamen außerhalb der Abo-Ansicht nirgends vor.
enum Verpflichtungen {

    /// Erkennen, mit den Daueraufträgen der Bank zusammenführen, Ausgeblendete entfernen.
    static func liste(
        buchungen: [TransactionsResponse.Transaction],
        dauerauftraege: [Dauerauftrag],
        zuordnung: RecurringAssignments,
        bankname: String? = nil,
        jetzt: Date = Date()
    ) -> [SubscriptionCandidate] {
        // Erst den Kontoinhaber aus diesen Buchungen lernen. Ob ein Übertrag aufs eigene
        // Konto außerhalb der App als solcher erkannt wird, hängt am Namen, und den kennt
        // das Register sonst erst nach dem nächsten Abruf (gemessen am 20.11.2026: ein
        // Broker-Dauerauftrag unter Abos statt Sparen).
        OwnPartyRegistry.sicherstellenGefuellt()
        for tx in buchungen where tx.parsedAmount < 0 {
            OwnPartyRegistry.lerneInhaber(ausAusgabe: tx.parsedAmount, debtorName: tx.debtor?.name,
                                          debtorIban: tx.debtor?.iban, debtorBic: tx.debtor?.bic)
        }
        return zusammenfuehren(erkannt: SubscriptionDetector.detect(in: buchungen, bankname: bankname, jetzt: jetzt),
                        dauerauftraege: dauerauftraege, zuordnung: zuordnung, jetzt: jetzt)
    }

    /// Dieselbe Liste für mehrere Konten: eine je Konto, mit dessen Daueraufträgen. In einem Topf fielen zwei Verträge
    /// beim selben Anbieter zusammen, und „Alle Konten" ergab nicht die Summe der Konten.
    static func jeKonto(_ buchungen: [TransactionsResponse.Transaction], konten: [String] = [],
                        zuordnung: RecurringAssignments, jetzt: Date = Date()) -> [[SubscriptionCandidate]] {
        let gruppen = Dictionary(grouping: buchungen) { $0.slotId ?? TransactionsDatabase.activeSlotId }
        return Set(konten).union(gruppen.keys).sorted().map {
            liste(buchungen: gruppen[$0] ?? [], dauerauftraege: gespeicherteDauerauftraege(slotId: $0),
                  zuordnung: zuordnung, jetzt: jetzt)
        }
    }

    /// Wie `liste`, für Aufrufer, die die Erkennung schon im Hintergrund gerechnet haben.
    ///
    /// Bei einem Treffer gewinnt die Bank: Sie kennt den vereinbarten Betrag und den
    /// nächsten Termin. Die Historie kommt vom erkannten Zwilling. Bis 2.3.1 ersetzte der
    /// Bankeintrag ihn samt Buchungen, und im Abo-Kalender verschwand die Vergangenheit
    /// (bunq stand mit „1×" da, bei 13 Buchungen).
    static func zusammenfuehren(
        erkannt: [SubscriptionCandidate],
        dauerauftraege: [Dauerauftrag],
        zuordnung: RecurringAssignments,
        jetzt: Date = Date()
    ) -> [SubscriptionCandidate] {
        var uebrig = erkannt
        var vonDerBank: [SubscriptionCandidate] = []
        for auftrag in dauerauftraege where laeuftNoch(auftrag, jetzt: jetzt) {
            let zwillinge = uebrig.filter { auftrag.passtZu(kandidat: $0) }
            // Nennt die Bank kein Datum, weiß der erkannte Vertrag mehr.
            if !auftrag.terminBekannt, !zwillinge.isEmpty { continue }
            uebrig.removeAll { auftrag.passtZu(kandidat: $0) }
            // Der Bankeintrag trägt eine eigene Kennung. Ohne diese Zeile käme ein ausgeblendeter
            // Vertrag über seinen Dauerauftrag zurück, seit dem Wochenabruf sogar von selbst.
            guard !zwillinge.contains(where: { zuordnung.isExcluded($0.id) }) else { continue }
            vonDerBank.append(mitHistorie(auftrag.alsKandidat(), von: zwillinge))
        }
        return (vonDerBank + uebrig).filter { !zuordnung.isExcluded($0.id) }
    }

    /// Ein Auftrag mit Enddatum in der Vergangenheit ist vorbei, auch wenn die Bank ihn
    /// noch listet. Ohne Enddatum läuft er; ein fehlender nächster Termin heißt nur, dass
    /// die Bank keinen Takt mitgeschickt hat.
    static func laeuftNoch(_ auftrag: Dauerauftrag, jetzt: Date) -> Bool {
        guard let ende = auftrag.ende else { return true }
        return ende >= Calendar(identifier: .gregorian).startOfDay(for: jetzt)
    }

    private static func mitHistorie(_ bank: SubscriptionCandidate,
                                    von zwillinge: [SubscriptionCandidate]) -> SubscriptionCandidate {
        guard !zwillinge.isEmpty else { return bank }
        let buchungen = zwillinge.flatMap(\.matchedTransactions)
            .sorted { ($0.bookingDate ?? "") > ($1.bookingDate ?? "") }
        let ersterZwilling = zwillinge[0]
        return SubscriptionCandidate(
            id: bank.id,
            displayName: bank.displayName,
            averageAmount: bank.averageAmount,
            lastAmount: bank.lastAmount,
            lastDate: bank.lastDate,
            cadence: bank.cadence,
            occurrences: max(buchungen.count, 1),
            confidence: bank.confidence,
            hasCancellationLink: ersterZwilling.hasCancellationLink,
            cancellationEntry: ersterZwilling.cancellationEntry,
            category: bank.category == .other ? ersterZwilling.category : bank.category,
            matchedTransactions: buchungen,
            preis: ersterZwilling.preis,
            istUmbuchung: bank.istUmbuchung || ersterZwilling.istUmbuchung,
            vonDerBank: true
        )
    }

    /// Der Reiter eines Postens: die Zuordnung des Nutzers, sonst der Vorschlag.
    static func reiter(_ posten: SubscriptionCandidate, zuordnung: RecurringAssignments) -> SubscriptionTab {
        zuordnung.assignment(for: posten.id).tab.flatMap(SubscriptionTab.init(rawValue:)) ?? posten.defaultTab
    }

    /// Bestätigt: sicher erkannt oder vom Nutzer bestätigt. Alles andere ist „möglich".
    static func istBestaetigt(_ posten: SubscriptionCandidate, zuordnung: RecurringAssignments) -> Bool {
        posten.confidence >= 10 || zuordnung.isConfirmed(posten.id)
    }

    /// Geht dieser Posten von selbst vom Konto?
    ///
    /// Ein abgerufener Dauerauftrag, oder die letzte Buchung war eine Lastschrift oder
    /// als Dauerauftrag gebucht. Nicht: eine Überweisung, die der Nutzer jeden Monat
    /// selbst auslöst. „Verfügbar" zieht nur automatische Sparposten ab (Entscheidung
    /// vom 20.11.2026): Ein Sparbetrag, der noch nicht überwiesen ist, drückte das Konto
    /// sonst als „überzogen" ins Minus, obwohl der Nutzer selbst entscheidet, ob er geht.
    static func laeuftAutomatisch(_ posten: SubscriptionCandidate) -> Bool {
        if posten.vonDerBank { return true }
        guard let letzte = posten.matchedTransactions.max(by: { ($0.bookingDate ?? "") < ($1.bookingDate ?? "") })
        else { return false }
        let art = letzte.zahlungsart
        return art == .dauerauftrag || art.istEinzug
    }

    /// Die Reiter, die als Fixkosten zählen. „Sparen" hat eine eigene Summe.
    static let fixkostenReiter: Set<SubscriptionTab> = [.abos, .vertraege, .verbindlichkeiten]

    /// Bestätigt und in einem dieser Reiter. Nur solche Posten heißen in der App „Fixkosten".
    static func istFixkosten(_ posten: SubscriptionCandidate, zuordnung: RecurringAssignments) -> Bool {
        istBestaetigt(posten, zuordnung: zuordnung) && fixkostenReiter.contains(reiter(posten, zuordnung: zuordnung))
    }

    /// Was ein Posten im Monat ausmacht.
    ///
    /// Der Betrag ist `lastAmount`, also der Wert, den die Zeile zeigt; mit dem
    /// Mittelwert ergaben die Zeilen zusammen nicht die Summe darüber. Unregelmäßiges
    /// zählt 0: Ohne Takt gibt es keine Monatsrücklage, die sich belegen ließe.
    static func monatsbetrag(_ posten: SubscriptionCandidate) -> Double {
        abs(posten.lastAmount) * (posten.cadence.proJahr / 12)
    }

    /// Ein Posten als `RecurringPayment`, für die Statistik.
    ///
    /// Betrag ist der der Zeile, damit `SubscriptionStatsCalc` auf denselben Monatswert
    /// kommt wie `monatsbetrag`. Konfidenz 1,0, weil die Auswahl schon getroffen ist.
    static func alsZahlung(_ posten: SubscriptionCandidate) -> RecurringPayment {
        let tag = DateFormatter()
        tag.locale = Locale(identifier: "en_US_POSIX")
        tag.dateFormat = "yyyy-MM-dd"
        return RecurringPayment(merchant: posten.displayName, groupKey: posten.id,
                                averageAmount: abs(posten.lastAmount), occurrences: posten.occurrences,
                                months: posten.occurrences, frequency: posten.cadence,
                                lastDate: tag.string(from: posten.lastDate), category: posten.category,
                                confidence: 1.0)
    }

    /// Die abgerufenen Daueraufträge eines Kontos, ohne den Haupt-Actor.
    ///
    /// `DauerauftragStore` lädt nur das aktive Konto. „Fixkosten offen" rechnet im
    /// Modus „Alle Konten" aber jedes Konto für sich und braucht deren Aufträge.
    static func gespeicherteDauerauftraege(slotId: String) -> [Dauerauftrag] {
        guard let roh = UserDefaults.standard.data(forKey: speicherschluessel(slotId)),
              let liste = try? JSONDecoder().decode([Dauerauftrag].self, from: roh)
        else { return [] }
        return liste
    }

    static func speicherschluessel(_ slotId: String) -> String { "dauerauftraege.\(slotId)" }
}
