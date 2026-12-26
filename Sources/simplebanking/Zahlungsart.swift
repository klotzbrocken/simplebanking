import Foundation
import os

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide und `Tests/Kategoriefaelle.json` dazu. Sonst sagen die Apps Verschiedenes über dieselbe Buchung.

/// Was die gemeinsamen Regeln von einer Buchung wissen müssen. Jede App füllt es aus ihrem eigenen Typ.
struct Regelbuchung: Hashable, Sendable {
    /// Negativ geht ab, positiv kommt an.
    var cent: Int
    var datum: Date? = nil
    /// Der bereinigte Händler, so wie die Liste ihn zeigt.
    var name: String? = nil
    /// Nur die andere Seite. Der eigene Name steht auf jeder Buchung und sagt nichts über sie.
    var gegenseite: String? = nil
    var iban: String? = nil
    var zweck: String? = nil
    var buchungstext: String? = nil
    /// Alle Codes der Bank hintereinander: „SWIFT:DDT;GVC:105“ oder „ISO:PMNT/RDDT/ESDD“.
    var code: String? = nil
    var zweckcode: String? = nil
    var glaeubigerID: String? = nil
    var mandat: String? = nil
    var referenz: String? = nil

    var abgang: Bool { cent < 0 }
    /// Wer ein Mandat hat, holt sich das Geld selbst.
    var mitMandat: Bool { glaeubigerID?.isEmpty == false || mandat?.isEmpty == false }
}

/// Was für eine Zahlung es ist. Rückgabefrist, Gebühren, Gehalt und Rückläufer fragen nur hier.
enum Zahlungsart: String, Codable, Sendable {
    case gehalt, leistung, lastschrift, firmenlastschrift, karte, kasse, bargeld, dauerauftrag, ueberweisung
    case kartenabrechnung, ruecklaeufer, erstattung, gebuehr, sparen, andere

    /// Zuerst, was die Bank mit einem Code sagt, zuletzt der Text. Die Muster kosten, und jede Auswertung fragt nach denselben
    /// Buchungen, darum merkt sich die App das Ergebnis.
    init(_ b: Regelbuchung) {
        let bekannt = Self.bekannte.withLock { $0[b] }
        self = bekannt ?? Self.lautBank(b) ?? Self.lautText(b)
        guard bekannt == nil else { return }
        Self.bekannte.withLock { [self] in
            if $0.count > 20_000 { $0.removeAll() }
            $0[b] = self
        }
    }
    private static let bekannte = OSAllocatedUnfairLock(initialState: [Regelbuchung: Zahlungsart]())

    /// Jemand anders holt das Geld, oder es wird mit Karte bezahlt. Zwischen eigenen Konten schiebt man es nicht so.
    var istEinzug: Bool { [.lastschrift, .firmenlastschrift, .karte, .kasse].contains(self) }
    /// Bezahlt, ohne dass die Bank sagt, wofür.
    var istEinkauf: Bool { [.karte, .kasse, .bargeld].contains(self) }

    // MARK: - Codes der Bank

    /// Erst der deutsche Code, dann Zweckcode, ISO und SWIFT. `nil`, wenn die Bank nichts Brauchbares sagt.
    /// Quelle: DFÜ-Abkommen, Anlage 3 (https://www.ebics.de/de/datenformate), Stand 12/2026.
    static func lautBank(_ b: Regelbuchung) -> Zahlungsart? {
        let codes = (b.code ?? "").uppercased().split(separator: ";").map(String.init)
        func nach(_ vorne: String) -> [String] { codes.filter { $0.hasPrefix(vorne) }.map { String($0.dropFirst(vorne.count)) } }
        let art = nach("GVC:").lazy.compactMap { Int($0) }.compactMap { deutsch($0, b.abgang) }.first
            ?? b.zweckcode.flatMap { zweck($0.uppercased(), b.abgang, b.mitMandat) }
            ?? nach("ISO:").lazy.compactMap { iso($0.split(separator: "/").map(String.init), b.abgang) }.first
            ?? nach("SWIFT:").lazy.compactMap { swift($0, b.abgang) }.first
        // Mit einer Überweisung lässt sich auch die Kreditkarte bezahlen.
        return art == .ueberweisung && Muster.kartenabrechnung.trifft(text(b)) ? .kartenabrechnung : art
    }

