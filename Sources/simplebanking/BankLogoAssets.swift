import Foundation

// MARK: - Bank Logo Mapping (Germany)

enum BankLogoAssets {
    struct BankBrand: Hashable {
        let id: String
        let displayName: String
        let logoURL: URL
        let accentColor: String
        let keywords: [String]
    }

    static let brands: [BankBrand] = [
        BankBrand(
            id: "sparkasse",
            displayName: "Sparkasse",
            logoURL: bundled("sparkasse"),
            accentColor: "FF0000",
            keywords: ["sparkasse", "spk", "stadtsparkasse", "kreissparkasse", "landessparkasse", "nasspa", "haspa", "ospa"]
        ),
        BankBrand(
            id: "volksbank",
            displayName: "Volksbank / Raiffeisenbank",
            logoURL: bundled("volk"),
            accentColor: "003399",
            keywords: ["volksbank", "raiffeisenbank", "vr bank", "vr-bank", "raiffeisen", "voba", "genobank", "sparda"]
        ),
        BankBrand(
            id: "deutsche-bank",
            displayName: "Deutsche Bank",
            logoURL: bundled("deutsche"),
            accentColor: "0018A8",
            keywords: ["deutsche bank"]
        ),
        BankBrand(
            id: "commerzbank",
            displayName: "Commerzbank",
            logoURL: bundled("commerz"),
            accentColor: "FFCC00",
            keywords: ["commerzbank"]
        ),
        BankBrand(
            id: "postbank",
            displayName: "Postbank",
            logoURL: bundled("post"),
            accentColor: "FFCC00",
            keywords: ["postbank"]
        ),
        BankBrand(
            id: "unicredit",
            displayName: "HypoVereinsbank",
            logoURL: bundled("unicredit"),
            accentColor: "D71920",
            keywords: ["hypovereinsbank", "hvb", "unicredit"]
        ),
        BankBrand(
            id: "ing",
            displayName: "ING",
            logoURL: bundled("ing"),
            accentColor: "FF6200",
            keywords: ["ing", "ing-diba", "ing diba", "ing deutschland"]
        ),
        BankBrand(
            id: "dkb",
            displayName: "DKB",
            logoURL: bundled("dkb"),
            accentColor: "005E7D",
            keywords: ["dkb", "deutsche kreditbank"]
        ),
        BankBrand(
            id: "comdirect",
            displayName: "comdirect",
            logoURL: bundled("comdirect"),
            accentColor: "FFD700",
            keywords: ["comdirect"]
        ),
        BankBrand(
            id: "norisbank",
            displayName: "norisbank",
            logoURL: wiki("Norisbank_2021_logo.svg"),
            accentColor: "007A3D",
            keywords: ["norisbank"]
        ),
        BankBrand(
            id: "consorsbank",
            displayName: "Consorsbank",
            logoURL: bundled("consors"),
            accentColor: "003B7E",
            keywords: ["consorsbank", "consors", "bnp paribas"]
        ),
        BankBrand(
            id: "1822direkt",
            displayName: "1822direkt",
            logoURL: bundled("1822direkt"),
            accentColor: "E30613",
            keywords: ["1822direkt", "1822"]
        ),
        BankBrand(
            id: "n26",
            displayName: "N26",
            logoURL: bundled("n26"),
            accentColor: "36A18B",
            keywords: ["n26", "number26"]
        ),
        BankBrand(
            id: "c24",
            displayName: "C24 Bank",
            logoURL: bundled("c24"),
            accentColor: "003C64",
            keywords: ["c24"]
        ),
        BankBrand(
            id: "vivid",
            displayName: "Vivid Money",
            logoURL: bundled("vivid"),
            accentColor: "6C3AFF",
            keywords: ["vivid"]
        ),
        BankBrand(
            id: "tomorrow",
            displayName: "Tomorrow Bank",
            logoURL: bundled("tomorrow"),
            accentColor: "1A1A1A",
            keywords: ["tomorrow"]
        ),
        BankBrand(
            id: "targobank",
            displayName: "Targobank",
            logoURL: bundled("targo"),
            accentColor: "003A65",
            keywords: ["targobank", "targo"]
        ),
        BankBrand(
            id: "santander",
            displayName: "Santander",
            logoURL: bundled("santander"),
            accentColor: "EC0000",
            keywords: ["santander"]
        ),
        BankBrand(
            id: "degussa",
            displayName: "Degussa Bank",
            logoURL: wiki("Degussa_Bank_Logo.svg"),
            accentColor: "003366",
            keywords: ["degussa"]
        ),
        BankBrand(
            id: "psd",
            displayName: "PSD Bank",
            logoURL: bundled("psd"),
            accentColor: "009EE3",
            keywords: ["psd bank"]
        ),
        BankBrand(
            id: "oldenburgische",
            displayName: "Oldenburgische Landesbank",
            logoURL: bundled("olb"),
            accentColor: "003366",
            keywords: ["oldenburgische landesbank", "olb"]
        ),
        BankBrand(
            id: "apobank",
            displayName: "apoBank",
            logoURL: bundled("apo"),
            accentColor: "003B7E",
            keywords: ["apobank", "apo bank", "apotheker"]
        ),
        BankBrand(
            id: "gls",
            displayName: "GLS Bank",
            logoURL: bundled("gls"),
            accentColor: "006633",
            keywords: ["gls bank", "gls gemeinschaftsbank"]
        ),
        BankBrand(
            id: "triodos",
            displayName: "Triodos Bank",
            logoURL: bundled("triodos"),
            accentColor: "004B3A",
            keywords: ["triodos"]
        ),
        BankBrand(
            id: "ethikbank",
            displayName: "EthikBank",
            logoURL: bundled("ethik"),
            accentColor: "009640",
            keywords: ["ethikbank"]
        ),
        BankBrand(
            id: "helaba",
            displayName: "Landesbank Hessen-Thuringen",
            logoURL: wiki("Helaba_logo.svg"),
            accentColor: "004F9F",
            keywords: ["landesbank hessen", "helaba", "landesbank hessen-thuringen", "landesbank hessen-thueringen"]
        ),
        BankBrand(
            id: "bundesbank",
            displayName: "Deutsche Bundesbank",
            logoURL: bundled("bundes"),
            accentColor: "003399",
            keywords: ["bundesbank"]
        ),
        BankBrand(
            id: "revolut",
            displayName: "Revolut",
            logoURL: bundled("revolut"),
            accentColor: "191C1F",
            keywords: ["revolut"]
        ),
    ]

