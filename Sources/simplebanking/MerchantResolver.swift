import Foundation
import os

struct MerchantResolution {
    let effectiveMerchant: String
    let normalizedMerchant: String
    let source: String
    let confidence: Double
}

struct MerchantUserRule: Codable, Identifiable {
    enum MatchScope: String, Codable, CaseIterable {
        case searchText = "search_text"
        case empfaenger
        case verwendungszweck
        // End-to-End-ID — bei SEPA-Lastschriften oft stabil pro Abo. Match z.B.
        // bei Netflix endToEndId beginnt mit "NETFLIX-" o.ä. Verlässlicher als
        // Verwendungszweck weil nicht von Bank umformatiert.
        case endToEndId = "end_to_end_id"
    }

    enum MatchType: String, Codable, CaseIterable {
        case contains
        case equals
        case regex
    }

    let id: UUID
    var enabled: Bool
    var priority: Int
    var matchScope: MatchScope
    var matchType: MatchType
    var pattern: String
    var merchant: String
    let createdAt: Date
    var updatedAt: Date
}

enum MerchantResolver {
    static let pipelineEnabledKey = "effectiveMerchantPipelineEnabled"
    static let rulesStorageKey = "merchantUserRules"
    static let overridesStorageKey = "merchantTxOverrides"

    /// `internal`, weil Report und Export prüfen müssen, ob die Auflösung ergebnislos
    /// war — dann zeigen sie lieber den Verwendungszweck als „Unbekannt".
    static let unknownMerchant = "Unbekannt"

    /// Quelle einer Auflösung, deren Gegenseite ein eigenes Konto ist.
    static let eigenesKontoQuelle = "eigenes_konto"

    /// Zusatz im Gruppenschlüssel eines Übertrags aufs eigene Konto.
    ///
    /// Der Name allein trennt nicht: Ein Übertrag aufs C24-Konto heißt „C24 Bank",
    /// genau wie eine Abbuchung der C24 Bank, und `canonicalKey` fasst nach dem Namen
    /// zusammen. Ohne Zusatz löschte ein Klick beide. Mit ihm behält der Schlüssel die
    /// IBAN (`RecurringAssignments.canonicalKey`), ohne dass ein Wort wie „Übertrag"
    /// in der Liste stehen muss.
    static let eigenesKontoZusatz = "eigen:"
    private static let cashMerchant = "Bargeldabhebung"
    private static let cardIntermediaryMerchant = "Kartenzahlung (Intermediaer)"

    private static let cardProcessorTokens: [String] = [
        "landesbank hessen-thuringen",
        "landesbank hessen-thueringen",
        "adyen",
        "nexi",
        "wirecard",
        "payone",
        "sumup",
        "fiserv",
        "worldline",
    ]