    private static func deutsch(_ gvc: Int, _ abgang: Bool) -> Zahlungsart? {
        switch gvc {
        case 153, 157, 819: abgang ? nil : .gehalt
        case 156, 163: abgang ? nil : .leistung
        case 181, 184: abgang ? nil : .ruecklaeufer
        case 159, 160, 182: abgang ? nil : .erstattung
        case 5, 105, 171: abgang ? .lastschrift : nil
        case 104: abgang ? .firmenlastschrift : nil
        case 106: abgang ? .karte : .erstattung
        case 107: abgang ? .kasse : nil
        // Eine Lastschrift, die der Nutzer selbst eingezogen hatte und die zurückging.
        case 108, 109: abgang ? .andere : nil
        case 6: abgang ? .kartenabrechnung : nil
        case 83: abgang ? .bargeld : nil
        case 116, 118, 177: abgang ? .ueberweisung : nil
        case 801, 802, 805...812: abgang ? .gebuehr : nil
        case 52, 117, 152: .dauerauftrag
        case 154, 155, 161, 162, 303, 823, 826...829: .sparen
        default: nil
        }
    }

    private static func zweck(_ code: String, _ abgang: Bool, _ mandat: Bool) -> Zahlungsart? {
        switch code {
        case "SALA", "PAYR", "BONU", "PENS": abgang ? nil : .gehalt
        case "GOVT", "SSBE", "BENE", "BECH": abgang ? nil : .leistung
        case "RRTN", "REFU": abgang ? nil : .erstattung
        case "CDCD", "CDCS": abgang ? .bargeld : nil
        case "CGDD": abgang ? .kasse : nil
        case "CDBL": abgang ? .kartenabrechnung : nil
        case "DCRD", "IDCP", "CDDP", "CDCB": abgang ? .karte : .erstattung
        // „Wiederkehrend“ ist auch eine Lastschrift.
        case "RINP": mandat ? nil : .dauerauftrag
        case "CBFF", "CBFR": .sparen
        default: nil
        }
    }

    /// Bereich, Familie, Unterfamilie: „PMNT“, „RDDT“, „ESDD“.
    private static func iso(_ s: [String], _ abgang: Bool) -> Zahlungsart? {
        guard s.count == 3 else { return nil }
        return switch (s[1], s[2]) {
        case (_, "STDO"): .dauerauftrag
        case (_, "SALA"): abgang ? nil : .gehalt
        case (_, "CWDL"): abgang ? .bargeld : nil
        case (_, "RRTN"): abgang ? nil : .erstattung
        case (_, "CHRG"), (_, "COMM"), (_, "FEES"), ("MDOP", "INTR"): abgang ? .gebuehr : nil
        case ("RDDT", "BBDD"): abgang ? .firmenlastschrift : .ruecklaeufer
        case ("RDDT", _): abgang ? .lastschrift : .ruecklaeufer
        case ("CCRD", _), ("MCRD", _): abgang ? .karte : .erstattung
        case ("ICDT", _), ("IRCT", _): abgang ? .ueberweisung : nil
        default: nil
        }
    }

    private static func swift(_ code: String, _ abgang: Bool) -> Zahlungsart? {
        switch code {
        case "STO": .dauerauftrag
        case "DDT": abgang ? .lastschrift : nil
        case "CHG": abgang ? .gebuehr : nil
        case "RTI": abgang ? nil : .ruecklaeufer
        default: nil
        }
    }

    // MARK: - Text

    private static func text(_ b: Regelbuchung) -> String {
        [b.gegenseite, b.buchungstext, b.zweck].map { Regeltext.klein($0 ?? "") }.joined(separator: " ")
    }

