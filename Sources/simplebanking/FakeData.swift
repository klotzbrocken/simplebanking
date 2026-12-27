import Foundation

enum FakeData {
    // MARK: - Standard Merchants (variable transactions)
    // Profile 0: Supermarkt, Tankstelle, Apotheke, Post
    static let merchants = [
        "REWE Markt GmbH",
        "EDEKA",
        "Lidl",
        "Aldi Süd",
        "Penny Markt",
        "Apotheke am Markt",
        "Aral Tankstelle",
        "Shell Tankstelle",
        "Deutsche Post AG",
        "Bäckerei Stadtbäcker"
    ]

    // Profile 1: City-Lifestyle, Delivery, Fashion
    private static let merchantsProfile1 = [
        "Starbucks Coffee",
        "Lieferando.de GmbH",
        "ABOUT YOU GmbH",
        "Zalando SE",
        "McDonald's Deutschland",
        "Subway",
        "dm-drogerie markt",
        "Rossmann GmbH",
        "Rewe City",
        "HelloFresh SE"
    ]

    // Profile 2: Heimwerken, Gesundheit, Fachhandel
    private static let merchantsProfile2 = [
        "Bauhaus AG",
        "OBI GmbH & Co. KG",
        "Hornbach",
        "MediaMarkt",
        "Saturn Electro",
        "IKEA Deutschland GmbH",
        "Fielmann AG",
        "DocMorris",
        "Vitalsana Apotheke",
        "Hagebaumarkt"
    ]

    static let remittances = [
        "Kartenzahlung",
        "SEPA Lastschrift",
        "Überweisung",
        "Kontaktlos",
        "POS",
        "Rechnung",
        "Danke für Ihren Einkauf"
    ]

    // MARK: - Recurring Payments (for Fixkosten)

    /// Je Profil decken die Einnahmen im Monat ungefähr die Ausgaben, die zufälligen Käufe mitgezählt. Sonst läge das Konto
    /// rückwärts gerechnet weit im Minus.
    struct RecurringTemplate {
        let merchant: String
        let remittance: String
        let amount: Double          // Base amount
        let variance: Double        // Amount variance (0-1, e.g. 0.02 = ±2%)
        let dayOfMonth: Int         // Typical day of month (1-28)
        let category: String        // For grouping
    }

    // Profile 0: main account — salary, rent, streaming, phone
    static let recurringPayments: [RecurringTemplate] = [
        // Einnahmen
        RecurringTemplate(merchant: "Klotzbrocken AG",               remittance: "GEHALT",                       amount: -3450.00, variance: 0.01, dayOfMonth: 1,  category: "income"),
        // Wohnen & Dauerzahlungen
        RecurringTemplate(merchant: "Wohnungsbaugesellschaft Siegen", remittance: "MIETE INKL. NK",              amount: 850.00,   variance: 0,    dayOfMonth: 1,  category: "housing"),
        RecurringTemplate(merchant: "Privat Überweisung",            remittance: "UNTERHALT",                    amount: 500.00,   variance: 0,    dayOfMonth: 1,  category: "other"),
        RecurringTemplate(merchant: "Privat Überweisung",            remittance: "HAUSHALTSGELD",                amount: 800.00,  variance: 0,    dayOfMonth: 1,  category: "other"),
        // Kreditkarte (variable Abrechnung)
        RecurringTemplate(merchant: "Landesbank Hessen-Thüringen",   remittance: "KREDITKARTENABRECHNUNG",       amount: 480.00,   variance: 0.18, dayOfMonth: 3,  category: "payment"),
        // Streaming/Abo — direkte Creditor-Namen (kein PayPal-Routing, bessere Fixkosten-Erkennung)
        RecurringTemplate(merchant: "Netflix International B.V.",    remittance: "NETFLIX.COM",                  amount: 19.99,    variance: 0,    dayOfMonth: 15, category: "streaming"),
        RecurringTemplate(merchant: "Spotify AB",                    remittance: "SPOTIFY PREMIUM",              amount: 11.99,    variance: 0,    dayOfMonth: 1,  category: "streaming"),
        // Telecom
        RecurringTemplate(merchant: "Vodafone GmbH",                 remittance: "VERTRAGSRECHNUNG MOBILFUNK",  amount: 29.99,    variance: 0,    dayOfMonth: 20, category: "telecom"),
        RecurringTemplate(merchant: "freenet AG",                    remittance: "MOBILFUNK RECHNUNG",           amount: 19.99,    variance: 0,    dayOfMonth: 22, category: "telecom"),
        // Fitness
        RecurringTemplate(merchant: "McFit GmbH",                    remittance: "MITGLIEDSBEITRAG",             amount: 24.90,    variance: 0,    dayOfMonth: 15, category: "membership"),
    ]