    private static let brandsByID: [String: BankBrand] = {
        Dictionary(uniqueKeysWithValues: brands.map { ($0.id, $0) })
    }()

    private static let logoIDMapping: [String: String] = [
        "sparkasse": "sparkasse",
        "spk": "sparkasse",
        "vr": "volksbank",
        "volksbank": "volksbank",
        "raiffeisen": "volksbank",
        "deutsche-bank": "deutsche-bank",
        "deutschebank": "deutsche-bank",
        "commerzbank": "commerzbank",
        "postbank": "postbank",
        "ing": "ing",
        "dkb": "dkb",
        "comdirect": "comdirect",
        "n26": "n26",
        "c24": "c24",
        "targobank": "targobank",
        "santander": "santander",
        "revolut": "revolut",
    ]

    private static let blzMapping: [String: String] = [
        "50070010": "deutsche-bank",
        "10070000": "deutsche-bank",
        "50070024": "deutsche-bank",
        "50040000": "commerzbank",
        "50080000": "commerzbank",
        "50010517": "ing",
        "12030000": "dkb",
        "10011001": "n26",
        "10022400": "c24",
        "50024024": "c24",
        "50010060": "postbank",
        "44010046": "postbank",
        "30020900": "targobank",
        "20041111": "comdirect",
        "20041133": "comdirect",
        "10077777": "norisbank",
        "10010010": "revolut",
    ]

    private static let blzPrefixMapping: [String: String] = [
        "120": "dkb",
        // "500" removed: too broad — catches Sparkasse Frankfurt and others.
        // "100" removed: too broad — catches Revolut (10010010), N26 (10011001), etc.
        // Deutsche Bank and comdirect are covered by exact BLZ entries.
        "200": "comdirect",
    ]

    static func resolve(displayName: String?, logoID: String?, iban: String?) -> BankBrand? {
        if let logoID, let byLogo = find(byLogoID: logoID) {
            return withGeneratedColor(byLogo)
        }
        if let displayName, let byName = find(byName: displayName) {
            return withGeneratedColor(byName)
        }
        if let iban, let byIBAN = find(byIBAN: iban) {
            return withGeneratedColor(byIBAN)
        }
        // Letzter Ausweg: der YAXI-Catalog. Er führt 192 Logos, die handgepflegte
        // Liste `brands` nur 29 — für alle übrigen lag das Logo bisher ungenutzt im
        // Bundle und der Slot bekam gar keins (aufgefallen an bunq). Bewusst zuletzt,
        // damit die kuratierten Marken mit ihren Keywords und BLZ-Regeln Vorrang
        // behalten; für sie ändert sich dadurch nichts.
        if let fromCatalog = find(inCatalog: logoID, displayName: displayName) {
            return fromCatalog
        }
        return nil
    }

