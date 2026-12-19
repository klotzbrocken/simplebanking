import Foundation

// MARK: - Tab (subscription category buckets used by SubscriptionDetector + SubscriptionsView)

enum SubscriptionTab: String, CaseIterable {
    case abos             = "Abos"
    case vertraege        = "Verträge"
    case sparen           = "Sparen"
    case verbindlichkeiten = "Verbindlichkeiten"
}


/// Eine Preisstufe, die ein Abo hinter sich hat.
///
/// Sichtbar wird das erst über Monate, und nur, weil das SEPA-Mandat die Buchungen
/// zusammenhält: Ohne es zerfällt ein teurer gewordenes Abo in zwei Posten, und der
/// Verlauf ist weg. Im 2-Jahres-Export der Sparkasse haben 17 von 28 wiederkehrenden
/// Mandaten den Betrag geändert.
struct Preisaenderung: Equatable {
    let alt: Double
    let neu: Double
    let seit: Date

    var anteil: Double { alt > 0 ? (neu - alt) / alt : 0 }
    var istErhoehung: Bool { neu > alt }
}

// MARK: - Candidate

struct SubscriptionCandidate: Identifiable {
    let id: String               // merchantKey (may contain |agg or |custId suffix)
    let displayName: String
    let averageAmount: Double
    let lastAmount: Double
    let lastDate: Date
    let cadence: PaymentFrequency
    let occurrences: Int
    let confidence: Int          // raw score; ≥10 = bestätigt, 7–9 = möglich
    let hasCancellationLink: Bool
    let cancellationEntry: CancellationLinks.Entry?
    let category: PaymentCategory
    let matchedTransactions: [TransactionsResponse.Transaction]

    /// Die jüngste Preisstufe, falls es eine gibt. Vorgabe `nil`, damit die
    /// Dauerauftrags-Fassung (`Dauerauftrag.alsKandidat`) unverändert bleibt: Dort
    /// kommt der Betrag von der Bank, nicht aus einer Historie.
    var preisaenderung: Preisaenderung? = nil

    /// Übertrag auf ein eigenes Konto.
    ///
    /// Er gehört in die Ansicht, weil er eine echte monatliche Verpflichtung ist
    /// (1.000 EUR aufs Haushaltsgeld sind jeden Monat weg von diesem Konto), aber in
    /// keine Ausgabensumme: Das Geld liegt danach auf dem anderen Konto und wird dort
    /// als Eingang gezählt. Deshalb `.sparen` und nicht `.verbindlichkeiten`. Wer es
    /// anders sieht, schiebt den Posten über das Kontextmenü, das kann die Ansicht
    /// längst (`subscriptions.tabOverrides`).
    var istUmbuchung = false

    /// Von der Bank abgerufener Dauerauftrag statt aus Buchungen erkannt.
    ///
    /// Ändert zwei Dinge in der Zeile: `lastDate` trägt dann die **nächste**
    /// Ausführung, und der Betrag ist der vereinbarte, kein Mittelwert.
    var vonDerBank = false

    var defaultTab: SubscriptionTab {
        if istUmbuchung { return .sparen }
        // Kredit- und Darlehensraten sind Verbindlichkeiten, auch wenn der Empfänger eine
        // Bank ohne eigene Kategorie ist. Erkannt an der Kategorie der jüngsten Buchung,
        // dieselbe Wortliste wie überall („sofortkredit", „darlehen", …). Audit-Gegencheck
        // b11c407: „RUECKZAHLUNG C24 Sofortkredit" stand unter Abos.
        if category != .insurance, let juengste = matchedTransactions.first,
           TransactionCategorizer.category(for: juengste) == .wohnenKredit {
            return .verbindlichkeiten
        }
        // Unterhalt ist eine Pflicht, kein kündbares Abo. Erkannt am Verwendungszweck der
        // jüngsten Buchung, der Empfänger ist eine Person (UX-Audit 30.11.2026: 970 € unter „Abos").
        // Nicht „Unterhaltung": Streaming und Elektronik bleiben, wo sie sind.
        if let juengste = matchedTransactions.first,
           (juengste.remittanceInformation ?? []).joined(separator: " ")
               .range(of: "unterhalt(?!ung)", options: [.regularExpression, .caseInsensitive]) != nil {
            return .verbindlichkeiten
        }
        switch category {
        case .finance:
            return .sparen
        // Eine Kontoführungsgebühr ist kein Abo, sondern eine laufende Verpflichtung —
        // und die einzige, die ein Kontowechsel beendet.
        case .bankFees:
            return .verbindlichkeiten
        case .streaming, .software:
            return .abos
        case .membership:
            let lower = displayName.lowercased()
            let isFitness = SubscriptionDetector.fitnessKeywords.contains { lower.contains($0) }
            return isFitness ? .vertraege : .abos
        case .telecom, .transport:
            return .vertraege
        // Eine Versicherung ist ein **Vertrag**: kündbar, wechselbar, vergleichbar.
        // Eine Verbindlichkeit ist etwas, das man schuldet. Bis 2.3.1 lagen beide auf
        // demselben Reiter, und Versicherer ohne das Wort „Versicherung" im Namen
        // (Provinzial, HanseMerkur) landeten mangels Erkennung sogar unter „Abos".
        case .insurance:
            return .vertraege
        case .utilities:
            return .verbindlichkeiten
        default:
            let lower = displayName.lowercased()
            let vertragsKeywords = ["versicherung", "krankenkasse", "aok", "barmer", "debeka"]
            if vertragsKeywords.contains(where: { lower.contains($0) }) {
                return .vertraege
            }
            let verbindlichkeitenKeywords = [
                "stadtwerke", "eon ", "rwe", "vattenfall", "enpal",
                "wohnungsbau", "mietverwaltung", "hausverwaltung", "mietvertrag",
                "kreditrate", "kreditabrechnung", "miete",
            ]
            if verbindlichkeitenKeywords.contains(where: { lower.contains($0) }) {
                return .verbindlichkeiten
            }
            return .abos
        }
    }

    var isClassicAbo: Bool {
        [PaymentCategory.streaming, .software].contains(category)
    }
}

// MARK: - Detector

enum SubscriptionDetector {

    // Shared fitness keywords (used by defaultTab)
    static let fitnessKeywords = [
        "mcfit", "clever fit", "cleverfit", "urban sports", "fitx", "fitness first",
        "kieser", "yoga", "pilates", "holmes place", "john reed",
        "sportstudio", "fitnessclub", "crossfit", "anytime fitness",
    ]

