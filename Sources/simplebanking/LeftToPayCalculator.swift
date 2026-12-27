import Foundation

/// Computes the sum of recurring payments that are still expected to hit the
/// account in the current cycle (previous salary day → next salary day).
///
/// Keep it dumb: only confirmed entries from the shared list (`Verpflichtungen`, see
/// `offen`), no prediction magic. Returns the amount the user should mentally subtract
/// from their balance to know what's actually free to spend.
///
/// Asymmetrische Toleranz:
/// - `toleranceBefore`: Gehalt kann bis zu N Tage FRÜHER kommen (typ. 4)
/// - `toleranceAfter`: Gehalt kann bis zu N Tage SPÄTER kommen (typ. 1, nicht 4)
///   Real-World-Asymmetrie: Gehalt vorgezogen auf Freitag ist häufig,
///   Gehalt 4 Tage verspätet ist sehr selten.
enum LeftToPayCalculator {

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Tatsächliche Zyklusgrenzen für „Noch offen":
    /// - Standard = NOMINALER Gehaltszyklus (Gehaltstag → Gehaltstag, OHNE Toleranz).
    /// - Wenn `actualSalaryArrival` gesetzt ist (real erkannte Gehalts-Gutschrift)
    ///   und zu diesem Zyklus gehört (bis zu fünf Tage vor dem Gehaltstag oder danach)
    ///   → Start = dieses Eingangsdatum.
    /// - Ende = der nächste Gehaltstag. Kam das Gehalt bis zu fünf Tage davor, der übernächste.
    ///   Ist es fällig und noch nicht da, bleibt es bis zu fünf Tage beim fälligen Tag, und die
    ///   Periode läuft seit dem letzten Eingang weiter (`Faelligkeit.gehalt`).
    /// So schaltet der Zyklus NUR bei tatsächlich früherem Geldeingang um, nicht
    /// schon im Toleranzfenster davor.
    static func cycleBounds(
        salaryDay: Int,
        today: Date = Date(),
        actualSalaryArrival: Date? = nil
    ) -> (start: Date, end: Date) {
        let cal = Calendar.current
        let nominalStart = cycleStart(salaryDay: salaryDay, toleranceBefore: 0, today: today)
        // Den Tag stellt der Nutzer ein. Kommt das Geld sonst um den 15. statt am 1., fehlt am 2. nichts.
        let passend = actualSalaryArrival.flatMap { abs(cal.tage(von: cal.folgetermin(salaryDay, monate: 0, nach: $0), bis: $0)) <= 5 ? $0 : nil }
        let ende = Faelligkeit.gehalt(tag: salaryDay, heute: today, letzterEingang: passend, cal)
        if let arrival = actualSalaryArrival {
            let a = cal.startOfDay(for: arrival), heute = cal.startOfDay(for: today)
            if (cal.tage(von: a, bis: nominalStart) <= 5 || ende <= heute) && a <= heute { return (a, ende) }
        }
        return (nominalStart, ende)
    }

    // MARK: - Cycle boundaries
    //
    // Mirrors the pattern in SalaryProgressCalculator.progress() so that
    // "what is this cycle" is consistent across the app. The resolved salary
    // day is clamped to the actual days-in-target-month, so a 31 stays a 31
    // in March but becomes a 30 in April.

    /// Start of the current cycle = most recent salary day on or before today,
    /// shifted earlier by `toleranceBefore` days so payments booked within the
    /// pre-arrival window still count as "new cycle".
    static func cycleStart(salaryDay: Int, toleranceBefore: Int = 0, today: Date) -> Date {
        let cal = Calendar.current
        let anchor = resolvedSalaryDate(salaryDay: salaryDay, anchorMonth: today,
                                        toleranceBefore: toleranceBefore, forEnd: false, today: today)
        let start = cal.date(byAdding: .day, value: -toleranceBefore, to: anchor) ?? anchor
        return cal.startOfDay(for: start)
    }

    /// End of the current cycle = next salary day strictly after today,
    /// shifted later by `toleranceAfter` days. `toleranceBefore` wird nur
    /// für die „ist Gehalt schon da"-Weiche in `resolvedSalaryDate` gebraucht.
    static func cycleEnd(salaryDay: Int,
                         toleranceBefore: Int = 0,
                         toleranceAfter: Int = 0,
                         today: Date) -> Date {
        let cal = Calendar.current
        let anchor = resolvedSalaryDate(salaryDay: salaryDay, anchorMonth: today,
                                        toleranceBefore: toleranceBefore, forEnd: true, today: today)
        let end = cal.date(byAdding: .day, value: toleranceAfter, to: anchor) ?? anchor
        return cal.startOfDay(for: end)
    }