    /// Baut eine Marke direkt aus dem Catalog. Sucht zuerst über die logoID, dann über
    /// den Anzeigenamen — bei frisch eingerichteten Slots steht die logoID noch nicht
    /// fest (`BalanceBar` heilt sie erst nachträglich).
    static func find(inCatalog logoID: String?, displayName: String?) -> BankBrand? {
        for candidate in [logoID, displayName] {
            guard let candidate else { continue }
            let key = normalize(candidate).replacingOccurrences(of: " ", with: "")
            guard !key.isEmpty, BankLogoCatalog.availableLogoIds.contains(key) else { continue }
            let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return BankBrand(
                id: key,
                displayName: name.isEmpty ? key : name,
                logoURL: bundled(key),
                accentColor: primaryColor(forLogoId: key) ?? "808080",
                keywords: []
            )
        }
        return nil
    }

    /// Überschreibt `accentColor` mit der primary-Brand-Color aus dem YAXI-
    /// Catalog (= zentrale Quelle seit der Catalog-Migration 2026-05-22).
    /// Catalog-Farben sind strukturiert (`primaryColor`-Feld) statt aus
    /// SVG-data-Attributen parsiert.
    private static func withGeneratedColor(_ brand: BankBrand) -> BankBrand {
        guard let color = primaryColor(forLogoId: brand.id) else {
            return brand
        }
        return BankBrand(
            id: brand.id,
            displayName: brand.displayName,
            logoURL: brand.logoURL,
            accentColor: color,
            keywords: brand.keywords
        )
    }

    /// Public-API für Brand-Color-Lookup (ersetzt den alten
    /// `GeneratedBankColors.primaryColor(forLogoId:)`). Holt sich den Wert
    /// aus `BankLogoCatalog`. Hex-String mit oder ohne `#`-Präfix.
    static func primaryColor(forLogoId logoId: String) -> String? {
        guard let hex = BankLogoCatalog.primaryColor(forLogoId: logoId) else {
            return nil
        }
        return hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    }

    static func find(byLogoID logoID: String) -> BankBrand? {
        let key = normalize(logoID).replacingOccurrences(of: " ", with: "")
        for (needle, brandID) in logoIDMapping {
            if key.contains(needle), let brand = brandsByID[brandID] {
                return brand
            }
        }
        return nil
    }

    static func find(byName name: String) -> BankBrand? {
        let normalizedName = normalize(name)
        guard !normalizedName.isEmpty else { return nil }

        return brands.first { brand in
            brand.keywords.contains { keyword in
                normalizedName.contains(normalize(keyword))
            }
        }
    }

    static func find(byIBAN iban: String) -> BankBrand? {
        let cleanIBAN = iban
            .replacingOccurrences(of: " ", with: "")
            .uppercased()
        guard cleanIBAN.hasPrefix("DE"), cleanIBAN.count >= 12 else {
            return nil
        }

        let start = cleanIBAN.index(cleanIBAN.startIndex, offsetBy: 4)
        let end = cleanIBAN.index(start, offsetBy: 8)
        let blz = String(cleanIBAN[start..<end])
        let prefix3 = String(blz.prefix(3))
        let digit4 = blz.count >= 4 ? String(blz[blz.index(blz.startIndex, offsetBy: 3)]) : ""

        if let brandID = blzMapping[blz], let brand = brandsByID[brandID] {
            return brand
        }
        // Die vierte Stelle vor der dreistelligen Vorwahl — und die Reihenfolge ist der
        // ganze Punkt.
        //
        // Im deutschen Bankleitzahlenschema sagt die vierte Stelle, zu welcher
        // Institutsgruppe eine Bank gehört: 5 heißt Sparkasse, 6 und 9 heißen Volks- und
        // Raiffeisenbank. Das ist eine Eigenschaft der Bank. Die ersten drei Stellen
        // sagen nur, wo sie sitzt — in einer Region sitzen aber alle Gruppen.
        //
        // Gemeldet am 28.09.2026: Bei einem Kunden trug die Hamburger Sparkasse das
        // „C" von comdirect. Ursache war die Vorwahl `200` für Hamburg, die auf
        // comdirect zeigte und damit jede Hamburger Bank einfing — die HASPA
        // (200 505 50) ebenso wie die Hamburger Volksbank (201 900 03).
        //
        // Die Vorwahl bleibt, sie trägt comdirect (200 411 xx, vierte Stelle 1), aber
        // erst nach der Gruppenkennung. Genau das meinte schon der Kommentar an
        // `blzPrefixMapping`, als „500" und „100" als zu grob herausflogen.
        if digit4 == "5" {
            return brandsByID["sparkasse"]
        }
        if digit4 == "6" || digit4 == "9" {
            return brandsByID["volksbank"]
        }

        if let brandID = blzPrefixMapping[prefix3], let brand = brandsByID[brandID] {
            return brand
        }
        return nil
    }

