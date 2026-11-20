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
    /// Ein Abo über einen Zahlungsdienst, zwischen Einzelkäufen beim selben Anbieter.
    ///
    /// Gemessen am 20.11.2026: Über Klarna laufen das Claude-Abo (107,10 EUR, monatlich)
    /// und Käufe beim selben Anbieter (5,95 bis 45,52 EUR, unregelmäßig) unter einem
    /// Namen. Als eine Gruppe ergaben sie „38,64 EUR, 33×", also weder den Preis des
    /// Abos noch eine Zahl, die irgendetwas bedeutet.
    ///
    /// Kern sind die Beträge, die mindestens dreimal im Monatsrhythmus wiederkehren
    /// (Median der Abstände 25 bis 35 Tage). Dazu kommen:
    ///
    /// - **davor** Buchungen, die höchstens 20 % von einem Kernbetrag abweichen. Eine
    ///   frühere Preisstufe (98,03 vor 107,10) gehört zum Abo, ein Kauf über 5,95 nicht.
    /// - **danach** die Fortsetzung im Rhythmus, egal zu welchem Betrag: je Schritt die
    ///   Buchung 20 bis 40 Tage später, deren Betrag dem letzten am nächsten liegt.
    ///   Ein Betragsfenster wäre hier falsch. Gemessen am selben Tag: Gamma wurde von
    ///   10,00 auf 7,00 billiger, ein 20-%-Fenster schnitt die beiden neuen Buchungen
    ///   ab, das Abo sah zwei Monate alt aus und galt als beendet.
    ///
    /// Gibt es keinen Kern, bleibt die Gruppe unverändert. Nur Sammelposten (`|agg`):
    /// Lastschriften trennt schon die IBAN oder die Vertragsnummer.
    ///
    /// shortcut: endet das Abo und gehen Einzelkäufe im Monatsabstand weiter, hält die
    /// Fortsetzung sie für das Abo. Erst ändern, wenn das in echten Daten auftaucht.
    static func aboAusSammelposten(
        _ gruppen: [String: [TransactionsResponse.Transaction]]
    ) -> [String: [TransactionsResponse.Transaction]] {
        var ergebnis = gruppen
        for (schluessel, buchungen) in gruppen where schluessel.hasSuffix("|agg") {
            let nachBetrag = Dictionary(grouping: buchungen) { Int((abs($0.parsedAmount) * 100).rounded()) }
            let kern = nachBetrag.filter { _, teil in
                guard teil.count >= 3 else { return false }
                let daten = teil.compactMap { isoFormatter.date(from: $0.bookingDate ?? $0.valueDate ?? "") }.sorted()
                let abstaende = zip(daten, daten.dropFirst()).map { $1.timeIntervalSince($0) / 86_400 }.sorted()
                guard !abstaende.isEmpty else { return false }
                return (25...35).contains(abstaende[abstaende.count / 2])
            }.keys.map { Double($0) / 100 }
            guard !kern.isEmpty else { continue }
            func datum(_ tx: TransactionsResponse.Transaction) -> Date? {
                isoFormatter.date(from: tx.bookingDate ?? tx.valueDate ?? "")
            }
            var abo = buchungen.filter { tx in
                let betrag = abs(tx.parsedAmount)
                // Echt kleiner: 15,00 neben 12,50 liegt genau bei 20 % und ist ein Kauf.
                return kern.contains { abs(betrag - $0) < $0 * 0.2 }
            }
            // Fortsetzung im Rhythmus, unabhängig vom Betrag.
            while let letzte = abo.compactMap({ tx in datum(tx).map { (tx, $0) } }).max(by: { $0.1 < $1.1 }) {
                let naechste = buchungen.compactMap { tx -> (TransactionsResponse.Transaction, Double)? in
                    guard let d = datum(tx) else { return nil }
                    let tage = d.timeIntervalSince(letzte.1) / 86_400
                    return (20...40).contains(tage) ? (tx, tage) : nil
                }.min { abs(abs($0.0.parsedAmount) - abs(letzte.0.parsedAmount))
                      < abs(abs($1.0.parsedAmount) - abs(letzte.0.parsedAmount)) }
                guard let naechste else { break }
                abo.append(naechste.0)
            }
            if abo.count < buchungen.count { ergebnis[schluessel] = abo }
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
    /// **Geteilt wird nur, wenn jede Seite für sich wiederkehrend bliebe**, also
    /// mindestens zwei Buchungen behält. Eine Rechnungsnummer, die sich jeden Monat
    /// ändert, zerlegte eine Gruppe sonst in lauter Einzelstücke, und die fallen aus
    /// der Erkennung heraus: Aus einem halb erkannten Posten würde gar keiner.
    static func nachVertragsnummerGeteilt(
        _ gruppen: [String: [TransactionsResponse.Transaction]]
    ) -> [String: [TransactionsResponse.Transaction]] {
        var ergebnis: [String: [TransactionsResponse.Transaction]] = [:]
        for (schluessel, buchungen) in gruppen {
            guard buchungen.count >= 4 else { ergebnis[schluessel] = buchungen; continue }
            var nachNummer: [String: [TransactionsResponse.Transaction]] = [:]
            for tx in buchungen {
                guard let nr = vertragsnummer((tx.remittanceInformation ?? []).joined(separator: " "))
                else { nachNummer = [:]; break }
                nachNummer[nr, default: []].append(tx)
            }
            guard nachNummer.count >= 2, nachNummer.values.allSatisfy({ $0.count >= 2 }) else {
                ergebnis[schluessel] = buchungen
                continue
            }
            for (nr, teil) in nachNummer { ergebnis["\(schluessel)#\(nr)"] = teil }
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
            // Refunds and returns are never candidates
            if rem.contains("erstattung") || rem.contains("rückzahlung") || rem.contains("retoure") { return false }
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
                    key = "\(merchant)|\(custId)"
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

        let maxDev = amounts.map { abs($0 - avgAmount) }.max() ?? 0
        let relVar = avgAmount > 0 ? maxDev / avgAmount : 1.0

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
        let strongEvidence = isStandingOrder || ueberMandat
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
        let isMonthly = avgInterval >= 25 && avgInterval <= 35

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
        if isMonthly              { s += 3 }
        if amountOK               { s += 2 }
        if remittanceSimilar      { s += 2 }
        if cancellationEntry != nil || isKnownSubCategory { s += 2 }
        if daySpread <= 5         { s += 1 }
        if !amountOK              { s -= 3 }
        if !isMonthly && !intervals.isEmpty { s -= 2 }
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
            cadence: isMonthly ? .monthly : .irregular,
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