    /// Resolves the salary date for the cycle boundary:
    /// - `forEnd == false`: most recent resolved salary date ≤ today (within toleranceBefore)
    /// - `forEnd == true`:  next resolved salary date > today (within toleranceBefore)
    ///
    /// `toleranceBefore` bestimmt, ab wann wir „Gehalt ist angekommen" annehmen —
    /// nominaler Tag minus Before-Toleranz. Die After-Toleranz spielt für die
    /// Boundary-Entscheidung keine Rolle (nur für cycleEnd-Shift).
    private static func resolvedSalaryDate(
        salaryDay: Int,
        anchorMonth: Date,
        toleranceBefore: Int,
        forEnd: Bool,
        today: Date
    ) -> Date {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: anchorMonth)
        let thisMonthStart = cal.date(from: comps) ?? today
        let thisMonthSalary = saveSalaryDate(
            in: thisMonthStart, nominalDay: salaryDay
        )

        let todayDay = cal.component(.day, from: today)
        let thisMonthDay = cal.component(.day, from: thisMonthSalary)
        // „Gehalt ist schon angekommen (oder im Pre-Fenster)" sobald heute >= salaryDay - toleranceBefore
        let salaryInPast = todayDay >= thisMonthDay - toleranceBefore

        if forEnd {
            if salaryInPast {
                let nextMonthStart = cal.date(byAdding: .month, value: 1, to: thisMonthStart) ?? today
                return saveSalaryDate(in: nextMonthStart, nominalDay: salaryDay)
            } else {
                return thisMonthSalary
            }
        } else {
            if salaryInPast {
                return thisMonthSalary
            } else {
                let prevMonthStart = cal.date(byAdding: .month, value: -1, to: thisMonthStart) ?? today
                return saveSalaryDate(in: prevMonthStart, nominalDay: salaryDay)
            }
        }
    }

    /// Builds a safe salary-day Date for the given target month, clamping the
    /// day to the month's length (so nominalDay=31 → 30 in April, 28 in Feb).
    private static func saveSalaryDate(in monthStart: Date, nominalDay: Int) -> Date {
        let cal = Calendar.current
        let daysInMonth = cal.range(of: .day, in: .month, for: monthStart)?.count ?? 28
        let day = max(1, min(nominalDay, daysInMonth))
        var comps = cal.dateComponents([.year, .month], from: monthStart)
        comps.day = day
        return cal.date(from: comps) ?? monthStart
    }

    // MARK: - Aus der gemeinsamen Liste

    /// Was in diesem Zyklus noch abgeht, getrennt nach Kosten und Sparen.
    struct Offen {
        var kosten: Double = 0
        var sparen: Double = 0
        var posten: [SubscriptionCandidate] = []
        /// Offene Termine je Posten (Schlüssel `id`), so wie `offen` sie bestimmt hat. Die
        /// Zeitleiste „Bis zum Gehalt" setzt ihre Punkte daran; nachrechnen hieße, die
        /// Regel für schon gebuchte Daueraufträge ein zweites Mal zu schreiben.
        var faellig: [String: [Date]] = [:]
    }

    /// „Fixkosten offen" aus derselben Liste, die „Abos & Verträge" zeigt
    /// (`Verpflichtungen`). Bis 2.3.1 rechnete diese Zahl mit einem zweiten Erkenner:
    /// Zwei Verträge beim selben Versicherer zählten einmal, Daueraufträge der Bank kamen
    /// nicht vor.
    ///
    /// Gezählt wird, was bestätigt ist und einen Takt hat, mit jedem offenen Termin vor dem
    /// Gehalt (`Faelligkeit`, dieselben Regeln wie auf dem iPhone). Bis 2.5.1 galt als erledigt,
    /// was seit dem letzten Gehalt gebucht war. Fiel ein Termin kurz vor dem Gehaltstag auf ein
    /// Wochenende, wurde dahinter gebucht, und die nächste Miete fehlte.
    /// Unter „Sparen" nur, was von selbst rausgeht (Dauerauftrag, Lastschrift).
    /// Betrag ist der, den die Zeile zeigt. Ein Posten unter „Sparen" zählt zu `sparen`.
    /// `enthalten`: Eine vorgemerkte Rate hat die Bank vom Kontostand schon abgezogen.
    static func offen(
        kandidaten: [SubscriptionCandidate],
        zuordnung: RecurringAssignments,
        gehaltAm: Date,
        heute: Date = Date(),
        enthalten: Bool = false
    ) -> Offen {
        var ergebnis = Offen()
        let bis = Faelligkeit.bis(gehaltAm, heute: heute, .current), amWochenende = kandidaten.buchenAmWochenende
        for k in kandidaten where zaehlt(k, zuordnung: zuordnung) {
            let termine = k.offeneTermine(vor: bis, heute: heute, enthalten: enthalten, amWochenende: amWochenende)
            guard !termine.isEmpty else { continue }
            let summe = abs(k.lastAmount) * Double(termine.count)
            if Verpflichtungen.reiter(k, zuordnung: zuordnung) == .sparen {
                ergebnis.sparen += summe
            } else {
                ergebnis.kosten += summe
            }
            ergebnis.posten.append(k)
            ergebnis.faellig[k.id] = termine
        }
        return ergebnis
    }

    /// Bestätigt, und unter „Sparen“ nur, was von selbst rausgeht: Eine selbst ausgelöste Überweisung liegt in der Hand
    /// des Nutzers (`Verpflichtungen.laeuftAutomatisch`).
    static func zaehlt(_ k: SubscriptionCandidate, zuordnung: RecurringAssignments) -> Bool {
        Verpflichtungen.istBestaetigt(k, zuordnung: zuordnung)
            && (Verpflichtungen.reiter(k, zuordnung: zuordnung) != .sparen || Verpflichtungen.laeuftAutomatisch(k))
    }

    /// Vorgemerkte Abbuchungen, die in keinem offenen Posten stecken. Im Kontostand fehlen sie noch, frei ist das
    /// Geld aber nicht mehr. Dieselbe Regel wie auf dem iPhone.
    /// shortcut: Nennt die Bank nur den verfügbaren und keinen gebuchten Stand, zählt das Geld doppelt. Das macht die
    /// Zahl zu klein, nie zu groß. Erst angehen, wenn eine Bank auftaucht, bei der es stört.
    static func vorgemerkt(_ buchungen: [TransactionsResponse.Transaction], ohne offen: Offen,
                           bis gehaltAm: Date? = nil, heute: Date = Date(), enthalten: Bool = false) -> Double {
        -AvailableBalance.pendingDebitSum(rest(buchungen, ohne: offen), stand: heute, bis: gehaltAm, enthalten: enthalten)
    }

    /// Dasselbe einzeln, für Urteil und Kurve: Was bald abgeht, fehlt schon heute (`nil`). Was erst später fällig ist, etwa eine
    /// Terminüberweisung, fehlt an seinem Tag.
    static func einzeln(_ buchungen: [TransactionsResponse.Transaction], ohne offen: Offen, vor ende: Date, heute: Date,
                        enthalten: Bool) -> [(tag: Date?, tx: TransactionsResponse.Transaction)] {
        rest(buchungen, ohne: offen).filter { $0.parsedAmount < 0 }.compactMap { t in
            if AvailableBalance.gehtBaldAb(t, stand: heute) { return enthalten ? nil : (nil, t) }
            return AvailableBalance.faellig(t).flatMap { $0 < ende ? ($0, t) : nil }
        }
    }

    private static func rest(_ buchungen: [TransactionsResponse.Transaction], ohne offen: Offen) -> [TransactionsResponse.Transaction] {
        let vorgemerkt = buchungen.filter(\.istVorgemerkt)
        guard !vorgemerkt.isEmpty else { return [] }
        let dabei = Set(offen.posten.flatMap(\.matchedTransactions).map(TransactionRecord.fingerprint(for:)))
        return vorgemerkt.filter { !dabei.contains(TransactionRecord.fingerprint(for: $0)) }
    }
}