    private static func lautText(_ b: Regelbuchung) -> Zahlungsart {
        let info = Regeltext.klein(b.buchungstext ?? ""), zweck = Regeltext.klein(b.zweck ?? "")
        let alles = [Regeltext.klein(b.gegenseite ?? ""), info, zweck].joined(separator: " ")
        guard b.abgang else {
            // „Maaş“ verliert beim Falten sein ş und wäre dann der Nachname Maas.
            if Muster.gehalt.trifft("\(zweck) \(info)") || "\(b.zweck ?? "") \(b.buchungstext ?? "")".lowercased().contains("maaş"),
               !Muster.keinGehalt.trifft("\(zweck) \(info)") { return .gehalt }
            if Muster.ruecklaeufer.trifft(alles) { return .ruecklaeufer }
            // „Gutschrift“ zählt nur im Zweck: Als Buchungstext steht es bei vielen Banken an jedem Eingang.
            return Muster.erstattung.trifft(zweck) ? .erstattung : .andere
        }
        if istGebuehr(b, info: info, zweck: zweck, alles: alles) { return .gebuehr }
        if b.name == nameBargeld || Muster.bargeld.trifft(alles) { return .bargeld }
        if Muster.kartenabrechnung.trifft(alles) { return .kartenabrechnung }
        if Muster.kasse.trifft(info) { return .kasse }
        if b.name == nameKarte || Muster.karte.trifft("\(info) \(zweck)") { return .karte }
        if Muster.firmenlastschrift.trifft(info) { return .firmenlastschrift }
        if b.mitMandat || Muster.lastschrift.trifft(info) { return .lastschrift }
        if Muster.dauerauftrag.trifft(info) { return .dauerauftrag }
        if Muster.ueberweisung.trifft(info) { return .ueberweisung }
        return Muster.sparen.trifft(alles) ? .sparen : .andere
    }

    /// Eine Gebühr zieht die Bank ohne Mandat ein. „Stadtbücherei/Entgelte“ kommt von der Bücherei.
    private static func istGebuehr(_ b: Regelbuchung, info: String, zweck: String, alles: String) -> Bool {
        // Das große Muster kostet allein mehr als alle anderen zusammen, darum erst das Wort.
        guard Muster.gebuehrenwort.trifft(alles) && Muster.gebuehr.trifft(alles) || ["abschluss", "zinsen/entgelte"].contains(info)
            || (b.gegenseite ?? "").trimmingCharacters(in: .whitespaces).isEmpty && Muster.gebuehrOhneNamen.trifft("\(zweck) \(info)") else { return false }
        return b.glaeubigerID?.isEmpty != false && !Muster.keineBankkosten.trifft(alles)
            && !(b.iban != nil && (b.code?.uppercased().contains("/ICDT/") == true || Muster.ueberweisung.trifft(info)))
    }

    /// So nennen beide Apps eine Buchung, hinter der kein Händler zu erkennen ist.
    static let nameBargeld = "Bargeldabhebung", nameKarte = "Kartenzahlung"
}