    private static let merchantAliases: [(needle: String, canonical: String)] = [
        // Lebensmittel
        ("rewe", "Rewe"),
        ("dornseifers", "Dornseifer"),
        ("friedhelm dornseifer", "Dornseifer"),
        ("cinestar", "Cinestar"),
        ("nahkauf", "Nahkauf"),
        ("edeka", "Edeka"),
        ("marktkauf", "Marktkauf"),
        ("aldi", "Aldi"),
        ("lidl", "Lidl"),
        ("netto", "Netto"),
        ("kaufland", "Kaufland"),
        ("penny", "Penny"),
        ("norma", "Norma"),
        ("np discount", "NP Discount"),
        ("tegut", "Tegut"),
        ("alnatura", "Alnatura"),
        ("famila", "Famila"),
        ("combi markt", "Combi"),
        ("combi verbrauchermarkt", "Combi"),
        ("v-markt", "V-Markt"),
        ("mix markt", "Mix Markt"),
        ("trinkgut", "Trinkgut"),
        ("getraenke hoffmann", "Getraenke Hoffmann"),
        ("getränke hoffmann", "Getraenke Hoffmann"),
        ("reformhaus", "Reformhaus"),
        ("denns biomarkt", "Denns Biomarkt"),
        ("denn's biomarkt", "Denns Biomarkt"),
        ("tchibo", "Tchibo"),

        // Drogerie / Gesundheit / Optik
        ("dm", "dm"),
        ("rossmann", "Rossmann"),
        ("müller drogerie", "Müller"),
        ("mueller drogerie", "Müller"),
        ("müller markt", "Müller"),
        ("mueller markt", "Müller"),
        ("müller", "Müller"),
        ("mueller", "Müller"),
        ("fielmann", "Fielmann"),
        ("apollo-optik", "Apollo-Optik"),
        ("apollo optik", "Apollo-Optik"),
        ("budnikowsky", "Budnikowsky"),
        ("douglas", "Douglas"),

        // Elektronik / Technik
        ("saturn", "Saturn"),
        ("mediamarkt", "MediaMarkt"),
        ("media markt", "MediaMarkt"),
        ("euronics", "Euronics"),
        ("mediamax", "Mediamax"),
        ("hercules", "Hercules"),
        ("thomann", "Thomann"),
        ("notebooksbilliger", "Notebooksbilliger"),
        ("gamestop", "Gamestop"),
        ("game stop", "Gamestop"),
        ("microsoft 365", "Microsoft 365"),
        ("microsoft", "Microsoft"),
        ("garmin", "Garmin"),
        ("lenovo", "Lenovo"),
        ("acer", "Acer"),
        ("expert", "Expert"),

        // DIY / Baumarkt
        ("ikea", "IKEA"),
        ("hornbach", "Hornbach"),
        ("bauhaus", "Bauhaus"),
        ("hagebaumarkt", "Hagebaumarkt"),
        ("hellweg", "Hellweg"),
        ("toom", "Toom"),
        ("tedox", "Tedox"),
        ("thomas philipps", "Thomas Philipps"),
        ("obi", "OBI"),

        // Möbel / Wohnen (oe spellings as canonical so normalizeForSearch matches svgMap)
        ("xxxlutz", "XXXLutz"),
        ("höffner", "Höffner"),
        ("hoeffner", "Höffner"),
        ("hoffner", "Höffner"),
        ("segmüller", "Segmüller"),
        ("segmueller", "Segmüller"),
        ("segmuller", "Segmüller"),
        ("poco", "Poco"),
        ("roller", "Roller"),
        ("jysk", "JYSK"),
        ("daenisches bettenlager", "Daenisches Bettenlager"),
        ("dänisches bettenlager", "Daenisches Bettenlager"),
        ("danisches bettenlager", "Daenisches Bettenlager"),
        ("sb-moebel boss", "SB-Moebel Boss"),
        ("sb-möbel boss", "SB-Moebel Boss"),
        ("sb-mobel boss", "SB-Moebel Boss"),
        ("moebel hardeck", "Moebel Hardeck"),
        ("möbel hardeck", "Moebel Hardeck"),
        ("moebel kraft", "Moebel Kraft"),
        ("möbel kraft", "Moebel Kraft"),
        ("moebel martin", "Moebel Martin"),
        ("möbel martin", "Moebel Martin"),
        ("moemax", "Moemax"),
        ("mömax", "Moemax"),
        ("porta moebel", "Porta Moebel"),
        ("porta möbel", "Porta Moebel"),
        ("porta mobel", "Porta Moebel"),
        ("dehner", "Dehner"),
        ("westwing", "Westwing"),
        ("maisons du monde", "Maisons du Monde"),

        // Mode / Schuhe / Accessoires
        ("h&m", "H&M"),
        ("zara", "Zara"),
        ("primark", "Primark"),
        ("deichmann", "Deichmann"),
        ("c&a", "C&A"),
        ("kik", "KiK"),
        ("new yorker", "New Yorker"),
        ("nkd", "NKD"),
        ("takko fashion", "Takko Fashion"),
        ("takko", "Takko Fashion"),
        ("ernstings family", "Ernstings Family"),
        ("ernsting's family", "Ernstings Family"),
        ("peek & cloppenburg", "Peek & Cloppenburg"),
        ("peek und cloppenburg", "Peek & Cloppenburg"),
        ("breuninger", "Breuninger"),
        ("galeria karstadt", "Galeria"),
        ("galeria", "Galeria"),
        ("woolworth", "Woolworth"),
        ("tedi", "Tedi"),
        ("adidas", "Adidas"),
        ("nike", "Nike"),
        ("puma", "Puma"),
        ("gucci", "Gucci"),
        ("mango", "Mango"),
        ("sheego", "Sheego"),
        ("ulla popken", "Ulla Popken"),
        ("trigema", "Trigema"),
        ("snipes", "Snipes"),
        ("bonprix", "Bonprix"),
        ("madeleine", "Madeleine"),
        ("net-a-porter", "Net-a-Porter"),
        ("net a porter", "Net-a-Porter"),
        ("calida", "Calida"),

        // Online / E-Commerce
        ("kindle unlimited", "Kindle Unlimited"),
        ("kindle", "Kindle"),
        ("amazon music", "Amazon Music"),
        ("amazon", "Amazon"),
        ("zalando", "Zalando"),
        ("about you", "About You"),
        ("aboutyou", "About You"),
        ("otto", "Otto"),
        ("baur", "Baur"),
        ("flaconi", "Flaconi"),
        ("spreadshirt", "Spreadshirt"),
        ("swarovski", "Swarovski"),
        ("hugendubel", "Hugendubel"),
        ("yves rocher", "Yves Rocher"),
        ("yves-rocher", "Yves Rocher"),
        ("amorelie", "Amorelie"),
        ("momox fashion", "Momox Fashion"),
        ("momox", "Momox"),
        ("contorion", "Contorion"),
        ("ebay", "eBay"),
        ("etsy", "Etsy"),

        // Sport / Freizeit
        ("intersport", "Intersport"),
        ("decathlon", "Decathlon"),
        ("sport 2000", "Sport 2000"),
        ("fressnapf", "Fressnapf"),
        ("das futterhaus", "Das Futterhaus"),
        ("thalia", "Thalia"),
        ("vedes", "Vedes"),
        ("weight watchers", "Weight Watchers"),

        // Streaming / Video (spezifisch vor generisch)
        ("apple music", "Apple Music"),
        ("apple tv+", "Apple TV+"),
        ("apple tv", "Apple TV"),
        ("apple arcade", "Apple Arcade"),
        ("apple icloud", "iCloud"),
        ("icloud", "iCloud"),
        ("apple services", "Apple Services"),
        ("apple", "Apple"),
        ("netflix", "Netflix"),
        ("disney+", "Disney+"),
        ("disney plus", "Disney+"),
        ("rtl+", "RTL+"),
        ("rtl plus", "RTL+"),
        ("dazn", "DAZN"),
        ("wow / sky", "WOW"),
        ("wowtv", "WOW"),
        ("waipu", "Waipu.tv"),
        ("magentatv", "MagentaTV"),
        ("magenta tv", "MagentaTV"),
        ("joyn plus", "Joyn"),
        ("joyn", "Joyn"),
        ("paramount+", "Paramount+"),
        ("paramount plus", "Paramount+"),
        ("zattoo", "Zattoo"),
        ("viaplay", "Viaplay"),
        ("hbo max", "Max"),
        ("crunchyroll", "Crunchyroll"),
        ("discovery+", "Discovery+"),
        ("curiositystream", "CuriosityStream"),
        ("sky", "Sky"),

        // Musik-Streaming
        ("spotify", "Spotify"),
        ("deezer", "Deezer"),
        ("tidal", "Tidal"),
        ("soundcloud", "SoundCloud"),
        ("qobuz", "Qobuz"),
        ("napster", "Napster"),
        ("youtube music", "YouTube Music"),
        ("youtube", "YouTube"),

        // Gaming
        ("xbox game pass", "Xbox Game Pass"),
        ("xbox", "Xbox"),
        ("playstation plus", "PlayStation Plus"),
        ("playstation", "PlayStation"),
        ("nintendo switch online", "Nintendo Switch Online"),
        ("nintendo", "Nintendo"),
        ("ubisoft+", "Ubisoft+"),
        ("ubisoft", "Ubisoft"),
        ("ea play", "EA Play"),
        ("geforce now", "GeForce Now"),
        ("humble choice", "Humble Choice"),
        ("humble", "Humble"),

        // Cloud / Software
        ("adobe creative cloud", "Adobe"),
        ("adobe", "Adobe"),
        ("dropbox", "Dropbox"),
        ("nordvpn", "NordVPN"),
        ("google one", "Google One"),
        ("google", "Google"),

        // Nachrichten
        ("spiegel+", "Spiegel+"),
        ("spiegel plus", "Spiegel+"),
        ("bild+", "Bild+"),
        ("bild plus", "Bild+"),
        ("welt+", "Welt+"),
        ("faz+", "FAZ+"),
        ("faz plus", "FAZ+"),

        // Fitness / Wellness
        ("peloton", "Peloton"),
        ("freeletics", "Freeletics"),
        ("urban sports club", "Urban Sports Club"),
        ("mcfit", "McFit"),
        ("fitness first", "Fitness First"),
        ("clever fit", "Clever Fit"),
        ("calm", "Calm"),
        ("headspace", "Headspace"),

        // Bücher / Bildung
        ("audible", "Audible"),
        ("storytel", "Storytel"),
        ("scribd", "Scribd"),
        ("duolingo", "Duolingo"),

        // Food / Delivery
        ("lieferando", "Lieferando"),
        ("hellofresh", "HelloFresh"),
        ("hello fresh", "HelloFresh"),
        ("wolt", "Wolt"),
        ("mcdonald", "McDonalds"),
        // Wortgrenzen: „mcdonald" trifft „McDonalds" nicht, „mcd" nur allein („McD
        // 01234" bei bunq). Vorher hieß dieselbe Kette mal „McDonalds", mal „Mcdonalds"
        // (gemessen am 27.11.2026).
        ("mcdonalds", "McDonalds"),
        ("mcd", "McDonalds"),
        ("starbucks", "Starbucks"),
        ("uber eats", "Uber Eats"),
        ("uber", "Uber"),
        ("glossybox", "Glossybox"),

        // Telko
        ("telekom", "Telekom"),
        ("otelo", "Otelo"),
        ("vodafone", "Vodafone"),
        ("o2", "O2"),
        ("1&1", "1&1"),
        ("congstar", "Congstar"),
        ("freenet", "Freenet"),
        ("mobilcom", "Mobilcom"),

        // Logistik / Transport
        ("deutsche bahn", "Deutsche Bahn"),
        ("db vertrieb", "Deutsche Bahn"),
        ("db fernverkehr", "Deutsche Bahn"),
        ("bahn.de", "Deutsche Bahn"),
        ("deutsche post", "Deutsche Post"),
        ("dhl", "DHL"),
        ("dpd", "DPD"),
        ("fedex", "FedEx"),
        ("hermes", "Hermes"),
        ("ups", "UPS"),

        // Marktplätze / Anzeigen
        ("kleinanzeigen", "Kleinanzeigen"),
        ("ebay kleinanzeigen", "Kleinanzeigen"),
        ("ebay-kleinanzeigen", "Kleinanzeigen"),

        // Medien / TV
        ("hd plus", "HD+"),
        ("hd+", "HD+"),
        ("hdplus", "HD+"),

        // Fintech / Zahlung
        ("paypal", "PayPal"),
        ("klarna", "Klarna"),
        ("wise", "Wise"),
        ("bison", "BISON"),
        ("quirion", "quirion"),

        // Big Tech / SaaS
        // Derselbe Anbieter. Klarna rechnet das Claude-Abo seit dem 20.11.2026 unter
        // „Anthropic" ab statt unter „Claude"; mit zwei Namen stand es doppelt da.
        ("anthropic", "Anthropic"),
        ("claude.ai", "Anthropic"),
        ("claude", "Anthropic"),
        ("openai", "OpenAI"),
        ("chatgpt", "OpenAI"),
        ("formspree", "Formspree"),

        // Gesundheit / Kassen
        ("barmer", "Barmer"),
        ("aok", "AOK"),
        ("dak", "DAK"),
        ("rundfunkbeitrag", "Rundfunkbeitrag"),
        ("adac", "ADAC"),

        // Versicherungen
        ("allianz", "Allianz"),
        ("axa", "AXA"),
        ("debeka", "Debeka"),
        ("devk", "DEVK"),
        ("ergo versicherung", "Ergo"),
        ("ergo direkt", "Ergo"),
        ("ergo", "Ergo"),
        ("generali", "Generali"),
        ("gothaer", "Gothaer"),
        ("hallesche", "Hallesche"),
        ("hanse merkur", "HanseMerkur"),
        ("hansemerkur", "HanseMerkur"),
        ("hdi versicherung", "HDI"),
        ("hdi lebensversicherung", "HDI"),
        ("hdi", "HDI"),
        ("huk-coburg", "HUK-Coburg"),
        ("huk coburg", "HUK-Coburg"),
        ("huk ", "HUK-Coburg"),
        ("lvm versicherung", "LVM"),
        ("lvm ", "LVM"),
        ("munichener ruck", "Munich Re"),
        ("munich re", "Munich Re"),
        ("nurnberger versicherung", "Nürnberger"),
        ("nuernberger versicherung", "Nürnberger"),
        ("nürnberger versicherung", "Nürnberger"),
        ("provinzial", "Provinzial"),
        ("r+v versicherung", "R+V"),
        ("r+v lebensversicherung", "R+V"),
        ("ruv versicherung", "R+V"),
        ("signal iduna", "Signal Iduna"),
        ("signal-iduna", "Signal Iduna"),
        ("sv sparkassenversicherung", "SV SparkassenVersicherung"),
        ("sv versicherung", "SV SparkassenVersicherung"),
        ("talanx", "Talanx"),
        ("versicherungskammer", "Versicherungskammer Bayern"),
        ("vgh versicherungen", "VGH"),
        ("vgh ", "VGH"),
        ("vhv versicherung", "VHV"),
        ("vhv allgemeine", "VHV"),
        ("vhv ", "VHV"),
        ("alte leipziger", "Alte Leipziger"),
        ("alte-leipziger", "Alte Leipziger"),
        ("arag versicherung", "ARAG"),
        ("arag", "ARAG"),
        ("bayerische versicherung", "Die Bayerische"),
        ("die bayerische", "Die Bayerische"),
        ("continentale", "Continentale"),
        ("wuestenrot", "Wüstenrot"),
        ("wüstenrot", "Wüstenrot"),
        ("württembergische", "Württembergische"),
        ("wurttembergische", "Württembergische"),
        ("zurich versicherung", "Zurich"),
        ("zurich insurance", "Zurich"),
        ("zurich gruppe", "Zurich"),

        // Tankstellen
        ("aral", "Aral"),
        ("shell", "Shell"),
        ("esso", "Esso"),
        ("hem tankstell", "HEM"),
        ("hem ", "HEM"),
        ("avia tankstell", "Avia"),
        ("avia ", "Avia"),
        ("jet tankstell", "JET"),
        ("jet ", "JET"),
        ("totalenergies", "Total Energies"),
        ("total tankstell", "Total Energies"),
        ("tamoil", "Tamoil"),

        // Sonstiges
        ("parship", "Parship"),
    ]