extension SubscriptionCandidate {
    /// Gebuchte Tage, älteste zuerst. Vorgemerktes fehlt im Saldo noch, ist also nicht bezahlt, außer die Bank hat es
    /// schon abgezogen (`enthalten`).
    fileprivate func gebuchteTage(heute: Date = Date(), enthalten: Bool = false) -> [Date] {
        matchedTransactions.filter { !$0.istVorgemerkt || enthalten && AvailableBalance.gehtBaldAb($0, stand: heute) }
            .compactMap { ($0.bookingDate ?? $0.valueDate).flatMap { AbosForecast.parseDate(String($0.prefix(10))) } }
            .sorted()
    }

    /// Der vereinbarte Tag im Monat. Ein Dauerauftrag der Bank nennt ihn, am Monatsletzten hilft die Historie.
    var stichtag: Int {
        let gebucht = gebuchteTage()
        return Calendar.current.stichtag(vonDerBank ? Array(gebucht.suffix(2)) + [lastDate] : gebucht.isEmpty ? [lastDate] : gebucht)
    }

    /// Der nächste Termin, der noch nicht gebucht ist. `nil` ohne Takt oder wenn nichts mehr kommt.
    func naechsterTermin(heute: Date, enthalten: Bool = false) -> Date? {
        guard let monate = AbosForecast.monthStep(cadence) else { return nil }
        let kalender = Calendar.current, gebucht = gebuchteTage(heute: heute, enthalten: enthalten), tag = stichtag
        guard vonDerBank else {
            return Faelligkeit.naechster(nach: gebucht.last ?? lastDate, tag: tag, monate: monate, heute: heute, kalender)
        }
        // `lastDate` ist hier die nächste Ausführung laut Bank, notfalls vom letzten Abruf aus weitergezählt.
        // Eine Bank bucht neben dem Termin, wenn er auf ein Wochenende fällt.
        let daneben = monate < 0 ? 3 : 6
        var n = 0, termin = lastDate
        while kalender.tage(von: termin, bis: heute) > Faelligkeit.verzug(monate: monate)
                || gebucht.contains(where: { abs(kalender.tage(von: $0, bis: termin)) <= daneben }) {
            n += 1
            termin = kalender.termin(tag, takt: monate, mal: n, nach: lastDate)
        }
        return termin
    }