    private static func normalize(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "de_DE"))
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    // MARK: - Dark Mode Detection

    /// Gibt true zurück wenn das Logo dieser Bank im Dark Mode invertiert werden soll.
    /// Kriterien (seit Catalog-Migration 2026-05-22):
    /// 1. YAXI-Catalog stellt für diese logoId eine `svg-mask`-Variante bereit
    ///    (= Bank gibt einen Single-Color-Silhouette-Asset an, „maskable").
    /// 2. Lineare Rec.709-Luminanz der `primaryColor` < 0.10 (= Brand ist so
    ///    dunkel, dass es auf Dark-Mode-Hintergrund untergeht).
    static func isDark(brandId: String) -> Bool {
        return darkBrandIDs.contains(brandId)
    }

    /// Bewusst nur über `brands`, nicht über den ganzen Catalog: `primaryColor` beschreibt
    /// die Wortmarke, nicht das gerenderte SVG. bunq etwa führt `#000000`, zeigt aber eine
    /// bunte Kachel mit weißer Schrift — ein `.colorInvert()` darauf färbt die Balken um.
    /// Katalog-Marken (siehe `find(inCatalog:displayName:)`) bleiben deshalb uninvertiert;
    /// wer das ändern will, muss die Tinte aus dem SVG lesen, nicht aus `primaryColor`.
    private static let darkBrandIDs: Set<String> = {
        var result: Set<String> = []
        for brand in brands {
            // 1. Maskable?
            guard BankLogoCache.hasMask(forLogoId: brand.id) else { continue }
            // 2. Brand-Hauptfarbe dunkel?
            guard let hex = BankLogoCatalog.primaryColor(forLogoId: brand.id) else { continue }
            if isHexColorDark(hex) { result.insert(brand.id) }
        }
        return result
    }()

    /// Liefert true wenn die Brandfarbe so dunkel ist, dass das Logo auf einem dunklen
    /// Hintergrund untergehen würde. Gerechnet mit korrekter Gamma-Linearisierung
    /// (sRGB → linear) + Rec.709-Luminanz, sonst überschätzt rot/blau die Helligkeit
    /// und Banken wie Deutsche Bank (#1e2a78) fallen knapp über die Schwelle, obwohl
    /// sie offensichtlich dunkel sind.
    static func isHexColorDark(_ hex: String) -> Bool {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        // 6-stellig RGB oder 8-stellig RGBA — Alpha wird für Luminanz ignoriert.
        // Auch 3-stellig (Shortcut „#000" = „#000000") akzeptieren.
        let normalized: String
        if h.count == 3 {
            normalized = h.map { "\($0)\($0)" }.joined()
        } else if h.count == 6 || h.count == 8 {
            normalized = String(h.prefix(6))
        } else {
            return false
        }
        guard let n = UInt64(normalized, radix: 16) else { return false }
        let r = sRGBToLinear(Double((n >> 16) & 0xFF) / 255)
        let g = sRGBToLinear(Double((n >> 8)  & 0xFF) / 255)
        let b = sRGBToLinear(Double(n         & 0xFF) / 255)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance < 0.10
    }

    /// IEC 61966-2-1 sRGB-Decoding zu linearem Wert für korrekte Luminanzberechnung.
    private static func sRGBToLinear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    /// Returns a file URL to an SVG extracted from the YAXI catalog into the
    /// user cache directory. Replaces the old `Resources/bank-logos/*.svg`
    /// bundling — alle Logos werden jetzt aus `yaxi-bank-catalog.json` lazy
    /// in `~/Library/Caches/<bundle>/bank-logos/` extrahiert.
    private static func bundled(_ name: String) -> URL {
        BankLogoCache.url(forLogoId: name) ?? URL(fileURLWithPath: "/")
    }

    private static func wiki(_ filename: String, width: Int = 72) -> URL {
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? filename
        let raw = "https://commons.wikimedia.org/wiki/Special:FilePath/\(encoded)?width=\(width)"
        if let url = URL(string: raw) {
            return url
        }
        return URL(fileURLWithPath: "/")
    }
}
