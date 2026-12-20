import Foundation

/// Gemeinsame Fachregeln für macOS und iOS, auf beiden Seiten gleich halten (Lastenheft V2.2).
/// Kein Netz, keine Ablage: nur Text hinein, Text heraus.
enum MerchantNames {
    // MARK: - Kartenkauf (K01 bis K04)

    /// `false`: ausgeschlossen, auch wenn daneben ein Kartenwort steht. `nil`: kein Hinweis.
    static func cardEvidence(_ text: String) -> Bool? {
        let all = text.lowercased()
        if ["überweisung", "ueberweisung", "umbuchung", "dauerauftrag", "lastschrift", "bargeldaus", "barauszahl", "geldautomat",
            "storno", "rückbuchung", "rueckbuchung", "rückerstattung", "rueckerstattung", "card verification", "kartenprüfung"]
            .contains(where: all.contains) { return false }
        // Manche Banken kleben eine Kennung vor das Wort, deshalb nur Buchstaben davor ausschließen.
        return all.prefix(1024).range(of: #"(?<!\p{L})(?<!kein )(?<!keine )(?<!ohne )(?:kartenzahlung|karteneinsatz|debitk\.|zahl\.system|kreditkartenzahlung|girocard|card payment|debit mastercard|kontaktlos bezahl)"#,
                                      options: .regularExpression) == nil ? nil : true
    }