    private static let legalFormCanonical: [String: String] = [
        "AG": "AG",
        "GMBH": "GmbH",
        "SE": "SE",
        "KG": "KG",
        "UG": "UG",
        "OHG": "OHG",
        "NV": "N.V.",
        "AB": "AB",
        "SARL": "S.A.R.L.",
        "SCA": "S.C.A.",
        "SA": "S.A.",
    ]

    private static var isPipelineEnabled: Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: pipelineEnabledKey) == nil {
            return true
        }
        return defaults.bool(forKey: pipelineEnabledKey)
    }

    // MARK: - Public Rule API

    static func userRules() -> [MerchantUserRule] {
        loadRules()
    }

    @discardableResult
    static func saveRule(
        pattern: String,
        merchant: String,
        scope: MerchantUserRule.MatchScope = .searchText,
        matchType: MerchantUserRule.MatchType = .contains,
        priority: Int = 100
    ) -> MerchantUserRule? {
        let normalizedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedMerchant = (cleanMerchantName(merchant) ?? merchant).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedPattern.isEmpty, !normalizedMerchant.isEmpty else {
            return nil
        }
        // „Unbekannt" ist der Platzhalter für „kein Name gefunden" — als Regelziel
        // gespeichert heftet er genau diesen Platzhalter dauerhaft an jede Buchung,
        // die das Muster trifft. Das Feld ist damit vorbelegt, ein Klick auf „Als
        // Regel speichern" genügte: Am 14.11.2026 gemeldet als „der Empfänger springt
        // immer auf Unbekannt zurück".
        guard normalizedMerchant.caseInsensitiveCompare(unknownMerchant) != .orderedSame else {
            return nil
        }

        // Dieselbe Suche ersetzt ihren Vorgänger. Zwei Regeln mit gleichem Muster und
        // Bereich sind nicht additiv — es gewinnt die ältere, und die eben gespeicherte
        // tut sichtbar nichts.
        var rules = userRules().filter {
            !($0.matchScope == scope
              && $0.pattern.caseInsensitiveCompare(normalizedPattern) == .orderedSame)
        }
        let now = Date()
        let rule = MerchantUserRule(
            id: UUID(),
            enabled: true,
            priority: priority,
            matchScope: scope,
            matchType: matchType,
            pattern: normalizedPattern,
            merchant: normalizedMerchant,
            createdAt: now,
            updatedAt: now
        )
        rules.append(rule)
        persistRules(rules)
        return rule
    }

    /// Override-Storage seit Migration v19 mit Composite-Key `slotId|txID` —
    /// derselbe Fingerprint kann in mehreren Slots existieren, manueller
    /// Merchant-Override darf nicht slot-übergreifend leaken. Legacy-Einträge
    /// (nur txID) werden im Read-Path noch gefunden, beim nächsten Save
    /// migriert.
    static func saveOverride(txID: String, slotId: String = TransactionsDatabase.activeSlotId,
                             merchant: String) {
        let key = compositeOverrideKey(slotId: slotId, txID: txID)
        let normalizedMerchant = (cleanMerchantName(merchant) ?? merchant).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }

        var overrides = transactionOverrides()
        let legacy = legacyOverrideKey(txID: txID)
        if normalizedMerchant.isEmpty {
            overrides.removeValue(forKey: key)
            if !legacy.isEmpty { overrides.removeValue(forKey: legacy) }
        } else {
            overrides[key] = normalizedMerchant
            // Legacy-Eintrag aufräumen, falls vorhanden — vermeidet Drift.
            if !legacy.isEmpty { overrides.removeValue(forKey: legacy) }
        }
        persistOverrides(overrides)
    }

    static func hasOverride(txID: String,
                            slotId: String = TransactionsDatabase.activeSlotId) -> Bool {
        overrideForTransaction(txID: txID, slotId: slotId) != nil
    }

    @discardableResult
    static func removeOverride(txID: String,
                               slotId: String = TransactionsDatabase.activeSlotId) -> Bool {
        let composite = compositeOverrideKey(slotId: slotId, txID: txID)
        let legacy = legacyOverrideKey(txID: txID)
        guard !composite.isEmpty || !legacy.isEmpty else { return false }
        var overrides = transactionOverrides()
        var removed = false
        if !composite.isEmpty, overrides.removeValue(forKey: composite) != nil { removed = true }
        if !legacy.isEmpty, overrides.removeValue(forKey: legacy) != nil { removed = true }
        persistOverrides(overrides)
        return removed
    }

    /// Internal lookup helper — composite-Key bevorzugt, legacy-Key fallback.
    static func overrideForTransaction(txID: String,
                                       slotId: String = TransactionsDatabase.activeSlotId) -> String? {
        let overrides = transactionOverrides()
        let composite = compositeOverrideKey(slotId: slotId, txID: txID)
        if !composite.isEmpty,
           let merchant = overrides[composite],
           !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return merchant
        }
        let legacy = legacyOverrideKey(txID: txID)
        if !legacy.isEmpty,
           let merchant = overrides[legacy],
           !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return merchant
        }
        return nil
    }

    private static func compositeOverrideKey(slotId: String, txID: String) -> String {
        let sid = slotId.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let tid = txID.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !tid.isEmpty else { return "" }
        return "\(sid)|\(tid)"
    }

    private static func legacyOverrideKey(txID: String) -> String {
        txID.lowercased()
    }

    @discardableResult
    static func removeRule(id: UUID) -> Bool {
        var rules = userRules()
        let before = rules.count
        rules.removeAll { $0.id == id }
        guard rules.count != before else { return false }
        persistRules(rules)
        return true
    }

    static func firstMatchingRule(_ t: TransactionsResponse.Transaction) -> MerchantUserRule? {
        firstMatchingEnabledUserRule(
            empfaenger: t.creditor?.name,
            verwendungszweck: (t.remittanceInformation ?? []).joined(separator: " "),
            additionalInformation: t.additionalInformation,
            absender: t.debtor?.name,
            endToEndId: t.endToEndId,
            direction: .from(amount: t.amount?.amount),
            empfaengerUltimate: t.creditor?.ultimate,
            empfaengerVoll: t.creditor?.fullName,
            absenderVoll: t.debtor?.fullName
        )
    }

    static func transactionOverrides() -> [String: String] {
        loadOverrides()
    }

    static func suggestedRulePattern(for transaction: TransactionsResponse.Transaction) -> String {
        regelVorschlag(fuer: transaction).muster
    }

    /// Vorschlag für eine Namensregel: das Suchmuster **und** der Bereich, zu dem es passt.
    ///
    /// Vorher gab es nur ein Muster, und zwar ausschließlich für PayPal-artige
    /// Verwendungszwecke („Ihr Einkauf bei …"). Bei einer gewöhnlichen Kartenzahlung kam
    /// eine leere Zeichenkette zurück; das Feld blieb leer, und „Als Regel speichern"
    /// brach mit „Bitte ein Suchmuster angeben" ab. Von außen sah es aus, als täte der
    /// Knopf nichts.
    ///
    /// Danach gilt: Das Muster kommt aus dem Feld, das den **Laden** nennt. Bei vielen
    /// Kartenzahlungen ist die Gegenseite nur der Abwickler („Landesbank
    /// Hessen-Thüringen"). Bis 2.5.2 wurde dessen Name zum Muster, und wer eine Bäckerei
    /// umbenannte, benannte alle Kartenzahlungen um. Nennt kein Feld den Laden, bleibt
    /// das Muster leer.
    static func regelVorschlag(fuer transaction: TransactionsResponse.Transaction)
        -> (muster: String, bereich: MerchantUserRule.MatchScope) {
        let remittance = clean((transaction.remittanceInformation ?? []).joined(separator: " ")) ?? ""
        if let merchant = firstCapture(in: remittance, pattern: "(?i)ihr\\s+einkauf\\s+bei\\s+(.+)$") {
            return (normalizeForSearch(merchant), .verwendungszweck)
        }
        if let merchant = firstCapture(in: remittance, pattern: "(?i)purchase\\s+at\\s+(.+)$") {
            return (normalizeForSearch(merchant), .verwendungszweck)
        }
        let automatisch = resolve(transaction: transaction, ohneNutzer: true)
        switch automatisch.source {
        case "voller_name":
            return (nameAusVollem(transaction.creditor?.fullName ?? transaction.creditor?.name)
                    ?? nameAusVollem(transaction.debtor?.fullName ?? transaction.debtor?.name) ?? "", .empfaenger)
        case "ultimate_creditor":
            return (kartenHaendlerName(transaction.creditor?.ultimate ?? ""), .empfaenger)
        case "paypal_purpose", "klarna_purpose", "card_processor_purpose", "abwa_format",
             "stripe_zweck", "kartenzahlung", "purpose_inferred":
            let muster = normalizeForSearch(automatisch.effectiveMerchant)
            let text = normalizeForSearch([remittance, clean(transaction.additionalInformation) ?? ""].joined(separator: " "))
            return (text.contains(muster) ? muster : "", .verwendungszweck)
        case "paypal_intermediary", "klarna_intermediary", "card_processor_intermediary":
            return ("", .empfaenger)
        default: break
        }
        // Gegenseite: bei einer Ausgabe der Empfänger, bei einem Eingang der Absender.
        let istEingang = TransactionDirection.from(amount: transaction.amount?.amount) == .incoming
        let gegenseite = istEingang
            ? (transaction.debtor?.name ?? transaction.creditor?.name)
            : (transaction.creditor?.name ?? transaction.debtor?.name)
        if let name = clean(gegenseite), !name.isEmpty {
            // „Laden Nord/Musterstr. 1": Mit Adresse träfe das Muster nur einen Teil der Buchungen.
            let laden = kartenHaendlerName(name)
            return (laden.count >= 3 ? laden : name, .empfaenger)
        }
        return ("", .verwendungszweck)
    }

    // MARK: - Resolution

    /// Richtung der Buchung — entscheidet, welche der beiden Parteien die Gegenseite ist.
    ///
    /// Bewusst kein `Bool`: Der Standardwert muss „ich weiß es nicht" heißen und nicht
    /// „Ausgabe". Ohne Betrag bleibt es beim Bestandsverhalten.
    enum TransactionDirection {
        case outgoing   // wir zahlen → Gegenseite ist der Creditor
        case incoming   // wir bekommen → Gegenseite ist der Debtor
        case unknown

        static func from(amount: String?) -> TransactionDirection {
            // `parse` liefert 0 für leer/unlesbar — und 0 heißt hier „ich weiß es nicht",
            // nicht „Ausgabe". Genau dieser Fall kommt vor: Manche Banken liefern Zeilen
            // ganz ohne Betrag.
            guard let amount, !amount.isEmpty else { return .unknown }
            let wert = AmountParser.parse(amount)
            if wert < 0 { return .outgoing }
            if wert > 0 { return .incoming }
            return .unknown
        }
    }

    /// `ohneNutzer`: ohne Regeln und Einzelkorrekturen, also was die App von selbst erkennt.
    ///
    /// Das kostet mehr als alles andere an einer Buchung, und jede Auswertung fragt wieder. Das Ergebnis hängt nur an der Buchung, den
    /// eigenen Konten, dem Schalter, der Sprache, den Regeln und Korrekturen, darum merkt sich die App es so lange.
    static func resolve(transaction: TransactionsResponse.Transaction, ohneNutzer: Bool = false) -> MerchantResolution {
        let regeln = UserDefaults.standard.data(forKey: rulesStorageKey), korrekturen = UserDefaults.standard.data(forKey: overridesStorageKey)
        let ohne = ohneNutzer || eigeneRegeln.wert(regeln).isEmpty && eigeneKorrekturen.wert(korrekturen).isEmpty
        let lage = (OwnPartyRegistry.stand, isPipelineEnabled, AppLanguage.selected(), regeln, korrekturen)
        let (von, an) = (transaction.debtor, transaction.creditor)
        // Korrekturen gelten für eine Buchung, und eine Regel kann nach der Ende-zu-Ende-Kennung fragen.
        let schluessel = [ohne ? nil : transaction.anreicherungsSchluessel, ohne ? nil : transaction.endToEndId,
                          transaction.slotId ?? TransactionsDatabase.activeSlotId, transaction.amount?.amount, transaction.additionalInformation,
                          an?.name, an?.fullName, an?.ultimate, an?.iban, an?.bic, von?.name, von?.fullName, von?.iban, von?.bic]
            + (transaction.remittanceInformation ?? [])
        if let r = gemerkte.withLock({ $0.lage == lage ? $0.namen[schluessel] : nil }) { return r }
        let r = aufgeloest(transaction, ohneNutzer: ohne)
        gemerkte.withLock {
            if $0.lage != lage || $0.namen.count > 20_000 { $0 = (lage, [:]) }
            $0.namen[schluessel] = r
        }
        return r
    }
    private static let gemerkte = OSAllocatedUnfairLock(
        initialState: (lage: (0, true, AppLanguage.system, Data?.none, Data?.none), namen: [[String?]: MerchantResolution]()))

    private static func aufgeloest(_ transaction: TransactionsResponse.Transaction, ohneNutzer: Bool) -> MerchantResolution {
        let remittance = (transaction.remittanceInformation ?? []).joined(separator: " ")
        let txID = transaction.anreicherungsSchluessel
        return resolve(
            txID: txID,
            // transaction.slotId ist von DB-load gesetzt (unified-mode), sonst nil
            // → fallback auf activeSlotId. Beides gibt slot-korrekten Override-Lookup.
            slotId: transaction.slotId ?? TransactionsDatabase.activeSlotId,
            empfaenger: transaction.creditor?.name,
            absender: transaction.debtor?.name,
            verwendungszweck: remittance,
            additionalInformation: transaction.additionalInformation,
            endToEndId: transaction.endToEndId,
            direction: .from(amount: transaction.amount?.amount),
            empfaengerIban: transaction.creditor?.iban,
            absenderIban: transaction.debtor?.iban,
            empfaengerUltimate: transaction.creditor?.ultimate,
            empfaengerBic: transaction.creditor?.bic,
            absenderBic: transaction.debtor?.bic,
            empfaengerVoll: transaction.creditor?.fullName,
            absenderVoll: transaction.debtor?.fullName,
            ohneNutzer: ohneNutzer
        )
    }

    static func resolve(
        txID: String? = nil,
        slotId: String = TransactionsDatabase.activeSlotId,
        empfaenger: String?,
        absender: String?,
        verwendungszweck: String?,
        additionalInformation: String?,
        endToEndId: String? = nil,
        direction: TransactionDirection = .unknown,
        empfaengerIban: String? = nil,
        absenderIban: String? = nil,
        empfaengerUltimate: String? = nil,
        empfaengerBic: String? = nil,
        absenderBic: String? = nil,
        empfaengerVoll: String? = nil,
        absenderVoll: String? = nil,
        ohneNutzer: Bool = false
    ) -> MerchantResolution {
        let payee = clean(empfaenger)
        let payer = clean(absender)
        let purpose = clean(verwendungszweck)
        let additional = clean(additionalInformation)
        let payeeLower = payee?.lowercased() ?? ""
        let letztlich = ultimateAufloesung(empfaengerUltimate)

        if !ohneNutzer, let txID,
           let overrideMerchant = overrideForTransaction(txID: txID, slotId: slotId) {
            return makeResolution(merchant: overrideMerchant, source: "tx_override", confidence: 1.0)
        }

        if !isPipelineEnabled {
            if let payee, !payee.isEmpty {
                return makeResolution(merchant: payee, source: "pipeline_disabled_empfaenger", confidence: 0.85)
            }
            if let payer, !payer.isEmpty {
                return makeResolution(merchant: payer, source: "pipeline_disabled_absender", confidence: 0.7)
            }
            return makeResolution(merchant: unknownMerchant, source: "pipeline_disabled_unknown", confidence: 0.1)
        }

        if !ohneNutzer, let userRule = firstMatchingEnabledUserRule(
            empfaenger: payee,
            verwendungszweck: purpose,
            additionalInformation: additional,
            absender: payer,
            endToEndId: endToEndId,
            direction: direction,
            empfaengerUltimate: empfaengerUltimate,
            empfaengerVoll: empfaengerVoll,
            absenderVoll: absenderVoll
        ) {
            return makeResolution(merchant: userRule.merchant, source: "user_rule", confidence: 0.99)
        }

        if isCashWithdrawal(payee: payeeLower, purpose: purpose, additionalInformation: additional) {
            return makeResolution(merchant: cashMerchant, source: "cash_pattern", confidence: 0.98)
        }

        if let name = nameAusVollem(empfaengerVoll ?? empfaenger) ?? nameAusVollem(absenderVoll ?? absender) {
            return makeResolution(merchant: name, source: "voller_name", confidence: 0.92)
        }

        if payeeLower.contains("paypal") {
            if let extracted = extractPayPalMerchant(from: purpose) ?? extractPayPalMerchant(from: additional) {
                return makeResolution(merchant: extracted, source: "paypal_purpose", confidence: 0.95)
            }
            if let letztlich { return letztlich }
            return makeResolution(merchant: "PayPal (Intermediaer)", source: "paypal_intermediary", confidence: 0.45)
        }

        if payeeLower.contains("klarna") {
            if let extracted = extractKlarnaMerchant(from: purpose) ?? extractKlarnaMerchant(from: additional) {
                return makeResolution(merchant: extracted, source: "klarna_purpose", confidence: 0.95)
            }
            if let letztlich { return letztlich }
            return makeResolution(merchant: "Klarna (Intermediaer)", source: "klarna_intermediary", confidence: 0.45)
        }

        if cardProcessorTokens.contains(where: payeeLower.contains) {
            if let extracted = extractCardProcessorMerchant(from: purpose) ?? extractCardProcessorMerchant(from: additional) {
                return makeResolution(merchant: extracted, source: "card_processor_purpose", confidence: 0.75)
            }
            if let letztlich { return letztlich }
            return makeResolution(merchant: cardIntermediaryMerchant, source: "card_processor_intermediary", confidence: 0.35)
        }

        // ABWA structured format — check remittance before falling back to raw payee name,
        // because some banks use terminal IDs (e.g. "Debitk.1 2030-01") as the creditor name.
        if let abwaMerchant = extractABWAMerchant(from: purpose) ?? extractABWAMerchant(from: additional) {
            return makeResolution(merchant: abwaMerchant, source: "abwa_format", confidence: 0.88)
        }

        // Gegenseite nach Richtung wählen. Bei einer Ausgabe sind WIR der Debtor —
        // seinen Namen als Händler zu zeigen, war der Fehler, den easybank sichtbar
        // gemacht hat: Dort bleibt der Creditor bei Kartenzahlungen leer, und jede Zeile
        // trug den Kontoinhaber. Die Datei-Importer werfen die eigene Seite längst weg
        // (Camt053Importer, OFXImporter); der Live-Pfad zieht hier nach.
        let gegenseite: String?
        let gegenseiteQuelle: String
        let gegenseiteIban: String?
        let gegenseiteBic: String?
        switch direction {
        case .outgoing: gegenseite = payee; gegenseiteQuelle = "empfaenger"; gegenseiteIban = empfaengerIban; gegenseiteBic = empfaengerBic
        case .incoming: gegenseite = payer; gegenseiteQuelle = "absender";   gegenseiteIban = absenderIban; gegenseiteBic = absenderBic
        case .unknown:
            // Ohne Vorzeichen wie bisher: Empfänger vor Absender.
            if let payee, !payee.isEmpty { gegenseite = payee; gegenseiteQuelle = "empfaenger"; gegenseiteIban = empfaengerIban; gegenseiteBic = empfaengerBic }
            else { gegenseite = payer; gegenseiteQuelle = "absender"; gegenseiteIban = absenderIban; gegenseiteBic = absenderBic }
        }

        // Unzer ebenso; „XXX via Unzer" löst schon `nameAusVollem` auf.
        if let letztlich, gegenseite?.lowercased().hasPrefix("unzer ") == true { return letztlich }

        // Stripe ist nur der Abwickler. Der eigentliche Händler steht im `ultimate` (eine
        // Kartenzahlung bei „SMASHCALY.DE") oder im Verwendungszweck (Auszahlungen für
        // „GUMROAD"). Gemeldet am 27.11.2026.
        if let gegenseite, gegenseite.lowercased().contains("stripe") {
            if let letztlich { return letztlich }
            if let zweck = stripeZweck(purpose) {
                return makeResolution(merchant: zweck, source: "stripe_zweck", confidence: 0.8)
            }
        }

        if let gegenseite, !gegenseite.isEmpty,
           !OwnPartyRegistry.istEigeneSeite(name: gegenseite, iban: gegenseiteIban, slotId: slotId) {
            return makeResolution(merchant: gegenseite, source: gegenseiteQuelle,
                                  confidence: gegenseiteQuelle == "empfaenger" ? 0.9 : 0.75)
        }

        // Die Gegenseite trägt den eigenen Namen, aber eine **fremde** IBAN.
        //
        // Das ist der Lastschrift-Fall eines Darlehens: Die Bank trägt den Kontoinhaber
        // als Gläubiger ein, die IBAN gehört dem Darlehenskonto. Den Namen zu zeigen
        // wäre falsch, „Unbekannt" wäre nutzlos — die IBAN verrät aber das Institut,
        // und genau so steht es auch im Kontoauszug der Gegenbank.
        if let gegenseite, !gegenseite.isEmpty,
           let fremdeIban = gegenseiteIban?.filter({ !$0.isWhitespace }), !fremdeIban.isEmpty,
           !OwnPartyRegistry.istEigeneSeite(name: nil, iban: fremdeIban, slotId: slotId),
           let marke = BankLogoAssets.resolve(displayName: nil, logoID: nil, iban: fremdeIban) {
            return makeResolution(merchant: marke.displayName, source: "bank_aus_iban", confidence: 0.55)
        }

        // Die Gegenseite ist die eigene: Geld geht auf ein anderes eigenes Konto.
        //
        // Bis 2.3.1 fiel dieser Fall durch und hieß „Unbekannt". Gemessen am 19.11.2026:
        // vier monatliche Überträge auf vier verschiedene eigene Konten unter einem
        // Namen. Der Name ist jetzt das Zielkonto selbst, siehe `eigenesKontoName`.
        // Steht nach `bank_aus_iban`, damit der Darlehensfall dort Vorrang behält.
        if let gegenseite, !gegenseite.isEmpty,
           let eigeneIban = gegenseiteIban?.filter({ !$0.isWhitespace }), !eigeneIban.isEmpty,
           OwnPartyRegistry.istEigeneSeite(name: gegenseite, iban: eigeneIban, slotId: slotId) {
            let name = eigenesKontoName(iban: eigeneIban, zweck: purpose, bic: gegenseiteBic)
            // Ohne `makeResolution`: Der Name kommt aus der App, nicht von der Bank, und
            // `normalizeWordCasing` nähme „bunq" seine Schreibweise.
            return MerchantResolution(effectiveMerchant: name,
                                      normalizedMerchant: normalizeForSearch(name),
                                      source: eigenesKontoQuelle, confidence: 0.7)
        }

        // Die eigene Seite **ohne** IBAN. ING liefert bei einem Eingang vom eigenen
        // Girokonto nur Name und BIC; bis 2.3.1 hieß das „Unbekannt" (gemeldet am
        // 27.11.2026). Über die gelernte BIC wird es das Konto selbst, sonst „Eigenes
        // Konto". Ein Name allein reicht hier, weil vorher schon jede Partei mit
        // fremder IBAN oder fremdem Namen ihren Weg gefunden hat.
        if let gegenseite, !gegenseite.isEmpty,
           (gegenseiteIban?.filter({ !$0.isWhitespace }) ?? "").isEmpty,
           OwnPartyRegistry.istEigeneSeite(name: gegenseite, iban: nil, slotId: slotId) {
            let name = OwnPartyRegistry.eigeneIban(zuBic: gegenseiteBic)
                .map { eigenesKontoName(iban: $0, zweck: purpose) }
                ?? L10n.t("Eigenes Konto", "Own account")
            return MerchantResolution(effectiveMerchant: name,
                                      normalizedMerchant: normalizeForSearch(name),
                                      source: eigenesKontoQuelle, confidence: 0.6)
        }

        // Keine brauchbare Gegenseite → im Verwendungszweck nachsehen. Bei Kartenzahlungen
        // steht der Händler dort, und zwar zuverlässig.
        if let karte = extractKartenzahlungMerchant(from: purpose) ?? extractKartenzahlungMerchant(from: additional) {
            return makeResolution(merchant: karte, source: "kartenzahlung", confidence: 0.8)
        }

        if let inferred = extractGenericMerchant(from: purpose) ?? extractGenericMerchant(from: additional) {
            return makeResolution(merchant: inferred, source: "purpose_inferred", confidence: 0.6)
        }

        // Letzter Ausweg: die verbleibende Partei — aber NUR ohne bekannte Richtung.
        // Bei bekannter Richtung wäre das wieder die eigene Seite.
        if direction == .unknown, let payer, !payer.isEmpty {
            return makeResolution(merchant: payer, source: "absender", confidence: 0.5)
        }

        return makeResolution(merchant: unknownMerchant, source: "unknown", confidence: 0.1)
    }

    /// Was nur der ungekürzte Name verrät: „Vodafone GmbH otelo" ist Otelo, „Musterkino via
    /// Unzer Luxembourg S.A." ist Musterkino (bei alten Buchungen gekürzt auf „Musterkino
    /// via"), „CRV.Musterladen/Musterstr. …" ist der Laden vor der Adresse.
    static func nameAusVollem(_ voll: String?) -> String? {
        // SumUp: „SumUp *Nordlicht - SkandBeispielstadt", „SumUp  *Musterhof      Beispielort", „SumUp .Laden/Adresse/Ort/DE/1 /
        // Landesbank …". Hinter Stern oder Punkt der Laden, nach „ - ", einer Lücke oder „/" Zusatz und Ort.
        // Vor `clean`, das die Lücke zusammenzieht.
        if let roh = voll, let laden = firstCapture(in: roh, pattern: "(?i)^\\s*sumup\\s*[*.]\\s*(.+?)(?:\\s+-\\s|\\s{2,}|/|\\s*$)"),
           laden.contains(where: \.isLetter) {
            return laden
        }
        guard let voll = clean(voll) else { return nil }
        // „VISA HFB ECO IKEA 123 MUSTE": Der kurze Name endet nach zwei Wörtern („VISA HFB"), die Marke steht dahinter.
        // shortcut: nur bekannte Marken, sonst bleibt der kurze Name. Ändern, wenn das Format der Beschreibung klar ist.
        if voll.uppercased().hasPrefix("VISA ") {
            let rest = String(voll.dropFirst(5))
            let marke = canonicalMerchant(for: rest)
            if marke != rest { return marke }
        }
        if MerchantLogoService.wordContains(voll.lowercased(), "otelo") { return "Otelo" }
        if let laden = firstCapture(in: voll, pattern: "^(.+?)\\s+via(?:\\s+unzer\\b.*)?$") { return kartenHaendlerName(laden) }
        return voll.uppercased().hasPrefix("CRV.") ? kartenHaendlerName(voll).nilIfEmpty : nil
    }

    /// Der Händler hinter einer Stripe-Buchung, aus dem Verwendungszweck. `nil`, wenn
    /// dort nur Kartendaten stehen („2026-01-05T10:00 Debitk.1 2030-01").
    static func stripeZweck(_ zweck: String?) -> String? {
        guard let name = cleanMerchantName(zweck) else { return nil }
        let buchstaben = name.filter(\.isLetter).count
        guard buchstaben >= 3, name.first?.isLetter == true,
              !name.lowercased().contains("stripe") else { return nil }
        return name
    }

    /// Der Name eines eigenen Kontos, wenn Geld dorthin geht oder von dort kommt.
    ///
    /// Reihenfolge: der Name des Kontos in der App („bunq"), das Institut hinter der
    /// IBAN, eine bekannte Marke im Verwendungszweck („BISON App", „Sparrate quirion
    /// AG"), zuletzt die letzten vier Stellen der IBAN.
    ///
    /// **Absichtlich nicht optional.** Die Vorgängerin lieferte `String?`, und eine
    /// Interpolation daraus schrieb wörtlich „Optional("bunq")" und „nil" in die Liste.
    /// Swift warnt dabei nur, es bricht nicht ab. Gemeldet am 20.11.2026.
    static func eigenesKontoName(iban: String, zweck: String?, bic: String? = nil) -> String {
        let sauber = iban.filter { !$0.isWhitespace }.uppercased()
        if let slot = MultibankingStore.gespeicherteSlots().first(where: {
            ($0.iban ?? "").filter({ !$0.isWhitespace }).uppercased() == sauber
        }), !slot.displayName.isEmpty {
            return slot.displayName
        }
        if let marke = BankLogoAssets.resolve(displayName: nil, logoID: nil, iban: sauber) {
            return marke.displayName
        }
        if let institut = institutAusBic(bic) { return institut }
        let text = (zweck ?? "").lowercased()
        for alias in merchantAliases where MerchantLogoService.wordContains(text, alias.needle) {
            return alias.canonical
        }
        return "Konto \(sauber.suffix(4))"
    }

    /// Institute außerhalb Deutschlands, deren IBAN keine deutsche Bankleitzahl trägt.
    /// Schlüssel: Bankkürzel und Land, die ersten sechs Zeichen der BIC. Gemeldet am
    /// 28.11.2026: Ein Übertrag an Bank Norwegian (`NORWNOK1`) hieß „Konto 1234".
    /// shortcut: nur bekannte Direktbanken; weitere bei Bedarf ergänzen.
    static let auslaendischeInstitute: [String: String] = [
        "NORWNO": "Bank Norwegian",
        "REVOLT": "Revolut",
        "BUNQNL": "bunq",
        "TRWIBE": "Wise",
        "KLRNSE": "Klarna",
    ]

    static func institutAusBic(_ bic: String?) -> String? {
        guard let bic = bic?.filter({ !$0.isWhitespace }).uppercased(), bic.count >= 6 else { return nil }
        return auslaendischeInstitute[String(bic.prefix(6))]
    }

    static func buildSearchText(
        effectiveMerchant: String,
        normalizedMerchant: String,
        empfaenger: String?,
        absender: String?,
        verwendungszweck: String?,
        additionalInformation: String?,
        iban: String?
    ) -> String {
        let values: [String] = [
            effectiveMerchant,
            normalizedMerchant,
            clean(empfaenger) ?? "",
            clean(absender) ?? "",
            clean(verwendungszweck) ?? "",
            clean(additionalInformation) ?? "",
            clean(iban) ?? "",
        ]

        return values
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    // MARK: - Internal

    private static func persistRules(_ rules: [MerchantUserRule]) {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(rules) {
            defaults.set(data, forKey: rulesStorageKey)
        }
    }

    private static func persistOverrides(_ overrides: [String: String]) {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(overrides) {
            defaults.set(data, forKey: overridesStorageKey)
        }
    }

    private static func loadRules() -> [MerchantUserRule] { eigeneRegeln.wert(UserDefaults.standard.data(forKey: rulesStorageKey)) }
    private static let eigeneRegeln = Einstellungsstand { daten in
        let decoded = daten.flatMap { try? JSONDecoder().decode([MerchantUserRule].self, from: $0) } ?? []
        // Bestandsregeln auf den Platzhalter aussortieren (siehe `saveRule`). Sie
        // können nichts anderes sein als ein Versehen, und sie verdecken die
        // richtige Regel zum selben Muster.
        //
        // Dasselbe gilt für eine Regel, die ein Muster auf sich selbst abbildet
        // („Karl Mustermann" → „Karl Mustermann"): Sie ändert nichts, **setzt aber die
        // Eigenerkennung außer Kraft**, weil Nutzerregeln vor ihr geprüft werden.
        // Gemeldet am 19.11.2026: Eine Kreditrate trug dadurch den Kontoinhaber als
        // Händler, teilte sich einen Eintrag mit zwei anderen Überweisungen und landete
        // mit ihnen unter „Sparen". Entstanden ist sie beim Nachtippen der Regel, die
        // vorher versehentlich auf „Unbekannt" zeigte.
        return decoded.filter {
            $0.merchant.caseInsensitiveCompare(unknownMerchant) != .orderedSame
                && !istSelbstbezug($0)
        }
    }

    /// Zeigt die Regel auf genau das, was ohne sie auch dastünde?
    static func istSelbstbezug(_ regel: MerchantUserRule) -> Bool {
        guard regel.matchType != .regex else { return false }
        let muster = regel.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !muster.isEmpty else { return false }
        return muster.caseInsensitiveCompare(
            regel.merchant.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    private static func loadOverrides() -> [String: String] { eigeneKorrekturen.wert(UserDefaults.standard.data(forKey: overridesStorageKey)) }
    private static let eigeneKorrekturen = Einstellungsstand { $0.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:] }

    private static func firstMatchingEnabledUserRule(
        empfaenger: String?,
        verwendungszweck: String?,
        additionalInformation: String?,
        absender: String?,
        endToEndId: String? = nil,
        direction: TransactionDirection = .unknown,
        empfaengerUltimate: String? = nil,
        empfaengerVoll: String? = nil,
        absenderVoll: String? = nil
    ) -> MerchantUserRule? {
        let rules = userRules()
            .filter { $0.enabled }
            .sorted {
                if $0.priority == $1.priority {
                    return $0.createdAt < $1.createdAt
                }
                return $0.priority < $1.priority
            }

        guard !rules.isEmpty else { return nil }

        let searchRaw = [empfaenger, absender, empfaengerUltimate, verwendungszweck, additionalInformation, endToEndId]
            .compactMap(clean)
            .joined(separator: " ")
        let searchNormalized = normalizeForSearch(searchRaw)
        let gegenseiten = gegenseitenNamen(empfaenger: empfaenger, absender: absender, direction: direction,
                                           empfaengerUltimate: empfaengerUltimate,
                                           empfaengerVoll: empfaengerVoll, absenderVoll: absenderVoll)
        let purposeRaw = [verwendungszweck, additionalInformation].compactMap(clean).joined(separator: " ")
        let purposeNormalized = normalizeForSearch(purposeRaw)
        let endToEndRaw = endToEndId ?? ""
        let endToEndNormalized = normalizeForSearch(endToEndRaw)

        for rule in rules {
            let targetRaw: String
            let targetNormalized: String
            switch rule.matchScope {
            case .searchText:
                targetRaw = searchRaw
                targetNormalized = searchNormalized
            case .empfaenger:
                if gegenseiten.contains(where: { ruleMatches(rule: rule, normalizedTarget: normalizeForSearch($0), rawTarget: $0) }) {
                    return rule
                }
                continue
            case .verwendungszweck:
                targetRaw = purposeRaw
                targetNormalized = purposeNormalized
            case .endToEndId:
                targetRaw = endToEndRaw
                targetNormalized = endToEndNormalized
            }

            if ruleMatches(rule: rule, normalizedTarget: targetNormalized, rawTarget: targetRaw) {
                return rule
            }
        }

        return nil
    }

    /// Die Namen, an denen eine Regel auf den „Empfänger" trifft: die Gegenseite, gekürzt wie
    /// gespeichert und voll. Ist sie nur der Abwickler und der Laden bekannt, zählt allein der
    /// Laden. Sonst träfe eine Regel auf „Landesbank Hessen-Thüringen" jede Kartenzahlung.
    static func gegenseitenNamen(empfaenger: String?, absender: String?, direction: TransactionDirection,
                                 empfaengerUltimate: String? = nil, empfaengerVoll: String? = nil,
                                 absenderVoll: String? = nil) -> [String] {
        if let empfaenger = clean(empfaenger)?.lowercased(),
           cardProcessorTokens.contains(where: empfaenger.contains) || empfaenger.contains("stripe") || empfaenger.hasPrefix("unzer "),
           let laden = clean(empfaengerUltimate) {
            return [laden, kartenHaendlerName(laden)]
        }
        let seiten = direction == .incoming ? [absender, absenderVoll, empfaenger] : [empfaenger, empfaengerVoll]
        return seiten.compactMap(clean).map {
            // „CRV.Laden/Adresse / Landesbank …": Der Abwickler steht hinter der Adresse.
            $0.components(separatedBy: " / ")[0]
        }
    }

    static func gegenseitenNamen(_ t: TransactionsResponse.Transaction) -> [String] {
        gegenseitenNamen(empfaenger: t.creditor?.name, absender: t.debtor?.name,
                         direction: .from(amount: t.amount?.amount), empfaengerUltimate: t.creditor?.ultimate,
                         empfaengerVoll: t.creditor?.fullName, absenderVoll: t.debtor?.fullName)
    }

    private static func ruleMatches(rule: MerchantUserRule, normalizedTarget: String, rawTarget: String) -> Bool {
        let trimmedPattern = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPattern.isEmpty else { return false }

        switch rule.matchType {
        case .contains:
            let p = normalizeForSearch(trimmedPattern)
            return !p.isEmpty && normalizedTarget.contains(p)
        case .equals:
            let p = normalizeForSearch(trimmedPattern)
            return !p.isEmpty && normalizedTarget == p
        case .regex:
            guard let regex = try? NSRegularExpression(pattern: trimmedPattern, options: [.caseInsensitive]) else {
                return false
            }
            let range = NSRange(rawTarget.startIndex..<rawTarget.endIndex, in: rawTarget)
            return regex.firstMatch(in: rawTarget, options: [], range: range) != nil
        }
    }

    /// Der Name, der angezeigt werden soll.
    ///
    /// Hat die Auflösung nichts weiter getan, als den Empfängernamen zu nehmen und auf
    /// zwei Wörter zu kürzen, gewinnt der volle Name aus der Bankantwort — dann stand in
    /// der Liste bisher „Musterhofs Frischeb" statt „Musterhofs Frischeb. Musterstadt".
    ///
    /// Wurde dagegen ein Händler **erkannt** („REWE SAGT DANKE 1234" → „Rewe"), bleibt es
    /// beim erkannten Namen: Der ist kürzer *und* besser, den vollen zu zeigen wäre ein
    /// Rückschritt. Unterschieden wird daran, ob die Kürzung des vollen Namens wieder
    /// genau das ergibt, was die Auflösung geliefert hat.
    static func anzeigeName(fuer aufloesung: MerchantResolution, vollerName: String?) -> String {
        guard let vollerName, !vollerName.isEmpty,
              // Ein selbst vergebener Name bleibt, auch wenn er der Kürzung des vollen gleicht.
              aufloesung.source != "tx_override", aufloesung.source != "user_rule"
        else { return aufloesung.effectiveMerchant }
        let gekuerzt = cleanMerchantName(YaxiService.truncateName(vollerName) ?? "") ?? ""
        guard gekuerzt.caseInsensitiveCompare(aufloesung.effectiveMerchant) == .orderedSame else {
            return aufloesung.effectiveMerchant
        }
        return cleanMerchantName(vollerName) ?? aufloesung.effectiveMerchant
    }

    /// Der Anzeigename der App, ohne das, was du selbst vergeben hast (`Haendlernamen`).
    /// Der volle Name fehlt bei Buchungen von vor dem 29.08.2026, dann bleibt es beim gekürzten.
    static func anzeigeName(_ t: TransactionsResponse.Transaction) -> String {
        anzeigeName(fuer: resolve(transaction: t),
                    vollerName: t.parsedAmount < 0 ? (t.creditor?.fullName ?? t.debtor?.fullName)
                                                   : (t.debtor?.fullName ?? t.creditor?.fullName))
    }

    /// Der Laden hinter dem Mittler, falls die Bank ihn mitliefert.
    ///
    /// Greift **nach** den Textparsern (`paypal_purpose`, `klarna_purpose`,
    /// `card_processor_purpose`) und **vor** dem Rückfall auf „(Intermediaer)": Die
    /// Parser lesen seit Jahren verlässlich aus dem Verwendungszweck, das Feld ist neu
    /// und bei manchen Banken leer. Ist es gefüllt, ist es aber die bessere Auskunft als
    /// der Name des Abwicklers.
    ///
    /// Eigene Funktion und nicht drei Mal die gleichen zwei Zeilen, weil hier die
    /// Reihenfolge die Aussage ist.
    private static func ultimateAufloesung(_ ultimate: String?) -> MerchantResolution? {
        guard let roh = clean(ultimate), !roh.isEmpty else { return nil }
        let name = kartenHaendlerName(roh)
        guard !name.isEmpty else { return nil }
        // Manche Banken wiederholen im `ultimate` den Abwickler. Das ist keine Auskunft.
        guard !cardProcessorTokens.contains(where: name.lowercased().contains) else { return nil }
        return makeResolution(merchant: name, source: "ultimate_creditor", confidence: 0.92)
    }

    /// Den Laden aus dem strukturierten Namen einer Kartenzahlung schälen.
    ///
    /// Drei Formen:
    /// - `CRV.Musterbaeckerei Sch/Beispielstraat 1/Musterdam/NL/1`
    /// - `TIERARZTPRAXIS DR. MUSTER//MUSTERSTADT/DE`
    /// - `Musterbahn AG/Musterallee 1-3/Musterstadt/DE/0`
    ///
    /// Also: alles vor dem ersten Schrägstrich, und davor ein `CRV.` weg. Die Adresse
    /// dahinter gehört dem Acquirer in Amsterdam, nicht dem Laden.
    ///
    /// **Nur `CRV.` wird abgeschnitten**, kein beliebiges Präfix. Bei `LIME.FAHRT ABCD`
    /// oder `BOLT.RIDE` ist das Präfix die Marke und der Rest die Fahrt — generisches
    /// Abschneiden machte daraus „FAHRT ABCD". Und ein Laden namens „Dr. Meier/…"
    /// verlöre seinen Titel.
    static func kartenHaendlerName(_ roh: String) -> String {
        var rest = roh
        if rest.count > 4, rest.prefix(4).uppercased() == "CRV." {
            rest = String(rest.dropFirst(4))
        }
        if let schraeg = rest.firstIndex(of: "/") {
            rest = String(rest[rest.startIndex..<schraeg])
        }
        rest = ohneTerminalnummer(rest)
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Die Terminalnummer der Girocard hinten abschneiden.
    ///
    /// Manche Zahlungen tragen sie im Namen: „Baeckerei Muster KG 1234 Gir 12345678".
    /// Derselbe Laden heißt an anderen Tagen „Baeckerei Muster KG", und damit zerfällt
    /// er in zwei Händler — mit zwei Einträgen in der Liste, zwei Gruppen in den
    /// Auswertungen, und eine Regel, die nur die eine Hälfte trifft.
    ///
    /// Geschnitten wird am Wort `GIR` mit folgender Ziffernfolge, mitsamt einer direkt
    /// davorstehenden Filialnummer. Ein Laden, der wirklich „Gir" heißt, trägt danach
    /// keine Ziffern.
    private static func ohneTerminalnummer(_ name: String) -> String {
        let teile = name.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let girIndex = teile.firstIndex(where: { $0.caseInsensitiveCompare("gir") == .orderedSame }),
              girIndex + 1 < teile.count,
              teile[girIndex + 1].allSatisfy(\.isNumber)
        else { return name }

        var ende = girIndex
        // Die Filialnummer unmittelbar davor gehört dazu, der Ladenname nicht.
        if ende > 1, teile[ende - 1].allSatisfy(\.isNumber) { ende -= 1 }
        guard ende > 0 else { return name }
        return teile[0..<ende].joined(separator: " ")
    }

    private static func makeResolution(merchant: String, source: String, confidence: Double) -> MerchantResolution {
        // Namen, die der Nutzer selbst vergeben hat, bleiben, wie er sie geschrieben hat.
        let vomNutzer = source == "tx_override" || source == "user_rule"
        let cleaned = cleanMerchantName(vomNutzer ? merchant : ohneOrtUndFilialnummer(merchant)) ?? unknownMerchant
        let canonical = vomNutzer ? cleaned : canonicalMerchant(for: cleaned)
        return MerchantResolution(
            effectiveMerchant: canonical,
            normalizedMerchant: normalizeForSearch(canonical),
            source: source,
            confidence: confidence
        )
    }

    private static func extractPayPalMerchant(from text: String?) -> String? {
        guard let text else { return nil }

        if let merchant = firstCapture(in: text, pattern: "(?i)ihr\\s+einkauf\\s+bei\\s+(.+)$") {
            return cleanMerchantName(merchant)
        }
        if let merchant = firstCapture(in: text, pattern: "(?i)/\\.\\s*([^,;/]{2,120})\\s*,\\s*ihr\\s+einkauf\\s+bei") {
            return cleanMerchantName(merchant)
        }
        if let merchant = firstCapture(in: text, pattern: "(?i)purchase\\s+at\\s+(.+)$") {
            return cleanMerchantName(merchant)
        }
        if let merchant = firstCapture(in: text, pattern: "(?i)paypal\\s*[\\*:\\-]?\\s*([^,;/]{2,100})") {
            return cleanMerchantName(merchant)
        }
        return nil
    }

    private static func extractKlarnaMerchant(from text: String?) -> String? {
        guard let text else { return nil }

        if let merchant = firstCapture(in: text, pattern: "(?i)purchase\\s+at\\s+(.+)$") {
            return cleanMerchantName(merchant)
        }
        if let merchant = firstCapture(in: text, pattern: "(?i)klarna\\s*[\\*:\\-]?\\s*([^,;/]{2,100})") {
            return cleanMerchantName(merchant)
        }
        return nil
    }

    private static func extractCardProcessorMerchant(from text: String?) -> String? {
        guard let text else { return nil }

        if text.lowercased().contains("zahl.system") || text.lowercased().contains("debitmastercard") {
            return nil
        }
        if let merchant = firstCapture(in: text, pattern: "(?i)purchase\\s+at\\s+(.+)$") {
            return cleanMerchantName(merchant)
        }
        if let merchant = firstCapture(in: text, pattern: "(?i)ihr\\s+einkauf\\s+bei\\s+(.+)$") {
            return cleanMerchantName(merchant)
        }
        return nil
    }

    private static func extractABWAMerchant(from text: String?) -> String? {
        guard let text else { return nil }
        // ISO 20022 ABWA structured format used in card transactions by some German banks:
        // e.g. "ABWA+CRV.Cafeteria Muster/Street/City/Country/PostalCode"
        // Captures the merchant name between the dot and the first slash.
        if let merchant = firstCapture(in: text, pattern: "ABWA\\+[A-Z0-9]+\\.([^/\\n]{2,80})/") {
            return cleanMerchantName(merchant)
        }
        return nil
    }

    /// Händler aus dem Verwendungszweck einer Kartenzahlung.
    ///
    /// easybank (und andere österreichische Institute) liefern drei Segmente:
    ///
    ///     Bezahlung Karte  MC/000012345 | MUSTERMARKT 1234 D001 05.01. 10:00 | MUSTERMARKT 123\\MUSTERSTADT\
    ///
    /// Der Händler steht im dritten Segment vor dem doppelten Backslash, der Ort dahinter.
    /// Verlässlicher Anker ist die Uhrzeit `HH:MM` am Ende des zweiten Segments — danach
    /// beginnt der Name. Fehlt der Ortsteil, greift die zweite Variante: alles nach der
    /// Uhrzeit bis zum Zeilenende.
    private static func extractKartenzahlungMerchant(from text: String?) -> String? {
        guard let text else { return nil }
        let kandidat = firstCapture(in: text, pattern: "\\d{1,2}:\\d{2}\\s*(.+?)\\\\")
            ?? firstCapture(in: text, pattern: "\\d{1,2}:\\d{2}\\s*(.{3,60})$")
        guard let kandidat else { return nil }
        return cleanMerchantName(filialnummerEntfernen(kandidat))
    }

    /// Schneidet Filial- und Terminalnummern am Ende ab: „BEISPIELKAUF DANKT 0001234" → „BEISPIELKAUF
    /// DANKT". Ohne das bekäme jede Filiale ihren eigenen Händler — in der Umsatzliste
    /// unschön, in der Fixkosten-Gruppierung schädlich, und für die Logo-Suche wertlos.
    /// Ein rein numerischer Rest wäre kein Name mehr, deshalb der Buchstaben-Test.
    static func filialnummerEntfernen(_ name: String) -> String {
        var rest = name.trimmingCharacters(in: .whitespaces)
        while let letzte = rest.split(separator: " ").last,
              letzte.count >= 2,
              letzte.allSatisfy({ $0.isNumber }) {
            let gekuerzt = rest.dropLast(letzte.count).trimmingCharacters(in: .whitespaces)
            guard gekuerzt.contains(where: { $0.isLetter }) else { break }
            rest = gekuerzt
        }
        return rest
    }

    private static func extractGenericMerchant(from text: String?) -> String? {
        guard let text else { return nil }
        if let merchant = firstCapture(in: text, pattern: "(?i)(?:purchase\\s+at|einkauf\\s+bei|zahlung\\s+an)\\s+(.+)$") {
            return cleanMerchantName(merchant)
        }
        return nil
    }

    private static func isCashWithdrawal(payee: String, purpose: String?, additionalInformation: String?) -> Bool {
        if payee.contains("ga nr") || payee.hasPrefix("f0") {
            return true
        }
        let purposeLower = (purpose ?? "").lowercased()
        let additionalLower = (additionalInformation ?? "").lowercased()
        return purposeLower.contains("bargeldausz")
            || purposeLower.contains("geldautomat")
            || additionalLower.contains("barauszahl")
    }

    private static func canonicalMerchant(for merchant: String) -> String {
        let lower = merchant.lowercased()
        // Wortgrenzen-Treffer: „otto" darf nicht in „Lotto24" matchen.
        for alias in merchantAliases where MerchantLogoService.wordContains(lower, alias.needle) {
            return alias.canonical
        }
        return merchant
    }

    private static func cleanMerchantName(_ value: String?) -> String? {
        guard let value else { return nil }

        var result = value
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r,.;:!?/\\|-_()[]{}"))
        // Eine Klammer, die im Namen aufgeht, gehört dazu: sonst hieß es „Kartenzahlung (Intermediaer".
        if result.filter({ $0 == "(" }).count > result.filter({ $0 == ")" }).count,
           value.trimmingCharacters(in: .whitespaces).hasSuffix(")") {
            result += ")"
        }
        let originalLower = result.lowercased()

        let stripLeadingPatterns = [
            "^(?i)crv\\*\\s*",
            "^(?i)pp\\.\\d+\\.pp/\\.\\s*",
            "^(?i)paypal\\*\\s*",
            "^(?i)klarna\\*\\s*",
        ]
        for pattern in stripLeadingPatterns {
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }

        if let merchant = firstCapture(in: result, pattern: "(?i)ihr\\s+einkauf\\s+bei\\s+(.+)$") {
            result = merchant
        } else if let merchant = firstCapture(in: result, pattern: "(?i)purchase\\s+at\\s+(.+)$") {
            result = merchant
        }

        let cutMarkers = [
            " zahl.system",
            " debitmastercard",
            " debitk.",
            " pp.",
            " /pp",
        ]
        let lower = result.lowercased()
        for marker in cutMarkers {
            if let range = lower.range(of: marker) {
                result = String(result[..<range.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r,.;:!?/\\|-_()[]{}"))
                break
            }
        }

        if originalLower.contains("crv*"),
           let merchantOnly = firstCapture(in: result, pattern: "^(?i)(.+?)(?:\\s+\\d{4,}.*)$") {
            result = merchantOnly
        }

        if result.isEmpty {
            return nil
        }
        if result == "...................." ||
            result.replacingOccurrences(of: ".", with: "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }

        result = normalizeDisplayCasing(result)
        return result.isEmpty ? nil : result
    }

    /// „01234 McDonalds//Musterstadt/DE": Filialnummer vorn, Ort hinten. Beides gehört
    /// nicht zum Namen, und mit beidem hieß derselbe Laden je Filiale anders.
    static func ohneOrtUndFilialnummer(_ name: String) -> String {
        var rest = name
        if let ort = rest.range(of: "//") {
            rest = String(rest[..<ort.lowerBound])
        }
        return ohneFilialnummer(rest.trimmingCharacters(in: .whitespaces))
    }

    /// Eine vorangestellte Nummer fällt weg, wenn sie allein steht: „01234 McDonalds",
    /// „1234-56789 Musterstadt", „12345678 Beispielort" (Filial- und Terminalnummern, gemeldet
    /// am 27.11.2026). Sie bleibt, wenn sie am Wort hängt („25hours Hotel", „7eleven")
    /// oder mit dem nächsten Wort eine bekannte Marke ist („1822 direkt").
    static func ohneFilialnummer(_ name: String) -> String {
        var teile = name.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        while teile.count > 1, let erstes = teile.first,
              erstes.contains(where: \.isNumber),
              erstes.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "." }) {
            let zusammen = (erstes + teile[1]).lowercased()
            let mitLeer = (erstes + " " + teile[1]).lowercased()
            if nummernMarken.contains(where: { zusammen.hasPrefix($0) || mitLeer.hasPrefix($0) }) { break }
            teile.removeFirst()
        }
        return teile.joined(separator: " ")
    }

    /// Marken, deren Name mit einer frei stehenden Zahl beginnt.
    private static let nummernMarken: [String] = ["1822direkt", "1822 direkt", "1&1", "4711", "1komma5"]

    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let collapsed = value
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func normalizeForSearch(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "de_DE"))
            .replacingOccurrences(of: "ß", with: "ss")
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeDisplayCasing(_ value: String) -> String {
        let parts = value
            .split(separator: " ", omittingEmptySubsequences: true)
            .map { normalizeWordCasing(String($0)) }

        return parts.joined(separator: " ")
    }

    private static func normalizeWordCasing(_ word: String) -> String {
        guard !word.isEmpty else { return word }

        let simplified = word.uppercased().replacingOccurrences(of: ".", with: "")
        if let legal = legalFormCanonical[simplified] {
            return legal
        }

        if word.contains(where: \.isNumber) {
            return word
        }

        let isUpper = word == word.uppercased()
        let isLower = word == word.lowercased()
        guard isUpper || isLower else {
            return word
        }

        let lower = word.lowercased()
        guard let first = lower.first else { return lower }
        return String(first).uppercased() + lower.dropFirst()
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[captureRange])
    }
}