    private static let aggregatorPatterns = [
        "paypal europe", "klarna bank", "amazon payments",
        "google payment", "apple pay",
    ]

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone.current
        return f
    }()

    /// Extracts a stable customer/contract reference from remittance info.
    /// Abos über einen Zahlungsdienst, zwischen Einzelkäufen beim selben Anbieter.
    ///
    /// Gemessen am 20.11.2026: Über Klarna laufen das Claude-Abo (107,10 EUR, monatlich)
    /// und Käufe beim selben Anbieter (5,95 bis 45,52 EUR) unter einem Namen. Als eine
    /// Gruppe ergaben sie „38,64 EUR, 33×". Über PayPal laufen bei Vodafone ein Vertrag
    /// zu 40,98 und **zwei** zu je 6,99, am selben Tag gebucht.
    ///
    /// Jede Serie wird ein eigener Posten. Eine Gruppe mit nur einer Serie behält ihren
    /// Schlüssel, damit gespeicherte Zuordnungen weiter greifen; mehrere bekommen
    /// „#Betrag" angehängt, den `canonicalKey` erhält. Ohne Serie bleibt die Gruppe,
    /// wie sie ist. Nur Sammelposten (`|agg`): Lastschriften trennt schon die IBAN oder
    /// die Vertragsnummer.
    static func aboAusSammelposten(
        _ gruppen: [String: [TransactionsResponse.Transaction]]
    ) -> [String: [TransactionsResponse.Transaction]] {
        var ergebnis: [String: [TransactionsResponse.Transaction]] = [:]
        for (schluessel, buchungen) in gruppen {
            // Seit dem Audit-Gegencheck b11c407 nicht mehr nur Sammelposten: Mehrere
            // Verträge beim selben direkten Empfänger verdeckten einander genauso
            // (bunq-Gebühren 2 × 9,99 am selben Tag, zwei Steuerberatungsrechnungen,
            // ein Dauerauftrag zwischen Einzelüberweisungen an dieselbe Person).
            // Ausnahme: genau ein SEPA-Mandat. Es belegt **einen** Vertrag, seine
            // Preisstufen gehören zusammen, und die Preisänderungs-Zeile braucht sie.
            let einMandat = Set(buchungen.compactMap(mandatsschluessel)).count == 1
            guard schluessel.hasSuffix("|agg") || !einMandat else { ergebnis[schluessel] = buchungen; continue }
            let serien = serienAusSammelposten(buchungen, einzelkaeufe: schluessel.hasSuffix("|agg"))
            switch serien.count {
            case 0: ergebnis[schluessel] = buchungen
            case 1: ergebnis[schluessel] = serien[0].buchungen
            default: for s in serien { ergebnis["\(schluessel)#\(s.kennung)"] = s.buchungen }
            }
        }
        return ergebnis
    }

    /// Die Serien in einem Sammelposten.
    ///
    /// Kern einer Serie ist ein Betrag, dessen **Buchungstage** mindestens dreimal im
    /// Monatsrhythmus liegen (Median der Abstände 25 bis 35 Tage). Gezählt werden Tage,
    /// nicht Buchungen: Zwei Verträge zum selben Preis, am selben Tag eingezogen, ergaben
    /// sonst Abstände von null Tagen und keinen Rhythmus. Bucht ein Betrag regelmäßig
    /// mehrfach am Tag, sind das so viele Serien.
    ///
    /// Erst bekommt jede Serie ihre Kernbuchungen, dann die Ränder, und zwar höchstens
    /// eine Buchung je Fälligkeitsfenster (Audit vom 20.11.2026). Zurück frühere
    /// Preisstufen, vor die Fortsetzung zu einem neuen Preis. Gemessen am selben Tag an
    /// Ionos: drei Verträge über PayPal, dazwischen Einzelbeträge. Ein Betragsfenster
    /// „irgendwann" zog fremde Buchungen in den 22,62-Vertrag und zerstörte seinen
    /// Rhythmus.
    ///
    /// shortcut: Zwei Abos zum selben Preis an verschiedenen Tagen im Monat (Apple, zweimal
    /// 3,99 am 12. und 27.) und Abos, deren Betrag auch als Einzelkauf vorkommt (Apple
    /// 0,99, 9,99), ergeben keinen sauberen Kern und erscheinen nicht. Erst angehen, wenn
    /// ein Termin-Muster je Monatstag statt je Betrag gebraucht wird.
    /// `einzelkaeufe`: Über PayPal oder Klarna kommen beim selben Anbieter auch Einkäufe. Gab es in den
    /// letzten 100 Tagen welche, zählt ein neuer Preis erst, wenn er sich wiederholt.
    static func serienAusSammelposten(
        _ buchungen: [TransactionsResponse.Transaction],
        einzelkaeufe: Bool = true
    ) -> [(kennung: String, buchungen: [TransactionsResponse.Transaction])] {
        let tage = buchungen.map { isoFormatter.date(from: $0.bookingDate ?? $0.valueDate ?? "") }
        let cents = buchungen.map { Int((abs($0.parsedAmount) * 100).rounded()) }

        func imMonatsrhythmus(_ daten: [Date]) -> Bool {
            let einzeln = Set(daten).sorted()
            guard einzeln.count >= 3 else { return false }
            return imMonatstaktOderZuletzt(zip(einzeln, einzeln.dropFirst()).map { $1.timeIntervalSince($0) / 86_400 })
        }

        var kerne: [(cent: Int, vielfach: Int)] = []
        for betrag in Set(cents) {
            let daten = buchungen.indices.filter { cents[$0] == betrag }.compactMap { tage[$0] }
            guard imMonatsrhythmus(daten) else { continue }
            let jeTag = Dictionary(grouping: daten, by: { $0 }).values.map(\.count)
            let vielfach = Dictionary(grouping: jeTag, by: { $0 }).max { $0.value.count < $1.value.count }?.key ?? 1
            kerne.append((betrag, vielfach))
        }
        guard !kerne.isEmpty else { return [] }

        // Erster Durchgang: nur die Kernbuchungen. So kann die Fortsetzung einer
        // beendeten Serie keiner anderen ihre Buchungen wegnehmen.
        var frei = Set(buchungen.indices)
        var serien: [(kennung: String, cent: Int, nr: Int, idx: [Int])] = []
        for kern in kerne.sorted(by: { $0.cent > $1.cent }) {
            for nr in 1...kern.vielfach {
                var anTag: [Date: Int] = [:]
                var idx: [Int] = []
                for i in buchungen.indices where cents[i] == kern.cent {
                    guard let d = tage[i] else { continue }
                    anTag[d, default: 0] += 1
                    if anTag[d] == nr { idx.append(i) }
                }
                guard !idx.isEmpty else { continue }
                frei.subtract(idx)
                serien.append((kern.vielfach > 1 ? "\(kern.cent)-\(nr)" : "\(kern.cent)", kern.cent, nr, idx))
            }
        }

        // Zweiter Durchgang: Ränder, je Fälligkeitsfenster höchstens eine Buchung.
        // Ein Fenster ist ein Monat (30,44 Tage) ± 7 Tage vom Nachbarn aus.
        func imFenster(_ i: Int, vonTag d: Date, richtung: Double) -> Bool {
            guard let t = tage[i] else { return false }
            return abs(t.timeIntervalSince(d) / 86_400 - richtung * 30.44) <= 7
        }
        /// Die erste Buchung zum neuen Preis, bevor sie sich wiederholen konnte. Dieselbe Regel wie auf
        /// dem iPhone: höchstens 50 % Unterschied, und nur, wenn eindeutig ist, was zusammengehört.
        /// Bis 2.5.1 galt der Vertrag bis zur zweiten Buchung als ausgeblieben, und in
        /// „Fixkosten offen" fehlte einen Zyklus lang die ganze Miete.
        func ersterNeuerPreis(nach letzte: (Int, Date), in fenster: Set<Int>, serie s: Int) -> Int? {
            func nah(_ a: Int, _ b: Int, _ anteil: Double) -> Bool {
                Double(abs(cents[a] - cents[b])) <= Double(cents[b]) * anteil
            }
            let passend = fenster.filter { nah($0, letzte.0, 0.5) }
            guard passend.count == 1, let i = passend.first, let d = tage[i] else { return nil }
            // Kam im Monat davor schon etwas Ähnliches, gehört die Buchung dorthin.
            guard !frei.contains(where: { $0 != i && imFenster($0, vonTag: d, richtung: -1) && nah($0, i, 0.1) }) else { return nil }
            // Wer dort auch einkauft, hat vielleicht nur eingekauft. Gemessen an 6.070 Buchungen: Ohne Einkäufe
            // daneben blieb der neue Preis in jedem entschiedenen Fall, mit ihnen nur in zwei von fünf.
            if einzelkaeufe, frei.contains(where: { j in
                j != i && tage[j].map { (0...100).contains(d.timeIntervalSince($0) / 86_400) } == true
            }) { return nil }
            // Endet gerade noch eine Serie, kann der neue Preis auch ihrer sein.
            let strittig = serien.indices.contains { o in
                guard o != s, let ende = serien[o].idx.max(by: { (tage[$0] ?? .distantPast) < (tage[$1] ?? .distantPast) }) else { return false }
                return imFenster(ende, vonTag: d, richtung: -1) && nah(i, ende, 0.5)
            }
            return strittig ? nil : i
        }
        for s in serien.indices {
            // Zurück: frühere Preisstufen, je Schritt höchstens 20 % Unterschied zum
            // Nachbarn (Formel Skin 249 → 299 → 349, Anthropic 98,03 → 107,10).
            while let erster = serien[s].idx.compactMap({ i in tage[i].map { (i, $0) } }).min(by: { $0.1 < $1.1 }) {
                let davor = frei.filter { i in
                    imFenster(i, vonTag: erster.1, richtung: -1)
                        && abs(Double(cents[i] - cents[erster.0])) < Double(cents[erster.0]) * 0.2
                }.min { abs(cents[$0] - cents[erster.0]) < abs(cents[$1] - cents[erster.0]) }
                guard let davor else { break }
                serien[s].idx.append(davor)
                frei.remove(davor)
            }
            // Vor: dieselbe Höhe weiter, oder ein neuer Preis, höchstens halbiert oder
            // verdoppelt, **der im Fenster danach wiederkommt** (Gamma 10,00 → 7,00 im
            // Oktober und November). Ohne Wiederholung hängte die Fortsetzung Einzelkäufe
            // an: einen Apple-Kauf über 11,01, an einen beendeten Ionos-Vertrag 42,10.
            while let letzte = serien[s].idx.compactMap({ i in tage[i].map { (i, $0) } }).max(by: { $0.1 < $1.1 }) {
                let basis = Double(cents[letzte.0])
                let imNaechsten = frei.filter { imFenster($0, vonTag: letzte.1, richtung: 1) }
                let gleich = imNaechsten.first { cents[$0] == cents[letzte.0] }
                let neuerPreis = imNaechsten.filter { i in
                    guard (0.5...2.0).contains(Double(cents[i]) / basis), let d = tage[i] else { return false }
                    return frei.contains { j in j != i && cents[j] == cents[i] && imFenster(j, vonTag: d, richtung: 1) }
                }.min { abs(cents[$0] - cents[letzte.0]) < abs(cents[$1] - cents[letzte.0]) }
                guard let naechste = gleich ?? neuerPreis
                        ?? ersterNeuerPreis(nach: letzte, in: imNaechsten, serie: s) else { break }
                serien[s].idx.append(naechste)
                frei.remove(naechste)
            }
        }
        return serien.map { ($0.kennung, $0.idx.sorted().map { buchungen[$0] }) }
    }

    /// Liegen diese Abstände im Monatstakt, auch wenn einzelne Monate fehlen?
    ///
    /// Gezählt wird, wie viele Abstände nahe an einem, zwei oder drei Monaten liegen
    /// (±5 Tage um 30,44 Tage mal k); drei Viertel müssen es sein. Der Median allein
    /// reichte nicht. Gemessen am 20.11.2026: Porto bei der Deutschen Post, unregelmäßig
    /// gekauft, Abstände 8, 20, 21, 32, 36, 57, 159 Tage, Median 32. Ein Abo mit
    /// ausgefallenen Monaten (Samsung: 29, 30, 32, 63, 92 …) trifft dagegen jedes Fenster.
    ///
    /// Mindestens die Hälfte der Abstände muss **ein** Monat sein. Sonst wäre jeder
    /// Quartalsbeitrag „monatlich mit zwei fehlenden Monaten" (gefunden am Test für den
    /// Rundfunkbeitrag, 55,08 alle drei Monate).
    /// Ganze Reihe im Monatstakt, **oder** die letzten vier Abstände.
    ///
    /// Ein Vertrag, der zuletzt monatlich läuft, ist ein laufender Vertrag, auch wenn er
    /// unregelmäßig begann. Audit-Gegencheck b11c407: zwei Steuerberatungsrechnungen,
    /// Januar bis April unregelmäßig überwiesen (21, 70, 21 Tage), seit Mai monatlich
    /// (28, 30, 33, 30, 29). Über die ganze Reihe 56 %, kein Monatstakt. Die Abstände
    /// müssen in zeitlicher Reihenfolge kommen.
    static func imMonatstaktOderZuletzt(_ abstaende: [Double]) -> Bool {
        imMonatstakt(abstaende) || (abstaende.count >= 4 && imMonatstakt(Array(abstaende.suffix(4))))
    }

    static func imMonatstakt(_ abstaende: [Double]) -> Bool {
        guard abstaende.count >= 2 else { return false }
        func nahe(_ tage: Double, _ k: Int) -> Bool { abs(tage - Double(k) * 30.44) <= 5 }
        let treffer = abstaende.filter { tage in (1...3).contains { nahe(tage, $0) } }.count
        let einMonat = abstaende.filter { nahe($0, 1) }.count
        return Double(treffer) >= Double(abstaende.count) * 0.75 && einMonat * 2 >= abstaende.count
    }

    /// Gruppen unter demselben SEPA-Mandat, aber mit verschiedenen Empfängernamen.
    ///
    /// Audit-Gegencheck b11c407: Die Künstlersozialkasse buchte als „Kuenstlersozialkasse"
    /// und als „Künstlersozialkasse bei der …", beide unter demselben Paar aus
    /// Gläubiger-ID und Mandatsreferenz. Zwei Gruppen, und die Historie zeigte drei von elf
    /// Abbuchungen.
    ///
    /// Nie Sammelposten: PayPal und Klarna ziehen über **ein** Mandat für alle Händler ein
    /// (gemessen am 20.11.2026: Formel Skin, Ionos, Uber und Samsung landeten sonst unter
    /// einem Namen). Und der Name muss im ersten Wort übereinstimmen.
    ///
    /// Vereint werden nur Gruppen, die **genau dieses eine** Mandat tragen. Nach dem Mandat
    /// zu gruppieren hieße, Buchungen ohne Mandat (ältere Abrufe) abzutrennen; das zerriss
    /// am 19.11.2026 jeden Posten in alt und neu. Die größte Gruppe gibt den Schlüssel.
    static func gleichesMandatVereint(
        _ gruppen: [String: [TransactionsResponse.Transaction]]
    ) -> [String: [TransactionsResponse.Transaction]] {
        // Erstes Wort des Namens, Umlaute gefaltet: „Künstlersozialkasse bei der …" und
        // „Kuenstlersozialkasse" sind dann gleich, „Formel Skin" und „Anthropic" nicht.
        func erstesWort(_ schluessel: String) -> String {
            let name = schluessel.prefix(while: { $0 != "|" && $0 != "#" }).lowercased()
                .replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
                .replacingOccurrences(of: "ü", with: "ue").replacingOccurrences(of: "ß", with: "ss")
            return String(name.split(whereSeparator: { !$0.isLetter }).first ?? "")
        }
        var nachMandat: [String: [String]] = [:]
        for (schluessel, buchungen) in gruppen where !schluessel.hasSuffix("|agg") {
            let mandate = Set(buchungen.compactMap(mandatsschluessel))
            if mandate.count == 1, let m = mandate.first {
                nachMandat["\(m)|\(erstesWort(schluessel))", default: []].append(schluessel)
            }
        }
        var ergebnis = gruppen
        for schluessel in nachMandat.values where schluessel.count > 1 {
            let sortiert = schluessel.sorted { (gruppen[$0]?.count ?? 0, $1) > (gruppen[$1]?.count ?? 0, $0) }
            guard let ziel = sortiert.first else { continue }
            for weitere in sortiert.dropFirst() {
                ergebnis[ziel, default: []] += ergebnis.removeValue(forKey: weitere) ?? []
            }
        }
        return ergebnis
    }

    /// Ein Dauerauftrag zwischen Einzelüberweisungen an denselben Empfänger.
    ///
    /// Audit-Gegencheck b11c407: 11 Buchungen über 1.500 EUR per Dauerauftrag, dazu drei
    /// einzelne Überweisungen über denselben Betrag an denselben Namen. Zusammen lagen
    /// 62 % der Abstände im Monatstakt, und der Dauerauftrag verschwand in der Gruppe;
    /// für sich allein sind es 100 %. Die Buchungsart trennt sie: Der Dauerauftrag wird
    /// „#da", der Rest behält den Schlüssel.
    static func nachBuchungsartGeteilt(
        _ gruppen: [String: [TransactionsResponse.Transaction]]
    ) -> [String: [TransactionsResponse.Transaction]] {
        var ergebnis: [String: [TransactionsResponse.Transaction]] = [:]
        for (schluessel, buchungen) in gruppen {
            let auftrag = buchungen.filter(BookingType.isStandingOrder)
            guard auftrag.count >= 2, auftrag.count < buchungen.count else {
                ergebnis[schluessel] = buchungen
                continue
            }
            ergebnis["\(schluessel)#da"] = auftrag
            ergebnis[schluessel] = buchungen.filter { !BookingType.isStandingOrder($0) }
        }
        return ergebnis
    }

    /// Zwei Verträge beim selben Anbieter auseinanderhalten.
    ///
    /// Gemeldet am 20.11.2026: zweimal 25 EUR monatlich bei derselben Versicherung,
    /// gleicher Empfänger, gleiche IBAN, gleicher Tag. Erkannt wurde **eine**, und die
    /// Hälfte des Geldes fehlte in jeder Summe. Unterscheidbar sind sie nur am
    /// Verwendungszweck, dort steht je eine Vertragsnummer („L111505184" gegen
    /// „L111505192").
    ///
    /// Über das SEPA-Mandat ginge es nicht, obwohl es genau dafür gedacht ist: An
    /// denselben Buchungen gemessen tragen nur die beiden jüngsten Monate eines, die
    /// älteren nicht, weil das Feld erst seit 2.3.1 über den Abruf kommt. Eine Trennung
    /// danach zerrisse jede Gruppe in „neu" und „alt".
    ///
    /// Getrennt wird nach Nummern, die mindestens zweimal vorkommen. Eine Rechnungsnummer,
    /// die sich jeden Monat ändert, zerlegt die Gruppe deshalb nicht in Einzelstücke; ihre
    /// Buchungen bleiben zusammen unter dem alten Schlüssel. Trägt eine Buchung gar keine
    /// Nummer, wird nicht getrennt.
    static func nachVertragsnummerGeteilt(
        _ gruppen: [String: [TransactionsResponse.Transaction]]
    ) -> [String: [TransactionsResponse.Transaction]] {
        var ergebnis: [String: [TransactionsResponse.Transaction]] = [:]
        for (schluessel, buchungen) in gruppen {
            guard buchungen.count >= 4 else { ergebnis[schluessel] = buchungen; continue }
            let nummern = buchungen.map { vertragsnummer(($0.remittanceInformation ?? []).joined(separator: " ")) }
            // Fehlt einer Buchung die Nummer ganz, hat meist nur das Format gewechselt
            // (ältere Buchungen aus einem anderen Abruf oder Import). Dann nicht trennen:
            // Gemessen am 20.11.2026 an quirion trugen nur die zwei jüngsten Buchungen
            // die Kontonummer am Stück, und die elf älteren wären als „beendet" verschwunden.
            guard !nummern.contains(nil) else { ergebnis[schluessel] = buchungen; continue }
            let haeufigkeit = Dictionary(grouping: nummern.compactMap { $0 }, by: { $0 }).mapValues(\.count)
            // Eine Nummer, die mindestens zweimal vorkommt, ist eine Vertragsnummer. Einmalige
            // Nummern (Rechnungsnummern, die jeden Monat wechseln) bleiben als Rest unter dem
            // alten Schlüssel. Bis b11c407 verhinderte schon eine einzige solche Buchung die
            // Trennung: HD+ mit Auftragsnummer …045561 dreimal und …049173 einmal blieb
            // eine Gruppe und verlor ihren Rhythmus (Audit-Gegencheck).
            let stabil = Set(haeufigkeit.filter { $0.value >= 2 }.keys)
            var teile: [String: [TransactionsResponse.Transaction]] = [:]
            for (tx, nr) in zip(buchungen, nummern) {
                teile[nr.flatMap { stabil.contains($0) ? "\(schluessel)#\($0)" : nil } ?? schluessel, default: []].append(tx)
            }
            // Nur trennen, wenn wirklich zwei Teile entstehen; eine Nummer, die in jeder
            // Buchung steht (etwa die IBAN des Empfängers im Text), trennt nichts.
            guard teile.count >= 2 else { ergebnis[schluessel] = buchungen; continue }
            ergebnis.merge(teile) { $0 + $1 }
        }
        return ergebnis
    }

    /// Eine Vertrags- oder Policennummer im Verwendungszweck: optionale Buchstaben,
    /// dann mindestens sechs Ziffern. Ein Datum („01.11.2026") fällt durch, seine
    /// Ziffern stehen nicht am Stück.
    static func vertragsnummer(_ text: String) -> String? {
        // Mindestens acht Zeichen aus Buchstaben und Ziffern, darin ein Block von
        // mindestens sechs Ziffern am Stück. Buchstaben dürfen **mittendrin** stehen:
        // Eine Versicherung schreibt „061118726A00016", und ein Muster, das den
        // Buchstaben nur am Anfang zuließ, fand dort nichts. Ein Datum („01.11.2026")
        // fällt durch, seine Ziffern stehen nicht am Stück.
        guard let re = try? NSRegularExpression(pattern: #"\b[A-Za-z0-9]{8,}\b"#) else { return nil }
        let bereich = NSRange(text.startIndex..., in: text)
        for treffer in re.matches(in: text, range: bereich) {
            guard let r = Range(treffer.range, in: text) else { continue }
            let wort = String(text[r])
            var lauf = 0, laengste = 0
            for z in wort {
                lauf = z.isNumber ? lauf + 1 : 0
                laengste = max(laengste, lauf)
            }
            if laengste >= 6 { return wort.uppercased() }
        }
        return nil
    }

    private static func customerKey(from remittance: String) -> String? {
        let patterns = [
            #"Kd\.(\d{6,12})"#,
            // Vodafone schreibt „Kd.Nr. 15338…" mit Punkt in der Mitte. Ohne dieses Muster
            // fielen zwei Verträge zu je 6,99 in eine Gruppe (Audit vom 20.11.2026).
            #"Kd\.\s*Nr\.?\s*(\d{6,12})"#,
            #"KdNr\.?\s*(\d{6,12})"#,
            #"Kundennr\.?\s*(\d{6,12})"#,
            #"Vertragsnr\.?\s*(\d{6,12})"#,
        ]
        for pat in patterns {
            guard let re = try? NSRegularExpression(pattern: pat) else { continue }
            let range = NSRange(remittance.startIndex..., in: remittance)
            guard let m = re.firstMatch(in: remittance, range: range),
                  m.numberOfRanges > 1,
                  let r = Range(m.range(at: 1), in: remittance) else { continue }
            return String(remittance[r])
        }
        return nil
    }

    /// - Parameter bankname: Anzeigename des Kontos — nur nötig, wenn eine Entgeltbuchung
    ///   doch einen Empfänger trägt. Siehe `Bankgebuehren`.
    static func detect(in transactions: [TransactionsResponse.Transaction],
                       bankname: String? = nil,
                       jetzt: Date = Date()) -> [SubscriptionCandidate] {
        let expenses = transactions.filter { tx in
            guard tx.parsedAmount < 0 else { return false }
            let rem = (tx.remittanceInformation ?? []).joined(separator: " ").lowercased()
            // Refunds and returns are never candidates. Not "rückzahlung": outgoing, that is a
            // loan repayment ("RÜCKZAHLUNG C24 Sofortkredit"), and with "ue" it slipped through by luck.
            if rem.contains("erstattung") || rem.contains("retoure") { return false }
            // Intra-account transfers are not obligations
            if rem.contains("umbuchung") || rem.contains("übertrag auf konto") { return false }
            return true
        }

        var grouped: [String: [TransactionsResponse.Transaction]] = [:]
        for tx in expenses {
            // Entgelte der eigenen Bank tragen keinen Empfänger; der Händler-Auflöser
            // liefert dafür nichts Stabiles. Fester Schlüssel, bevor aufgelöst wird —
            // dieselbe Gruppierung wie in `FixedCostsAnalyzer`.
            if Bankgebuehren.istGebuehr(tx, bankname: bankname) {
                grouped[Bankgebuehren.bezeichnung, default: []].append(tx)
                continue
            }
            let aufloesung = MerchantResolver.resolve(transaction: tx)
            let merchant = aufloesung.effectiveMerchant
            // Ein Übertrag aufs eigene Konto behält seine IBAN im Schlüssel, auch wenn
            // das Zielkonto wie eine Marke heißt („C24 Bank"). Siehe
            // `MerchantResolver.eigenesKontoZusatz`.
            let istUebertrag = aufloesung.source == MerchantResolver.eigenesKontoQuelle
            let creditorLower = (tx.creditor?.name ?? "").lowercased()
            let isAggregator = creditorLower.contains("paypal") || creditorLower.contains("klarna")
            let remittance = (tx.remittanceInformation ?? []).joined(separator: " ")

            let key: String
            if isAggregator {
                key = "\(merchant)|agg"
            } else {
                let category = FixedCostsAnalyzer.categoryForMerchant(merchant)
                if category == .telecom, let custId = customerKey(from: remittance) {
                    // „#" vor der Kundennummer: `canonicalKey` erhält sie dann, und
                    // „ausblenden" trifft nur diesen Vertrag, nicht jeden des Anbieters.
                    key = "\(merchant)|#\(custId)"
                } else {
                    let isKnown = category != .other && !istUebertrag
                    let iban = tx.creditor?.iban ?? tx.debtor?.iban ?? ""
                    let suffix = (iban.isEmpty || isKnown) ? "" : String(iban.suffix(8))
                    let zusatz = istUebertrag ? MerchantResolver.eigenesKontoZusatz : ""
                    key = suffix.isEmpty ? merchant : "\(merchant)|\(zusatz)\(suffix)"
                }
            }
            grouped[key, default: []].append(tx)
        }

        grouped = gleichesMandatVereint(grouped)
        grouped = nachBuchungsartGeteilt(grouped)
        grouped = nachVertragsnummerGeteilt(grouped)
        grouped = aboAusSammelposten(grouped)

        // Die Gebührengruppe muss ihren Beleg tragen: gleicher Betrag, regelmäßiger
        // Abstand. Sonst verschwindet sie hier, bevor irgendetwas sie auswertet.
        if let gebuehren = grouped[Bankgebuehren.bezeichnung],
           !Bankgebuehren.giltAlsWiederkehrend(gebuehren) {
            grouped.removeValue(forKey: Bankgebuehren.bezeichnung)
        }

        return grouped
            .compactMap { scoreGroup(merchantKey: $0.key, transactions: $0.value, jetzt: jetzt) }
            .filter { $0.confidence >= 7 }
            .sorted { $0.averageAmount > $1.averageAmount }
    }



    /// Die jüngste Preisstufe einer Gruppe.
    ///
    /// Gesucht ist nicht jede Abweichung, sondern ein **Wechsel des Niveaus**: Der
    /// aktuelle Betrag muss mindestens zweimal hintereinander dastehen, davor ein
    /// anderer. Eine einzelne Abweichung ist eine Nachzahlung, keine Erhöhung, und als
    /// „teurer geworden" gemeldet wäre sie ein Fehlalarm im Monatsrhythmus.
    ///
    /// Ebenfalls draußen: Änderungen unter einem Prozent. Die gibt es, sie sind
    /// Rundung oder Gebührenanteil, und niemand will dafür einen Hinweis.
    static func preisaenderung(_ buchungen: [(datum: Date, betrag: Double)]) -> Preisaenderung? {
        let sortiert = buchungen.sorted { $0.datum < $1.datum }
        guard sortiert.count >= 3 else { return nil }
        func cent(_ w: Double) -> Int { Int((w * 100).rounded()) }

        let neu = sortiert[sortiert.count - 1].betrag
        var lauf = sortiert.count - 1
        while lauf > 0, cent(sortiert[lauf - 1].betrag) == cent(neu) { lauf -= 1 }

        // Mindestens zwei Buchungen auf dem neuen Niveau, mindestens eine davor.
        guard sortiert.count - lauf >= 2, lauf >= 1 else { return nil }

        let alt = sortiert[lauf - 1].betrag
        guard cent(alt) != cent(neu), alt > 0, abs(neu - alt) / alt >= 0.01 else { return nil }
        return Preisaenderung(alt: alt, neu: neu, seit: sortiert[lauf].datum)
    }

    /// Der Mandatsschlüssel einer Buchung, falls die Bank ihn liefert.
    ///
    /// Gläubiger-ID **und** Mandatsreferenz: Die Mandatsreferenz allein ist nur
    /// innerhalb eines Gläubigers eindeutig, zwei Anbieter dürfen dieselbe vergeben.
    static func mandatsschluessel(_ tx: TransactionsResponse.Transaction) -> String? {
        guard let mandat = tx.mandateId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !mandat.isEmpty else { return nil }
        let glaeubiger = tx.creditorId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "m:\(glaeubiger):\(mandat)"
    }

    /// Steht hinter dieser Gruppe **ein** SEPA-Mandat?
    ///
    /// Bewusst keine Gruppierung über das Mandat, sondern nur ein Beleg für eine
    /// bestehende Gruppe. Eine Umstellung des Schlüssels zerrisse nach dem Update
    /// jeden Posten in zwei: Vor der Umstellung gespeicherte Buchungen tragen kein
    /// Mandat, frisch abgerufene schon, und das Feld kommt nur über einen neuen
    /// Abruf, also rund 90 Tage tief. Gemessen am 19.11.2026: vier doppelte Posten
    /// bei einem Konto, und ein Sammeleintrag aus 23 fremden Buchungen, sobald
    /// mandatlose Zeilen ein Mandat erben durften.
    ///
    /// Verlangt wird **Einigkeit**, nicht Vollständigkeit: Mindestens eine Buchung
    /// mit Mandat, und keine zweite mit einem anderen. Zwei Verträge beim selben
    /// Anbieter belegen damit nichts — richtig so, sie sind ja auch nicht ein Abo.
    static func istMandatsgruppe(_ transactions: [TransactionsResponse.Transaction]) -> Bool {
        let mandate = Set(transactions.compactMap(mandatsschluessel))
        guard mandate.count == 1 else { return false }
        return betraegeBildenStufen(transactions.map { abs($0.parsedAmount) })
    }

    /// Bilden die Beträge **Stufen** statt beliebiger Werte?
    ///
    /// Ein Mandat belegt die Identität, nicht den Charakter: PayPal, Amazon und die
    /// Bahn ziehen jeden Einkauf über dasselbe Mandat ein. Ein Abo erkennt man daran,
    /// dass sich wenige Beträge **wiederholen** — eine Versicherung aus dem
    /// 2-Jahres-Export: 27 Buchungen, drei Beträge, also jährliche Anpassungen. Eine
    /// BahnCard-Gruppe: fünf Buchungen, fünf Beträge.
    ///
    /// Ohne diese Schranke holte das Mandat genau die Sammelposten herein, die es
    /// draußen halten soll — gemessen am 19.11.2026 an PayPal (4 Buchungen, 4 Beträge)
    /// und der Bahn (5 und 5).
    static func betraegeBildenStufen(_ betraege: [Double]) -> Bool {
        let stufen = Set(betraege.map { ($0 * 100).rounded() }).count
        guard betraege.count >= 4 else { return stufen <= 2 }
        return stufen * 2 <= betraege.count
    }

    /// Ist der Posten beendet?
    ///
    /// Ein Abo, das zwei Zahlungsabstände lang nicht mehr gebucht wurde, läuft nicht
    /// mehr. Gemeldet am 19.11.2026: ein gekündigter Dienst stand Monat für Monat
    /// weiter in „Abos & Verträge" und zählte in jeder Summe mit, weil die Erkennung
    /// nur auf die Vergangenheit sieht und nie fragt, ob seitdem etwas gekommen ist.
    ///
    /// Gemessen wird am **eigenen** Rhythmus, nicht an zwei Kalendermonaten: Ein
    /// Jahresbeitrag ist nach vier Monaten Stille nicht beendet, sondern pünktlich.
    /// Die Untergrenze von 62 Tagen sorgt dafür, dass ein monatlicher Posten erst nach
    /// **zwei** ausgefallenen Buchungen verschwindet, nicht schon beim ersten
    /// verspäteten Einzug.
    static func istBeendet(letzteBuchung: Date,
                           abstandTage: Double,
                           jetzt: Date,
                           kalender: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        let vergangen = kalender.dateComponents([.day], from: letzteBuchung, to: jetzt).day ?? 0
        let abstand = abstandTage > 0 ? abstandTage : 31
        return Double(vergangen) > max(2 * abstand, 62)
    }

    /// Größte Abweichung vom Durchschnitt, in Euro und anteilig. Nach mindestens drei Beträgen darf
    /// einmal ein neuer Preis kommen, höchstens 50 % daneben; dann zählt jede Stufe für sich.
    static func schwankung(_ betraege: [Double]) -> (euro: Double, anteil: Double) {
        func einer(_ b: ArraySlice<Double>) -> (euro: Double, anteil: Double) {
            let mittel = b.reduce(0, +) / Double(max(b.count, 1))
            let abweichung = b.map { abs($0 - mittel) }.max() ?? 0
            return (abweichung, mittel > 0 ? abweichung / mittel : 1)
        }
        var beste = einer(betraege[...])
        for i in betraege.indices.dropFirst(3) where abs(betraege[i] - betraege[i - 1]) <= betraege[i - 1] * 0.5 {
            let a = einer(betraege[..<i]), b = einer(betraege[i...])
            // Nur eine echte Stufe: Beide Seiten müssen für sich gleich bleiben.
            guard a.anteil <= 0.05, b.anteil <= 0.05, max(a.anteil, b.anteil) < beste.anteil else { continue }
            beste = a.anteil >= b.anteil ? a : b
        }
        return beste
    }

    private static func scoreGroup(merchantKey: String,
                                   transactions: [TransactionsResponse.Transaction],
                                   jetzt: Date) -> SubscriptionCandidate? {
        // Dauerauftrag: die Bank bestätigt die Wiederkehr. Nur dann genügt EINE
        // Buchung — die Zwei-Buchungen-Regel ist sonst das einzige, was einen
        // beliebigen Einmalkauf davon abhält, als Abo zu gelten.
        let isStandingOrder = BookingType.containsStandingOrder(transactions)
        guard transactions.count >= 2 || isStandingOrder else { return nil }

        // Der Schlüssel trägt zwei Zusätze, die niemand lesen will: hinter „|" die
        // IBAN oder Kundennummer, hinter „#" die Vertragsnummer aus
        // `nachVertragsnummerGeteilt`. Beide gehören in die Identität, nicht in den
        // Namen — sonst steht „Provinzial#L111505192" in der Liste.
        let merchantName = String(merchantKey.prefix(while: { $0 != "|" && $0 != "#" }))
        let lowerKey = merchantName.lowercased()

        // Aggregators are never candidates on their own
        for p in aggregatorPatterns where lowerKey.contains(p) { return nil }

        let cal = Calendar(identifier: .gregorian)
        let amounts = transactions.map { abs($0.parsedAmount) }
        let dates: [Date] = transactions
            .compactMap { tx -> Date? in
                guard let s = tx.bookingDate ?? tx.valueDate else { return nil }
                return isoFormatter.date(from: s)
            }
            .sorted()

        guard !dates.isEmpty else { return nil }

        // Datum und Betrag gehören paarweise zusammen. `dates` ist sortiert und
        // `amounts` nicht — die beiden zu verzippen ergäbe erfundene Preisstufen.
        let datumUndBetrag: [(datum: Date, betrag: Double)] = transactions.compactMap { tx in
            guard let s = tx.bookingDate ?? tx.valueDate, let d = isoFormatter.date(from: s)
            else { return nil }
            return (d, abs(tx.parsedAmount))
        }

        let avgAmount = amounts.reduce(0, +) / Double(amounts.count)
        let category = FixedCostsAnalyzer.categoryForMerchant(merchantName)

        // Ein neuer Preis nach gleichbleibenden Beträgen ist keine Schwankung: gemessen wird je Preisstufe.
        let (maxDev, relVar) = schwankung(datumUndBetrag.sorted { $0.datum < $1.datum }.map(\.betrag))

        // Amount ceiling — higher for obligations and savings.
        //
        // Der Deckel soll teure EINMALKÄUFE fernhalten, nicht teure VERPFLICHTUNGEN.
        // Die pauschalen 600 € für alles ohne bekannte Marke trafen aber genau
        // letztere: Miete, Kreditrate oder Kita-Beitrag gehen an Privatpersonen und
        // kleine Firmen, die in keiner Marken-Tabelle stehen — sie fielen damit
        // grundsätzlich aus „Abos & Verträge" heraus, obwohl sie die verlässlichsten
        // wiederkehrenden Posten überhaupt sind. (Die Standard-Ansicht kennt
        // „Miete" und „Kreditrate" sogar als Kategorien.)
        //
        // Statt den Deckel pauschal anzuheben, wächst er mit der BELEGLAGE: nur wenn
        // die Wiederkehr belastbar ist, darf der Betrag groß sein. Ein einzelner
        // teurer Kauf hat weder Dauerauftrags-Kennung noch drei gleich hohe
        // Buchungen im Monatsrhythmus und bleibt damit weiterhin draußen.
        let baseLimit: Double = {
            switch category {
            case .finance:               return 5000.0
            case .insurance, .utilities: return 2000.0
            default:
                let isHousing = ["wohnungsbau", "mietverwaltung", "hausverwaltung"].contains { lowerKey.contains($0) }
                return isHousing ? 3000.0 : 600.0
            }
        }()
        // Starke Belege: von der Bank als Dauerauftrag gebucht ODER mindestens drei
        // Buchungen mit nahezu identischem Betrag (≤ 5 % Abweichung).
        // Eine Mandatsgruppe belegt ihre Wiederkehr über die Identität, nicht über den
        // Betrag: Dieselbe Lastschrift beim selben Gläubiger, und zwar genau die, die
        // die Bank selbst zusammenführt. Eine Preiserhöhung darf sie deshalb nicht
        // entwerten — das ist der ganze Punkt daran.
        let ueberMandat = istMandatsgruppe(transactions)
        // Sagt der Verwendungszweck selbst „monatlich", ist das ein Beleg, auch bei nur zwei
        // Buchungen. Audit-Gegencheck b11c407: 970 EUR „monatlicher Unterhalt", zweimal im
        // Abstand von 32 Tagen, scheiterten am 600-EUR-Deckel. Gleichbleibender Betrag
        // vorausgesetzt, sonst belegt das Wort keinen festen Posten.
        let ausdruecklichMonatlich = relVar <= 0.05 && transactions.contains {
            ($0.remittanceInformation ?? []).joined(separator: " ").lowercased().contains("monatlich")
        }
        let strongEvidence = isStandingOrder || ueberMandat || ausdruecklichMonatlich
            || (transactions.count >= 3 && relVar <= 0.05)
        let amountLimit = strongEvidence ? max(baseLimit, 5000.0) : baseLimit
        guard avgAmount <= amountLimit else { return nil }

        // Wider tolerance for categories with variable billing
        let varianceTol: Double = {
            switch category {
            case .telecom, .transport, .finance, .insurance, .utilities: return 0.30
            default: return 0.15
            }
        }()
        // Über ein Mandat gruppiert zählt der Betrag nicht mehr als Beleg: Die
        // Identität steht fest, und eine Preiserhöhung ist genau das, was man sehen
        // will — nicht ein Grund, den Posten fallen zu lassen.
        let amountOK = ueberMandat || relVar <= varianceTol || maxDev <= 2.0

        var intervals: [Int] = []
        for i in 1..<dates.count {
            intervals.append(cal.dateComponents([.day], from: dates[i - 1], to: dates[i]).day ?? 0)
        }
        let avgInterval = intervals.isEmpty ? 0.0 : Double(intervals.reduce(0, +)) / Double(intervals.count)
        // Durchschnitt oder Monatstakt: Ein ausgefallener Monat verdoppelt einen Abstand
        // und schiebt den Durchschnitt über 35 Tage (Samsung, 4,99 zehnmal in 13 Monaten:
        // Durchschnitt 44 Tage). Siehe `imMonatstakt`.
        let isMonthly = (25...35).contains(avgInterval) || imMonatstaktOderZuletzt(intervals.map(Double.init))

        // Beendet heißt raus, und zwar bevor irgendeine Summe ihn mitzählt.
        if let letzte = dates.last,
           istBeendet(letzteBuchung: letzte, abstandTage: avgInterval, jetzt: jetzt) { return nil }

        let daysOfMonth = dates.map { cal.component(.day, from: $0) }
        let daySpread = (daysOfMonth.max() ?? 0) - (daysOfMonth.min() ?? 0)

        let remittanceSample = (transactions.first?.remittanceInformation ?? []).joined(separator: " ")
        let cancellationEntry = CancellationLinks.find(merchant: merchantName, remittance: remittanceSample)
        let isKnownSubCategory = [PaymentCategory.streaming, .software, .membership,
                                   .telecom, .finance, .insurance, .utilities].contains(category)

        let firstTokens = transactions.compactMap {
            ($0.remittanceInformation ?? []).first?
                .lowercased().components(separatedBy: .whitespaces).first
        }.filter { !$0.isEmpty }
        let remittanceSimilar = Set(firstTokens).count <= 2

        var s = 3
        if transactions.count >= 3 { s += 3 }
        // Takt: monatlich wie bisher, sonst über dieselbe Einordnung wie die Fixkosten.
        // Bis 2.3.1 kannte dieser Erkenner nur „monatlich" und „unregelmäßig", und ein
        // Quartalsbeitrag zählte in der Statistik als 0. Audit vom 20.11.2026: der
        // Rundfunkbeitrag, 55,08 alle drei Monate, ist eine Monatsrücklage von 18,36.
        // Vierteljährlich und jährlich gelten erst ab drei Buchungen als belegt; aus zwei
        // Käufen im Jahresabstand soll kein Jahresabo werden.
        let takt: PaymentFrequency = isMonthly ? .monthly
            : FixedCostsAnalyzer.determineFrequency(dates: dates, cal: cal)
        let taktBelegt = takt == .monthly || (takt != .irregular && transactions.count >= 3)
        if taktBelegt             { s += 3 }
        if amountOK               { s += 2 }
        if remittanceSimilar      { s += 2 }
        if cancellationEntry != nil || isKnownSubCategory { s += 2 }
        if daySpread <= 5         { s += 1 }
        if !amountOK              { s -= 3 }
        if takt == .irregular && !intervals.isEmpty { s -= 2 }
        // Von der Bank bestätigte Wiederkehr wiegt schwerer als jedes abgeleitete
        // Signal — und gleicht aus, dass eine einzelne Buchung weder Intervall noch
        // Betragskonstanz belegen kann.
        if isStandingOrder        { s += 3 }

        guard s >= 7 else { return nil }

        let lastTx = transactions.max { ($0.bookingDate ?? "") < ($1.bookingDate ?? "") }
        let lastAmount = abs(lastTx?.parsedAmount ?? avgAmount)
        let displayName = cancellationEntry?.displayName ?? merchantName

        return SubscriptionCandidate(
            id: merchantKey,
            displayName: displayName,
            averageAmount: avgAmount,
            lastAmount: lastAmount,
            lastDate: dates.last ?? Date(),
            cadence: taktBelegt ? takt : .irregular,
            occurrences: transactions.count,
            confidence: s,
            hasCancellationLink: cancellationEntry != nil,
            cancellationEntry: cancellationEntry,
            category: category,
            matchedTransactions: transactions.sorted { ($0.bookingDate ?? "") > ($1.bookingDate ?? "") },
            // Nur über ein Mandat, sonst meldete jede Gruppe mit zwei Händlernamen eine
            // Erhöhung, die es nie gab.
            preisaenderung: ueberMandat ? preisaenderung(datumUndBetrag) : nil,
            istUmbuchung: transactions.allSatisfy { tx in
                TransactionCategorizer.istUmbuchung(
                    amount: tx.parsedAmount,
                    empfaenger: tx.creditor?.name,
                    absender: tx.debtor?.name,
                    gegenseiteIban: tx.creditor?.iban,
                    istLastschrift: TransactionCategorizer.istLastschrift(
                        bankTransactionCode: tx.bankTransactionCode,
                        additionalInformation: tx.additionalInformation))
            }
        )
    }
}