    /// Der Tag, an dem die Bank das nächste Mal abbucht. Dieselbe Angabe in der Liste, im Detailblatt, in `sb` und MCP.
    func naechsteBuchung(heute: Date = Date(), amWochenende: Bool) -> Date? {
        naechsterTermin(heute: heute).map { Faelligkeit.buchungstag($0, amWochenende: amWochenende, .current) }
    }

    /// Der Termin, an dem die Abbuchung ausblieb (`Faelligkeit.ueberfaellig`). `nil`, solange offen ist, bis wann die Umsätze
    /// reichen, sie vorgemerkt ist oder die Bank den Termin selbst nennt.
    func ueberfaellig(heute: Date = Date()) -> Date? {
        guard !vonDerBank, let monate = AbosForecast.monthStep(cadence), let letzte = matchedTransactions.first, !matchedTransactions.contains(where: \.istVorgemerkt),
              let stand = Reichweite.abgerufenBis(letzte.slotId ?? TransactionsDatabase.activeSlotId) else { return nil }
        return Faelligkeit.ueberfaellig(gebuchteTage(heute: heute), tag: stichtag, monate: monate, stand: min(stand, heute), .current)
    }

    /// Die Tage vor `ende`, an denen noch etwas abgeht.
    func offeneTermine(vor ende: Date, heute: Date, enthalten: Bool = false, amWochenende: Bool = false) -> [Date] {
        guard let monate = AbosForecast.monthStep(cadence),
              let erster = naechsterTermin(heute: heute, enthalten: enthalten) else { return [] }
        let kalender = Calendar.current
        return Faelligkeit.alle(ab: erster, tag: stichtag, monate: monate, vor: kalender.startOfDay(for: ende),
                                amWochenende: amWochenende, kalender)
            .map { Faelligkeit.buchungstag($0, amWochenende: amWochenende, kalender) }
    }
}

extension [SubscriptionCandidate] {
    /// Hat dieses Konto schon einen Vertrag an einem Wochenende oder Feiertag gebucht (bunq tut das)?
    var buchenAmWochenende: Bool { contains { $0.gebuchteTage().contains { !Calendar.current.istBanktag($0) } } }
}
