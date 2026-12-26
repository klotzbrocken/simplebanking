import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide. Gemerkte Kategorien hängen an diesen Schlüsseln: Ein anderes Format vergisst sie.

/// Woran die Apps einen Händler wiedererkennen. Ausgabe und Eingang sind getrennt: Was du jemandem zahlst, ist etwas anderes, als
/// was von dort kommt. Gemerkt wird unter allen Schlüsseln, gesucht der Reihe nach (`gemerkt`).
struct Haendlerschluessel: Equatable, Sendable {
    /// Dieser Händler, am liebsten beim selben Empfänger: So bleiben zwei Verträge unter einem Namen zwei. Zuletzt nur der Name.
    /// Leer, wenn bloß feststeht, dass bezahlt wurde.
    let genau: [String]
    /// Derselbe Empfänger unter anderem Namen. Zählt nur, wo die Automatik nichts weiß: Unter einer IBAN laufen auch verschiedene
    /// Dienste, etwa ein Marktplatz und sein Abo.
    let verwandt: [String]

    var name: String? { genau.last }
    static let bargeld = "-" + Zahlungsart.nameBargeld.lowercased()
    var alle: [String] { genau + verwandt }

    init(_ b: Regelbuchung) {
        let richtung = b.abgang ? "-" : "+", art = Zahlungsart(b)
        // Am Geldautomaten steht irgendeine Bank. Dort zählt jede Abhebung gleich.
        let name = (art == .bargeld ? Zahlungsart.nameBargeld : b.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty, !Self.namenlos.contains(name), !Self.istDienst(name) else {
            (genau, verwandt) = ([], [])
            return
        }
        let iban = (b.iban ?? "").filter { !$0.isWhitespace }.uppercased()
        let empfaenger = [Self.glaeubiger(b.glaeubigerID).map { "\(richtung)id:\($0)" }, iban.count < 15 ? nil : "\(richtung)iban:\(iban)"].compactMap(\.self)
        // Hinter PayPal und Co. und an der Kasse gehören Gläubiger-ID und IBAN dem Abwickler, für jeden Händler dieselben.
        let fremd = empfaenger.isEmpty || Self.istDienst(b.gegenseite ?? "") || art.istEinkauf
        verwandt = fremd ? [] : empfaenger
        // Der Name allein im Format der iPhone-App bis 0.1, damit ihre gemerkten Kategorien weiter gelten.
        genau = verwandt.map { "\($0)|\(name)" } + [richtung + name]
    }

    /// Die Stellen 5 bis 7 vergibt der Gläubiger selbst, etwa je Filiale. Er bleibt derselbe (EPC262-08).
    static func glaeubiger(_ id: String?) -> String? {
        let s = (id ?? "").filter { !$0.isWhitespace }.uppercased()
        return s.count >= 8 ? String(s.prefix(4) + s.dropFirst(7)) : nil
    }

    /// So nennen die Apps eine Zahlung, deren Händler die Bank nicht verrät.
    private static let namenlos = Set([Zahlungsart.nameKarte, Zahlungsart.nameKarte + " (Intermediaer)"].map { $0.lowercased() })
    private static func istDienst(_ name: String) -> Bool { dienste.trifft(Regeltext.klein(name)) }
    private static let dienste = Muster("^(paypal|klarna|adyen|stripe|mollie|sumup)\\b")
}

extension Dictionary where Key == String {
    /// Was zu diesem Händler gemerkt ist. `sicher`: Die Automatik erkennt ihn selbst.
    func gemerkt(_ s: Haendlerschluessel, sicher: Bool) -> Value? {
        (sicher ? s.genau : s.alle).lazy.compactMap { self[$0] }.first
    }

    /// `nil` vergisst ihn.
    mutating func merke(_ wert: Value?, _ s: Haendlerschluessel) {
        for k in s.alle { self[k] = wert }
    }

    /// Vergisst ihn anhand seines Namens (`Haendlerschluessel.name`), samt der Empfänger, die dazu gemerkt sind.
    mutating func vergiss(_ name: String) {
        for k in keys where k.first == name.first && k.hasSuffix("|" + name.dropFirst()) {
            self[String(k.dropLast(name.count))] = nil
            self[k] = nil
        }
        self[name] = nil
    }
}