    /// Ein Merkmal muss den Kartenkauf belegen, Ausschlüsse gehen immer vor. `purpose`: die Zeilen, wie die Bank sie schickt.
    static func isCardPurchase(raw: String, ultimate: String? = nil, purpose: [String] = [], bunqCard: Bool = false) -> Bool {
        let text = purpose.joined(separator: " ")
        // Mit und ohne Leerzeichen: Banken brechen mitten im Wort um.
        let evidence = [cardEvidence(text), cardEvidence(purpose.joined())]
        guard !evidence.contains(false) else { return false }
        let shop = source(raw, ultimate).text
        if evidence.contains(true) || isCurve(raw.trimmingCharacters(in: .whitespaces)) || isCurve(shop) { return true }
        // bunq hängt bei Kartenzahlungen den Ort und einen Ländercode an den Händler an.
        let line = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return bunqCard && !shop.isEmpty && line.hasPrefix(shop.lowercased() + " ") &&
            line.dropFirst(shop.count).range(of: #"^\s+\p{L}.*,\s*[a-z]{2}$"#, options: .regularExpression) != nil
    }

    private static func isCurve(_ text: String) -> Bool {
        let t = text.uppercased()
        return (t.hasPrefix("CRV*") || t.hasPrefix("CRV.")) && t.dropFirst(4).contains(where: \.isLetter)
    }

    // MARK: - Händlertext (T01 bis T09)

    static let processors = [("landesbank hessen", "Landesbank Hessen-Thüringen"), ("adyen", "Adyen"), ("nexi", "Nexi"),
                             ("payone", "Payone"), ("fiserv", "Fiserv"), ("worldline", "Worldline"), ("stripe", "Stripe"),
                             ("sumup", "SumUp"), ("unzer", "Unzer"), ("paypal", "PayPal"), ("klarna", "Klarna")]

    private static func processor(_ text: String) -> String? {
        let t = text.lowercased()
        return processors.first { t.hasPrefix($0.0) && t.dropFirst($0.0.count).first?.isLetter != true }?.1
    }

    /// Der Laden hinter einem Abwickler steht in `ultimate`, sonst im Namen der Gegenseite.
    private static func source(_ raw: String, _ ultimate: String?) -> (text: String, via: String?) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines), via = processor(text)
        guard via != nil || text.isEmpty else { return (text, nil) }
        let shop = ultimate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (processor(shop) == nil ? shop : "", via)
    }

    /// Nur für Buchungen, die `isCardPurchase` schon bestanden haben. `nil`: kein Laden erkennbar, etwa nur „PayPal“.
    static func fragment(raw: String, ultimate: String? = nil) -> MerchantFragment? {
        let (source, via) = source(raw, ultimate)
        // Ein überlanger Text wird nie passend gekürzt.
        guard safe(source) else { return nil }
        let curve = isCurve(source)
        var name = curve ? String(source.dropFirst(4)) : source
        if let i = name.range(of: "//") { name = String(name[..<i.lowerBound]) }
        // Ein einzelner Schrägstrich gehört zum Namen, erst eine Kette ist eine Adresse.
        if name.filter({ $0 == "/" }).count >= (curve || via != nil ? 2 : 3), let slash = name.firstIndex(of: "/") {
            name = String(name[..<slash])
        }
        if curve { name = without(name, #"\s+Amsterdam\s+NL\s*$"#) }
        name = words(without(name, #"\s+(?:\d{3,}\s+)?GIR\s+\d+\s*$"#)).joined(separator: " ")
        guard !name.isEmpty, processor(name) == nil else { return nil }
        return MerchantFragment(text: name, via: curve ? "Curve" : via)
    }

    private static let generic: Set<String> = ["restaurant", "ristorante", "gaststaette", "hotel", "tankstelle", "cafe", "bar", "bistro",
        "kiosk", "baeckerei", "metzgerei", "fleischerei", "konditorei", "pizzeria", "supermarkt", "apotheke", "drogerie", "imbiss",
        "kantine", "parkhaus", "parken", "parking", "taxi", "shop", "store", "onlineshop", "markt", "friseur", "einkauf",
        "kartenzahlung", "umsatz", "terminal", "pos", "ecom", "und", "unbekannt", "issuer", "nonref", "notprovided", "nicht",
        "angegeben", "haendler", "laden", "gmbh", "filiale"]
    /// shortcut: nur die größten Städte und die Sitze der Kartendienste. Ein kleinerer Ort allein gälte als Name.
    private static let places: Set<String> = ["berlin", "hamburg", "muenchen", "koeln", "frankfurt", "stuttgart", "duesseldorf", "leipzig",
        "dortmund", "essen", "bremen", "dresden", "hannover", "nuernberg", "duisburg", "bochum", "wuppertal", "bielefeld", "bonn",
        "muenster", "mannheim", "karlsruhe", "augsburg", "wiesbaden", "braunschweig", "kiel", "aachen", "freiburg", "mainz", "luebeck",
        "erfurt", "rostock", "kassel", "potsdam", "wien", "zuerich", "amsterdam", "luxembourg", "luxemburg", "london", "dublin",
        "am", "main", "im", "breisgau", "de", "nl", "lu", "ie", "gb", "at", "ch"]

    /// Steht der Text für genau einen Laden? Gattung, Ort, Adresse, Nummer, Kennung und beschädigte Namen nicht (T06, T09).
    static func isSpecific(_ text: String) -> Bool {
        let keys = words(text).map(letters).filter { !$0.isEmpty }
        guard (6...160).contains(keys.joined().count), !text.contains("@"), !text.contains("*"),
              // Ein verlorenes Zeichen steht mitten im Wort, ein Fragezeichen am Ende ist Satzzeichen.
              !text.contains("\u{FFFD}"), !words(text).contains(where: { $0.dropLast().contains("?") }),
              !keys.allSatisfy({ k in
                  let plain = k.filter { !$0.isNumber }
                  return plain.isEmpty || generic.contains(plain) || places.contains(plain)
              }),
              text.range(of: #"\p{L}{3}"#, options: .regularExpression) != nil,
              text.range(of: #"^\d{5}\s|^(?:\S+\s+)?\S*(?:straße|strasse|str\.|weg|platz|allee|gasse|ring|damm)\s+\d+\s*[a-z]?$"#,
                         options: [.regularExpression, .caseInsensitive]) == nil
        else { return false }
        return true
    }

    // MARK: - Eingabe

    enum Problem: Error { case empty, symbols, control, long }

    /// Nur Leerzeichen außen fallen weg, sonst bleibt der Name, wie er getippt wurde.
    static func check(_ input: String) -> Result<String, Problem> {
        let name = input.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return .failure(.empty) }
        if name.utf8.count > 256 { return .failure(.long) }
        if !safe(name) { return .failure(.control) }
        return name.contains { $0.isLetter || $0.isNumber } ? .success(name) : .failure(.symbols)
    }

    // MARK: - Text

    static func words(_ value: String) -> [String] { value.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Ohne Steuer- und Richtungszeichen, höchstens 256 Byte.
    private static func safe(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && !value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
                || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
        }
    }

    private static func without(_ value: String, _ pattern: String) -> String {
        value.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Nur zum Zählen und für Wortlisten, nie als Schlüssel: „ä“ wird „ae“, Satzzeichen fallen weg.
    fileprivate static func letters(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue").replacingOccurrences(of: "ß", with: "ss")
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Der Schlüssel aus V2.1. Nur noch, um dort bestätigte Namen wiederzufinden.
    static func keyV21(_ text: String) -> String {
        words(text).map { $0.split { $0 == "?" || $0 == "\u{FFFD}" }.map { letters(String($0)) }.joined(separator: "?") }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Setzt `long` den Text `short` im angefangenen letzten Wort fort (L04)? Kein neues Wort, keine Zahl, keine Rechtsform.
    fileprivate static func continues(_ short: String, _ long: String) -> Bool {
        let a = words(short), b = words(long)
        guard (11...120).contains(letters(short).count), a.count == b.count, let x = a.last.map(letters), let y = b.last.map(letters),
              zip(a, b).dropLast().allSatisfy({ letters($0) == letters($1) }), y.hasPrefix(x), x.count >= 3,
              !["gmb", "ohg"].contains(x) else { return false }
        return (1...16).contains(y.count - x.count) && !y.dropFirst(x.count).contains(where: \.isNumber)
    }
}

/// Der Händlertext der Bank, ohne Adresse und Zahlungszusatz.
struct MerchantFragment: Equatable, Sendable {
    let text: String
    let via: String?

    /// Herkunft und Text (T10). Groß und klein, Leerraum und die Unicode-Form sind gleich, sonst nichts.
    var key: String { "\(via ?? "")|" + MerchantNames.words(text.precomposedStringWithCanonicalMapping.lowercased()).joined(separator: " ") }
    var reusable: Bool { MerchantNames.isSpecific(text) }
}

/// Was für ein Konto gemerkt ist. Regeln entstehen nur durch eine Bestätigung, Hinweise ändern nie eine Anzeige.
struct MerchantMemory: Codable, Equatable, Sendable {
    static let limit = 4096
    private(set) var rules = [String: String]()
    private var hints = [String: String]()
    private var conflicts = Set<String>()
    /// Ausgeblendete Hinweise, je Schlüssel und Vorschlag.
    private var hidden = Set<String>()

    var isEmpty: Bool { self == Self() }
    var isFull: Bool { rules.count >= Self.limit }

    func name(for f: MerchantFragment) -> String? { rules.isEmpty ? nil : rules[f.key] }
    func hint(for f: MerchantFragment) -> String? { hints[f.key] }

    @discardableResult mutating func confirm(_ f: MerchantFragment, name: String) -> Bool {
        guard f.reusable, case .success(let name) = MerchantNames.check(name), rules[f.key] != nil || !isFull else { return false }
        rules[f.key] = name
        return true
    }

    /// Der Hinweis zum Text geht mit, sonst stünde der Name gleich wieder da.
    mutating func forget(key: String) {
        rules[key] = nil
        hints[key] = nil
    }

    mutating func hide(_ f: MerchantFragment) {
        guard let name = hints.removeValue(forKey: f.key) else { return }
        if hidden.count < Self.limit { hidden.insert("\(f.key)\n\(name)") }
    }

    /// Nur für ein Paar aus Vormerkung und Buchung, das der Aufrufer eindeutig zugeordnet hat.
    /// Zwei verschiedene Fortsetzungen heben sich auf, auf Dauer.
    mutating func learn(previous: MerchantFragment, booked: MerchantFragment) {
        let k = previous.key
        guard previous.reusable, previous.via == booked.via, MerchantNames.continues(previous.text, booked.text),
              !conflicts.contains(k), !hidden.contains("\(k)\n\(booked.text)") else { return }
        if let old = hints[k] {
            guard old.lowercased() != booked.text.lowercased() else { return }
            hints[k] = nil
            conflicts.insert(k)
        } else if hints.count + conflicts.count < Self.limit { hints[k] = booked.text }
    }
}