    // Profile 1: daily/lifestyle account — subscriptions, online shopping
    private static let recurringPaymentsProfile1: [RecurringTemplate] = [
        RecurringTemplate(merchant: "Payment & Banking GmbH",        remittance: "GEHALT",                       amount: -1060.00, variance: 0.01, dayOfMonth: 15, category: "income"),
        RecurringTemplate(merchant: "Amazon EU S.a.r.l.",            remittance: "AMAZON PRIME MEMBERSHIP",      amount: 8.99,     variance: 0,    dayOfMonth: 5,  category: "streaming"),
        RecurringTemplate(merchant: "Disney+ (The Walt Disney Co.)", remittance: "DISNEY PLUS ABONNEMENT",       amount: 13.99,    variance: 0,    dayOfMonth: 3,  category: "streaming"),
        RecurringTemplate(merchant: "Apple Services",                remittance: "APPLE ONE SUBSCRIPTION",       amount: 19.95,    variance: 0,    dayOfMonth: 12, category: "streaming"),
        RecurringTemplate(merchant: "YouTube Premium",               remittance: "YOUTUBE PREMIUM ABONNEMENT",   amount: 23.99,    variance: 0,    dayOfMonth: 8,  category: "streaming"),
        RecurringTemplate(merchant: "O2 Online GmbH",               remittance: "VERTRAGSRECHNUNG MOBILFUNK",   amount: 34.99,    variance: 0,    dayOfMonth: 22, category: "telecom"),
        RecurringTemplate(merchant: "Urban Sports Club",             remittance: "MITGLIEDSBEITRAG M-PAKET",     amount: 59.90,    variance: 0,    dayOfMonth: 1,  category: "membership"),
        RecurringTemplate(merchant: "Claude.ai (Anthropic)",         remittance: "ANTHROPIC SUBSCRIPTION",       amount: 20.00,    variance: 0,    dayOfMonth: 7,  category: "software"),
    ]

    // Profile 2: bills/shared account — utilities, insurance, credit, software
    private static let recurringPaymentsProfile2: [RecurringTemplate] = [
        RecurringTemplate(merchant: "Fliegenfranz GmbH",                  remittance: "GEHALT",                      amount: -1330.00, variance: 0.01, dayOfMonth: 1,  category: "income"),
        // Versicherungen — enthalten "Versicherung" im Namen → knownServices-Pattern "versicherung"
        RecurringTemplate(merchant: "Hannoversche Versicherung",          remittance: "UNFALLVERSICHERUNG BEITRAG",  amount: 20.00,    variance: 0,    dayOfMonth: 1,  category: "insurance"),
        RecurringTemplate(merchant: "Gothaer Versicherung AG",            remittance: "HAUSRATVERSICHERUNG",         amount: 35.00,    variance: 0,    dayOfMonth: 1,  category: "insurance"),
        RecurringTemplate(merchant: "HUK-COBURG Versicherung",           remittance: "KFZ-HAFTPFLICHT UND KASKO",   amount: 52.30,    variance: 0,    dayOfMonth: 1,  category: "insurance"),
        RecurringTemplate(merchant: "DKV Deutsche Krankenversicherung",   remittance: "KV-ZUSATZVERSICHERUNG",       amount: 30.00,    variance: 0,    dayOfMonth: 1,  category: "insurance"),
        RecurringTemplate(merchant: "BARMENIA Versicherungen",            remittance: "ZAHNZUSATZVERSICHERUNG",      amount: 5.99,     variance: 0,    dayOfMonth: 1,  category: "insurance"),
        // Kredit
        RecurringTemplate(merchant: "C24 Bank GmbH",                     remittance: "KREDITRATE",                  amount: 450.00,   variance: 0,    dayOfMonth: 15, category: "finance"),
        // Versorger
        RecurringTemplate(merchant: "Stadtwerke Siegen GmbH",            remittance: "STROM ABSCHLAG",              amount: 89.00,    variance: 0,    dayOfMonth: 28, category: "utilities"),
        RecurringTemplate(merchant: "Stadtwerke Siegen GmbH",            remittance: "GAS ABSCHLAG",                amount: 67.00,    variance: 0,    dayOfMonth: 28, category: "utilities"),
        // Transport
        RecurringTemplate(merchant: "DB Vertrieb GmbH",                  remittance: "DEUTSCHLANDTICKET",           amount: 49.00,    variance: 0,    dayOfMonth: 1,  category: "transport"),
        // Software/Medien
        RecurringTemplate(merchant: "Apple Services",                     remittance: "APPLE ICLOUD+ 200GB",         amount: 2.99,     variance: 0,    dayOfMonth: 8,  category: "software"),
        RecurringTemplate(merchant: "HD Plus GmbH",                       remittance: "HD PLUS ABONNEMENT",          amount: 6.99,     variance: 0,    dayOfMonth: 10, category: "streaming"),
        RecurringTemplate(merchant: "IONOS SE",                           remittance: "WEBHOSTING RECHNUNG",         amount: 20.00,    variance: 0,    dayOfMonth: 14, category: "software"),
    ]