/// Muster für Texte, die schon durch `Regeltext.klein` gegangen sind.
struct Muster: Sendable {
    private let ausdruck: NSRegularExpression?
    init(_ teile: String...) { ausdruck = try? NSRegularExpression(pattern: teile.joined(separator: "|")) }
    func trifft(_ text: String) -> Bool {
        ausdruck?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Nur was die Bank oder der Arbeitgeber so nennt. „Belohnung“ ist kein Lohn.
    static let gehalt = Muster("gehalt(?!en)|\\blohn|\\bbezu(e)?ge|\\bsala(e)?r\\b", "\\bsalary|\\bpayroll|\\bwages\\b",
                               "\\bnomina|\\bsalario|\\bsueldo|\\bordenado", "\\bmaas(i\\b|\\s+odeme)|\\bucret\\s+odemesi")
    static let keinGehalt = Muster("\\b(lohnsteuer|lohnersatz|lohnpf(a|ae)nd|gehaltspf(a|ae)nd|kurzarbeitergeld)")
    static let ruecklaeufer = Muster("\\bru(e)?cklastschrift", "lastschrift-?(ru(e)?ckgabe|wiedergutschrift)", "returned direct debit")
    static let erstattung = Muster("erstatt|ru(e)?ckbuch|ru(e)?ckzahl|ru(e)?ckgabe|ru(e)?cku(e)?berweis|storno|retour|refund|gutschrift|reversal|chargeback",
                                   "reembols|devoluc|estorno|\\biade")
    static let bargeld = Muster("bargeld(?!-?(entgelt|gebu))|geldautomat|barauszahl|auszahlung (bar\\b|mit kundenentgelt)|cash withdrawal|\\batm\\b|^ga nr")
    static let kartenabrechnung = Muster("kreditkarten-?(abrechnung|umsatz|umsaetze)|kartenabrechnung|abrechnung (ihrer )?(visa|mastercard|kreditkarte)",
                                         "credit card (bill|statement|settlement)")
    static let kasse = Muster("\\belv\\b|\\bcgdd")
    static let karte = Muster("kartenzahlung|kartenverfu(e)?gung|apple pay|google pay|e-com|girocard|debitk|card payment")
    static let firmenlastschrift = Muster("firmenlastschrift|b2b.{0,3}lastschrift|lastschrift.{0,3}b2b")
    static let lastschrift = Muster("lastschrift|einzug|direct debit")
    static let dauerauftrag = Muster("\\bdauerauftr|\\bstanding order|\\bdauerbuchung")
    static let ueberweisung = Muster("(u(e)?berweisung|transfer)(?!s?-?(entgelt|geb))")
    static let sparen = Muster("\\bsparplan|\\bsparrate|\\bsavings plan")
    static let gebuehr = Muster(
        "kontofu(e)?hrung|kontogebu(e)?hr|entgeltabschluss|entgeltabrechnung|rechnungsabschluss",
        "dispo(sitions)?-?(kredit)?-?zins|(u(e)?berziehungs|soll)zins|zinsen fu(e)?r (geduldete|eingera(e)?umte) u(e)?berziehung",
        "(kredit|debit|giro|bank)?karten-?(jahres)?(entgelt|gebu(e)?hr|preis)|jahres(entgelt|gebu(e)?hr|preis) .*karte",
        "((echtzeit)?u(e)?berweisungs|auslandseinsatz|auslands|fremdwa(e)?hrungs|bargeld|abhebungs|abhebe)-?(entgelt|gebu(e)?hr)",
        "account (maintenance )?fee|overdraft (fee|interest)|(debit |credit )?card fee|(atm|foreign transaction|transfer) fee",
        "comision de (mantenimiento|tarjeta|transferencia)|intereses (de|por) descubierto|comissao de (manutencao|gestao)|hesap isletim ucreti")
    /// Eins davon steht in jedem Treffer von `gebuehr`.
    static let gebuehrenwort = Muster("entgelt|gebu|preis|zins|abschluss|kontof|\\bfee|interes|comis|ucret")
    /// Ohne Empfänger bucht die Bank bei sich selbst, dann reichen auch allgemeine Wörter.
    static let gebuehrOhneNamen = Muster("entgelt|kontopreis|grundpreis|buchungsposten|^abrechnung \\d{2}\\.\\d{2}\\.\\d{4} siehe anlage")
    /// Zinsen fürs Haus sind keine Kosten des Kontos, eine Rate ist keine Gebühr, und eine Mahnung schickt jemand anders.
    static let keineBankkosten = Muster("darlehen|ratenkredit|baufinanz|tilgung|kreditrate|\\bloan\\b|mortgage",
                                        "(mahn|storno|bearbeitungs)gebu(e)?hr|versandkosten")
}

enum Regeltext {
    /// Klein, ohne Akzente, ß als ss. Ohne Sprache: Auf Türkisch würde aus „IKEA“ sonst „ıkea“, und keine Regel träfe mehr.
    static func klein(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "ı", with: "i").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