    private static let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        // Mit GMT stünde das Gehalt vom 1. am letzten Tag des Vormonats.
        fmt.timeZone = .current
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt
    }()
    
    // MARK: - Demo Transaction Generation (90 days with recurring)

    static func generateDemoTransactions(seed: inout UInt64, days: Int = 365) -> [TransactionsResponse.Transaction] {
        generateDemoTransactions(seed: &seed, days: days, slotProfile: 0)
    }

    // slotProfile: 0 = main account, 1 = daily/lifestyle, 2 = bills/shared
    static func generateDemoTransactions(seed: inout UInt64, days: Int = 90, slotProfile: Int, heute today: Date = Date()) -> [TransactionsResponse.Transaction] {
        let templates: [RecurringTemplate]
        let varMerchants: [String]
        switch slotProfile {
        case 1:
            templates = recurringPaymentsProfile1
            varMerchants = merchantsProfile1
        case 2:
            templates = recurringPaymentsProfile2
            varMerchants = merchantsProfile2
        default:
            templates = recurringPayments
            varMerchants = merchants
        }

        var transactions: [TransactionsResponse.Transaction] = []
        let cal = Calendar(identifier: .gregorian)
        let boundedDays = max(1, days)

        guard let startDate = cal.date(byAdding: .day, value: -(boundedDays - 1), to: today) else {
            return []
        }

        // Generate each recurring template exactly once per month in the time range.
        for monthStart in monthsInRange(from: startDate, to: today, calendar: cal) {
            for template in templates {
                var comps = cal.dateComponents([.year, .month], from: monthStart)
                comps.day = min(template.dayOfMonth, daysInMonth(monthStart))
                guard let recurringDate = cal.date(from: comps) else { continue }
                guard recurringDate >= startDate && recurringDate <= today else { continue }

                // Always consume one seed step so per-slot amounts differ
                var amount = template.amount
                let varianceFactor = template.variance > 0
                    ? 1.0 + (nextDouble(&seed) * 2 - 1) * template.variance
                    : { let _ = nextDouble(&seed); return 1.0 }()
                amount *= varianceFactor
                // Abo teurer: die letzten beiden Abbuchungen. Erst die zweite belegt den neuen Preis.
                if template.merchant.hasPrefix("Netflix"), let ab = cal.date(byAdding: .month, value: -2, to: today), recurringDate > ab { amount = 25.99 }

                let isIncome = amount < 0
                let txAmount = isIncome ? abs(amount) : -amount
                let amountStr = String(format: "%.2f", txAmount)
                let dateStr = formatDate(recurringDate)
                let merchantIBAN = consistentIBAN(for: template.merchant + template.remittance)
                // Miete, Unterhalt und Haushaltsgeld überweist man selbst; Abos, Verträge
                // und Raten zieht der Anbieter ein. Sonst bliebe die Lastschriften-Ansicht leer.
                let istLastschrift = !isIncome && !["housing", "other"].contains(template.category)

                var tx = TransactionsResponse.Transaction(
                    bookingDate: dateStr,
                    valueDate: dateStr,
                    status: "Booked",
                    endToEndId: UUID().uuidString,
                    amount: TransactionsResponse.Amount(currency: "EUR", amount: amountStr),
                    creditor: isIncome ? nil : TransactionsResponse.Party(name: template.merchant, iban: merchantIBAN, bic: "COBADEFFXXX"),
                    debtor: isIncome ? TransactionsResponse.Party(name: template.merchant, iban: merchantIBAN, bic: "COBADEFFXXX") : nil,
                    remittanceInformation: [template.remittance],
                    additionalInformation: isIncome ? "LOHN/GEHALT" : (istLastschrift ? "SEPA-LASTSCHRIFT" : "DAUERAUFTRAG"),
                    purposeCode: isIncome ? "SALA" : "RINP"
                )
                if istLastschrift {
                    tx.creditorId = demoGlaeubigerId(for: template.merchant)
                    tx.mandateId = "MD-" + String(demoGlaeubigerId(for: template.merchant + template.remittance).suffix(8))
                }
                transactions.append(tx)
            }
        }

        // Add random variable transactions
        // Profile 1 (daily spending) gets more frequent random transactions
        let chancePerDay: Double = slotProfile == 1 ? 0.7 : (slotProfile == 0 ? 0.55 : 0.4)
        for daysAgo in 0..<boundedDays {
            guard let date = cal.date(byAdding: .day, value: -daysAgo, to: today) else { continue }
            let dateStr = formatDate(date)
            let numRandom = 1 + Int(nextDouble(&seed) * 2)
            for _ in 0..<numRandom {
                if nextDouble(&seed) > chancePerDay { continue }
                let sign = nextDouble(&seed) < 0.90 ? -1.0 : 1.0
                let value = randomEUR(seed: &seed, min: 3.50, max: 65.0)
                let amountStr = String(format: "%.2f", sign * value)
                let merchant = pick(varMerchants, seed: &seed)
                let rem = pick(remittances, seed: &seed)
                let tx = TransactionsResponse.Transaction(
                    bookingDate: dateStr,
                    valueDate: dateStr,
                    status: "Booked",
                    endToEndId: UUID().uuidString,
                    amount: TransactionsResponse.Amount(currency: "EUR", amount: amountStr),
                    creditor: sign < 0 ? TransactionsResponse.Party(name: merchant, iban: generateIBAN(&seed), bic: "COBADEFFXXX") : nil,
                    debtor: sign > 0 ? TransactionsResponse.Party(name: merchant, iban: generateIBAN(&seed), bic: "COBADEFFXXX") : nil,
                    remittanceInformation: [rem],
                    additionalInformation: pick(["ÜBERWEISUNG", "KARTENZAHLUNG", "KARTENZAHLUNG"], seed: &seed),
                    purposeCode: pick(["DCRD", "OTHR", "IDCP"], seed: &seed)
                )
                transactions.append(tx)
            }
        }

        // Inject demo anomalies for Attention Inbox testing (only main account)
        if slotProfile == 0 {
            transactions += demoAnomalyTransactions(ab: startDate, heute: today)
        }

        transactions.sort { ($0.bookingDate ?? "") > ($1.bookingDate ?? "") }
        return transactions
    }

    // MARK: - Demo Anomalies (Attention Inbox test data)

    /// Injects realistic anomalies so the Attention Inbox has something to show in demo mode.
    /// - Neuer Händler:       Decathlon, first time ever
    /// - Doppelte Abbuchung:  Aral Tankstelle, identical €78.50 twice on the same day
    /// - Quartalsvertrag:     Haftpflicht, for “was im Jahr kommt”
    private static func demoAnomalyTransactions(ab start: Date, heute now: Date) -> [TransactionsResponse.Transaction] {
        let cal  = Calendar.current
        func daysAgo(_ n: Int) -> String {
            formatDate(cal.date(byAdding: .day, value: -n, to: now) ?? now)
        }
        func expenseTx(merchant: String, iban: String, remittance: String, amount: Double, date: String, addInfo: String = "SEPA-LASTSCHRIFT") -> TransactionsResponse.Transaction {
            var tx = TransactionsResponse.Transaction(
                bookingDate: date, valueDate: date, status: "Booked",
                endToEndId: UUID().uuidString,
                amount: TransactionsResponse.Amount(currency: "EUR", amount: String(format: "-%.2f", amount)),
                creditor: TransactionsResponse.Party(name: merchant, iban: iban, bic: "COBADEFFXXX"),
                debtor: nil,
                remittanceInformation: [remittance],
                additionalInformation: addInfo,
                purposeCode: "RINP"
            )
            if addInfo.contains("LASTSCHRIFT") { tx.creditorId = demoGlaeubigerId(for: merchant) }
            return tx
        }

        // Mitte Februar, Mai, August und November
        let quartal = monthsInRange(from: start, to: now, calendar: cal).filter { cal.component(.month, from: $0) % 3 == 2 }
            .compactMap { cal.date(byAdding: .day, value: 14, to: $0) }.filter { $0 >= start && $0 <= now }
            .map { expenseTx(merchant: "Fliegenfranz Versicherung AG", iban: "DE89370400440000055501", remittance: "HAFTPFLICHTVERSICHERUNG", amount: 41.70, date: formatDate($0)) }

        return quartal + [
            // Neuer Händler: Decathlon — bisher nie aufgetaucht
            expenseTx(merchant: "Decathlon GmbH",
                      iban: "DE89370400440000123456",
                      remittance: "Kartenzahlung DECATHLON",
                      amount: 89.95,
                      date: daysAgo(2),
                      addInfo: "KARTENZAHLUNG"),

            // Doppelte Abbuchung: Aral, gleicher Tag, Betrag und Text
            expenseTx(merchant: "Aral Tankstelle",
                      iban: "DE89500400600000044401",
                      remittance: "Kartenzahlung ARAL",
                      amount: 78.50,
                      date: daysAgo(2),
                      addInfo: "KARTENZAHLUNG"),
            expenseTx(merchant: "Aral Tankstelle",
                      iban: "DE89500400600000044401",
                      remittance: "Kartenzahlung ARAL",
                      amount: 78.50,
                      date: daysAgo(2),
                      addInfo: "KARTENZAHLUNG"),
        ]
    }

    // MARK: - Helper Functions
    
    static func randomEUR(seed: inout UInt64, min: Double, max: Double) -> Double {
        let r = nextDouble(&seed)
        return min + (max - min) * r
    }

    static func nextDouble(_ seed: inout UInt64) -> Double {
        // xorshift64*
        seed &+= 0x9E3779B97F4A7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        let v = Double(z & 0xFFFFFFFFFFFF) / Double(0x1000000000000) // 48-bit
        return min(0.999999, max(0.0, v))
    }

    static func pick<T>(_ xs: [T], seed: inout UInt64) -> T {
        let i = Int(nextDouble(&seed) * Double(xs.count))
        return xs[max(0, min(xs.count - 1, i))]
    }

    static func maskedIban(_ iban: String) -> String {
        guard iban.count >= 8 else { return "DE**" }
        let prefix = iban.prefix(4)
        let suffix = iban.suffix(4)
        return "\(prefix)••••••••\(suffix)"
    }
    
    private static func formatDate(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }

    private static func monthsInRange(from start: Date, to end: Date, calendar cal: Calendar) -> [Date] {
        guard let startMonth = cal.date(from: cal.dateComponents([.year, .month], from: start)),
              let endMonth = cal.date(from: cal.dateComponents([.year, .month], from: end)) else {
            return []
        }

        var months: [Date] = []
        var current = startMonth
        while current <= endMonth {
            months.append(current)
            guard let next = cal.date(byAdding: .month, value: 1, to: current) else { break }
            current = next
        }
        return months
    }
    
    private static func daysInMonth(_ date: Date) -> Int {
        let cal = Calendar(identifier: .gregorian)
        return cal.range(of: .day, in: .month, for: date)?.count ?? 28
    }
    
    private static func generateIBAN(_ seed: inout UInt64) -> String {
        let bankCode = String(format: "%08ld", Int(nextDouble(&seed) * 99999999))
        let accountNum = String(format: "%010ld", Int(nextDouble(&seed) * 9999999999))
        return "DE89\(bankCode)\(accountNum)"
    }
    
    /// Generates a consistent IBAN for a given merchant name (deterministic hash-based)
    /// IBAN eines Demo-Kontos: das bekannte Beispielkonto der Commerzbank Köln
    /// (DE89 3704 0044 0532 0130 00), je Konto um eins weitergezählt, mit echter
    /// Prüfziffer. „DE000…" sah in Screenshots erfunden aus.
    static func demoIBAN(index: Int) -> String {
        let bban = "37040044" + String(format: "%010d", 532_013_000 + index)
        // ISO 13616: BBAN + "DE00" als Ziffern (D=13, E=14), Rest mod 97.
        var rest = 0
        for ch in bban + "131400" { rest = (rest * 10 + Int(String(ch))!) % 97 }
        return "DE" + String(format: "%02d", 98 - rest) + bban
    }

    /// Erfundene, aber je Anbieter gleichbleibende Gläubiger-ID im deutschen Format.
    static func demoGlaeubigerId(for merchant: String) -> String {
        var hash: UInt64 = 5381
        for char in merchant.utf8 { hash = ((hash << 5) &+ hash) &+ UInt64(char) }
        return String(format: "DE%02dZZZ%011llu", Int(hash % 89) + 10, (hash >> 8) % 100_000_000_000)
    }

    private static func consistentIBAN(for merchant: String) -> String {
        // Simple hash of merchant name to create consistent IBAN
        var hash: UInt64 = 5381
        for char in merchant.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(char)
        }
        let bankCode = String(format: "%08ld", Int(hash % 99999999))
        let accountNum = String(format: "%010ld", Int((hash >> 32) % 9999999999))
        return "DE89\(bankCode)\(accountNum)"
    }
    
    /// Die Buchungen eines Demokontos, überall dieselben: Umsatzliste, Vorschau, CLI und MCP. Ein kürzeres Fenster ist ein
    /// Ausschnitt davon. Bis 2.5.2 würfelte die Liste eigene, und das Urteil daneben galt für andere Beträge.
    static func demoUmsaetze(seed: Int, profil: Int, slotId: String, tage: Int = TransactionsDatabase.demoHistorieTage,
                             heute: Date = Date()) -> [TransactionsResponse.Transaction] {
        var s = UInt64(bitPattern: Int64(truncatingIfNeeded: seed)) &+ UInt64(profil)
        let ab = formatDate(heute.addingTimeInterval(-86_400 * Double(tage - 1)))
        var txs = generateDemoTransactions(seed: &s, days: TransactionsDatabase.demoHistorieTage, slotProfile: profil, heute: heute)
            .filter { ($0.bookingDate ?? "") >= ab }
        for i in txs.indices { txs[i].slotId = slotId }
        return txs
    }

    /// Die Stände aller Demokonten, ebenfalls überall dieselben. Gezogen wird, wie tief das Konto im Monat geht, der Stand von heute
    /// folgt aus den Buchungen: Ein gezogener Stand von heute passte nur an einem Tag im Monat zu ihnen.
    static func demoSalden(seed: Int, anzahl: Int, heute: Date = Date()) -> [Double] {
        var s = UInt64(truncatingIfNeeded: seed)
        let kalender = Calendar.current, h = kalender.startOfDay(for: heute)
        return (0..<anzahl).map { profil in
            let buchungen = demoUmsaetze(seed: seed, profil: profil, slotId: "", heute: heute).map(\.regelbuchung)
                .compactMap { b in b.datum.map { Vorschau.Zahlung(datum: $0, cent: b.cent) } }
            let staende = Vorschau.tagesstaende(jetzt: 0, buchungen, tage: 365, heute: h, kalender)
            return demoTiefststand(seed: &s, slotProfile: profil) - Double(Vorschau.tiefststand(staende, heute: h, kalender) ?? 0) / 100
        }
    }

    private static func demoTiefststand(seed: inout UInt64, slotProfile: Int) -> Double {
        switch slotProfile {
        case 1: return randomEUR(seed: &seed, min: 150.0, max: 600.0)      // daily spending
        case 2: return randomEUR(seed: &seed, min: -1400.0, max: -1300.0)  // im Dispo, auch kurz nach dem Gehalt
        default: return randomEUR(seed: &seed, min: 900.0, max: 3000.0)    // main account
        }
    }

    /// Canonical salary day per demo profile — matches the recurring salary template.
    static func demoSalaryDay(slotProfile: Int) -> Int {
        switch slotProfile {
        case 1: return 15   // middle of month
        default: return 1   // beginning of month (profiles 0 and 2)
        }
    }

    /// Dispo limit for demo profiles — non-zero for profile 2 so the ring fills meaningfully.
    static func demoDispoLimit(slotProfile: Int) -> Int {
        slotProfile == 2 ? 2000 : 0
    }

    // MARK: - REWE eBon Demo

    /// Produktpool für den REWE-eBon-Demo. Namen treffen die Stichwörter des
    /// `ReweItemCategorizer`, damit Ring + Kategorien-Ansicht bunt aussehen.
    private static let reweDemoProducts: [(String, Int)] = [
        ("NEKTARINE GELB", 199), ("BANANE CHIQUITA", 159), ("AVOCADO", 129), ("SALAT KOPF", 99),
        ("TOMATEN RISPE", 249), ("KARTOFFELN 2KG", 299), ("APFEL ELSTAR", 219), ("PAPRIKA ROT", 179),
        ("RIND HACK 500G", 449), ("HAEHNCHENBRUST", 599), ("SALAMI", 199), ("BRATWURST", 329),
        ("MILCH 3,5%", 119), ("BUTTER", 239), ("GOUDA JUNG", 199), ("JOGHURT NATUR", 89), ("MOZZARELLA", 99),
        ("BROETCHEN 6ER", 149), ("VOLLKORNBROT", 269), ("CROISSANT", 79),
        ("COLA 1,5L", 149), ("APFELSAFT", 199), ("MINERALWASSER", 89), ("KAFFEE BOHNEN", 599),
        ("PILS 6ER", 449), ("WEIZEN BIER", 119), ("ROTWEIN", 499),
        ("CHIPS PAPRIKA", 169), ("SCHOKOLADE", 109), ("HARIBO GOLDBAEREN", 119), ("KEKSE", 149),
        ("PIZZA SALAMI TK", 299), ("EIS VANILLE", 249),
        ("SPUELMITTEL", 199), ("ZAHNPASTA", 149), ("KUECHENROLLE", 179),
        ("PFAND 0,25 EURO", 25),
    ]

    /// Erzeugt einen Satz Demo-Bons für einen REWE-eBon-Slot (für die eBon-UI).
    static func demoReweReceipts(slotId: String, seed: UInt64, count: Int = 12) -> [ReweReceipt] {
        var s = seed
        let iso = ISO8601DateFormatter()
        let now = Date()
        let cal = Calendar.current
        let nowStamp = iso.string(from: now)
        let cities = ["Siegen", "Köln", "Bonn"]
        var receipts: [ReweReceipt] = []
        for n in 0..<count {
            let daysAgo = n * 3 + Int(nextDouble(&s) * 2)
            guard let date = cal.date(byAdding: .day, value: -daysAgo, to: now) else { continue }
            let nItems = 3 + Int(nextDouble(&s) * 5)
            var items: [ReweLineItem] = []
            for _ in 0..<nItems {
                let p = pick(reweDemoProducts, seed: &s)
                items.append(ReweLineItem(name: p.0, quantity: nil, totalCents: p.1, taxCategory: nil))
            }
            let total = items.reduce(0) { $0 + $1.totalCents }
            receipts.append(ReweReceipt(
                slotId: slotId, receiptId: "demo-rewe-\(n)", timestamp: iso.string(from: date),
                totalCents: total, marketName: "REWE Markt", marketCity: cities[n % cities.count],
                cancelled: false, items: items, parsed: true, fetchedAt: nowStamp))
        }
        return receipts
    }
}
