import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide und `Tests/Kategoriefaelle.json` dazu. Sonst ordnen die Apps dieselbe Buchung verschieden ein.
// Die Stichworte kommen von außen: am Mac `Resources/categories_de.json`, am iPhone `App/kategorien.json`, ebenfalls gleich.

/// Worauf sich eine Kategorie stützt, vom stärksten Beleg zum schwächsten.
enum Kategoriebeleg: String, Codable, Sendable {
    case gewaehlt, gemerkt, bank, erkannt, vermutet, offen
    /// Hier steht ein Fragezeichen daneben, und danach fragt „Zehn Händler“.
    var fraglich: Bool { self == .vermutet || self == .offen }
}

/// Wofür ein Vertrag da ist, feiner als die Kategorie. Nur für „mehrere derselben Art“ und die Regeln zur Kündigung.
enum Vertragsart: String, CaseIterable, Sendable { case strom, telefon, streaming, versicherung, krankenkasse, wohnen, sonstige }

/// Die automatische Einordnung beider Apps.
struct Kategorieregeln: Sendable {
    /// `kategorie`: der Schlüssel aus der Liste, dazu „gehalt“, „einkommen“, „umbuchung“ und „sonstiges“.
    struct Ergebnis: Equatable, Sendable { let kategorie: String; let beleg: Kategoriebeleg }

    private struct Datei: Decodable {
        struct Eintrag: Decodable { let keywords: Worte }
        struct Worte: Decodable { let generic, merchants: [String]? }
        let categories: [String: Eintrag]
        /// Sagt nur, dass bezahlt wurde, nicht wofür.
        let nur_bezahlt: [String]?
        /// Teile der Stichworte, je `Vertragsart`.
        let vertragsarten: [String: Worte]?
    }

    /// Die Reihenfolge ist der Vorrang. Eine Versandapotheke schreibt „Bestellung 4711“ in den Zweck
    /// und wäre sonst ein Einkauf, darum steht Gesundheit vor Shopping.
    private static let vorrang = ["versicherungen", "wohnen_kredit", "mobilitaet", "abos_digital", "gesundheit",
                                  "gastronomie", "freizeit", "shopping", "essen_alltag"]
    /// Woher Geld zurückkommen kann, ohne dass es Einkommen ist.
    private static let erstattbar: Set = ["shopping", "essen_alltag", "abos_digital", "gastronomie", "freizeit", "mobilitaet"]

    private let regeln, arten: [Regel], nurBezahlt: Regel

    /// Ohne Stichworte: Gehalt, Umbuchung und Kartenzahlung gelten auch so.
    init() { (regeln, arten, nurBezahlt) = ([], [], Regel("", staemme: nil, marken: nil)) }

    init?(_ daten: Data) {
        guard let datei = try? JSONDecoder().decode(Datei.self, from: daten) else { return nil }
        regeln = Self.vorrang.compactMap { k in datei.categories[k].map { Regel(k, staemme: $0.keywords.generic, marken: $0.keywords.merchants) } }
        // Streaming vor Telefon: „Magenta TV“ kommt von der Telekom.
        arten = ["krankenkasse", "strom", "streaming", "telefon"].compactMap { a in
            datei.vertragsarten?[a].map { Regel(a, staemme: $0.generic, marken: $0.merchants) }
        }
        nurBezahlt = Regel("", staemme: datei.nur_bezahlt, marken: nil)
    }

    /// `eigen`: Die andere Seite ist der Nutzer selbst.
    func einordnen(_ b: Regelbuchung, eigen: Bool) -> Ergebnis {
        let art = Zahlungsart(b)
        // Ein Einzug ist nie ein Übertrag: Beim Darlehen steht der Kontoinhaber als Gläubiger in der Buchung.
        if eigen, !art.istEinzug { return Ergebnis(kategorie: "umbuchung", beleg: .erkannt) }
        let text = Text(b)
        guard b.abgang else {
            if art == .gehalt { return Ergebnis(kategorie: "gehalt", beleg: Zahlungsart.lautBank(b) == .gehalt ? .bank : .erkannt) }
            // Geld zurück von einem Händler bekommt dessen Kategorie. Nur über Marken, nicht über Wortstämme.
            let zurueck = regeln.first { Self.erstattbar.contains($0.kategorie) && $0.trifftMarke(text) }?.kategorie
            return Ergebnis(kategorie: zurueck ?? "einkommen", beleg: .erkannt)
        }
        if let k = regeln.first(where: { $0.trifft(text) })?.kategorie { return Ergebnis(kategorie: k, beleg: .erkannt) }
        if art.istEinkauf || nurBezahlt.trifft(text) { return Ergebnis(kategorie: "essen_alltag", beleg: .vermutet) }
        return Ergebnis(kategorie: "sonstiges", beleg: art == .gebuehr ? .bank : .offen)
    }

    func vertragsart(_ b: Regelbuchung) -> Vertragsart {
        let text = Text(b), k = regeln.first { $0.trifft(text) }?.kategorie
        guard let k, ["versicherungen", "wohnen_kredit", "abos_digital"].contains(k) else { return .sonstige }
        return arten.first { $0.trifft(text) }.flatMap { Vertragsart(rawValue: $0.kategorie) }
            ?? (k == "versicherungen" ? .versicherung : k == "wohnen_kredit" ? .wohnen : .sonstige)
    }

    // MARK: - Stichworte

    private struct Text {
        let ganz: String, worte: Set<String>
        init(_ b: Regelbuchung) {
            ganz = Regeltext.klein([b.gegenseite, b.zweck, b.buchungstext, b.name].compactMap(\.self).joined(separator: " "))
            worte = Set(ganz.split { !$0.isLetter }.map(String.init))
        }
    }

    /// Nachgeschlagen statt gesucht, sonst kosten 1.000 Stichworte je Buchung Millisekunden.
    private struct Regel: Sendable {
        struct Mehrteilig: Sendable { let wort, erstes: String; let ganz: Bool }
        let kategorie: String
        /// Marken gelten nur als ganzes Wort. Kurze Stämme auch, es sind Abkürzungen: „gas“ darf nicht in „Gaststätte“ treffen.
        private let marken, kurz: Set<String>
        /// Wortstämme gelten am Wortanfang: „versicherung“ trifft „Versicherungsbeitrag“.
        private let staemme: Set<String>, laengen: ClosedRange<Int>
        /// Mit Leerzeichen, Punkt oder Ziffer („e.on“, „h&m“, „dm drogerie“).
        private let mehrteiligeMarken, mehrteiligeStaemme: [Mehrteilig]

        init(_ kategorie: String, staemme: [String]?, marken: [String]?) {
            func rein(_ w: [String]?) -> Set<String> { Set((w ?? []).map(Regeltext.klein).filter { !$0.isEmpty }) }
            func einfach(_ s: String) -> Bool { s.allSatisfy(\.isLetter) }
            func mehrteilig(_ w: Set<String>, ganz: (String) -> Bool) -> [Mehrteilig] {
                w.filter { !einfach($0) }.map { Mehrteilig(wort: $0, erstes: String($0.prefix { $0.isLetter }), ganz: ganz($0)) }
            }
            let (s, m) = (rein(staemme), rein(marken))
            self.kategorie = kategorie
            self.marken = m.filter(einfach)
            kurz = s.filter { einfach($0) && $0.count <= 4 }
            self.staemme = s.filter { einfach($0) && $0.count > 4 }
            laengen = 5...max(5, self.staemme.map(\.count).max() ?? 5)
            mehrteiligeMarken = mehrteilig(m) { _ in true }
            mehrteiligeStaemme = mehrteilig(s) { $0.count <= 4 }
        }

        func trifft(_ t: Text) -> Bool {
            trifftMarke(t) || !kurz.isDisjoint(with: t.worte) || enthaelt(mehrteiligeStaemme, t)
                || t.worte.contains { w in w.count >= laengen.lowerBound && laengen.contains { staemme.contains(String(w.prefix($0))) } }
        }

        func trifftMarke(_ t: Text) -> Bool { !marken.isDisjoint(with: t.worte) || enthaelt(mehrteiligeMarken, t) }

        private func enthaelt(_ worte: [Mehrteilig], _ t: Text) -> Bool {
            worte.contains { ($0.erstes.isEmpty || t.worte.contains($0.erstes)) && Self.enthaelt(t.ganz, $0.wort, ganz: $0.ganz) }
        }

        /// Eine Wortgrenze zählt nur dort, wo das Stichwort selbst mit einem Buchstaben beginnt oder endet („rtl+“).
        private static func enthaelt(_ text: String, _ wort: String, ganz: Bool) -> Bool {
            var ab = text.startIndex
            while let r = text.range(of: wort, range: ab..<text.endIndex) {
                let vorn = wort.first?.isLetter != true || r.lowerBound == text.startIndex || !text[text.index(before: r.lowerBound)].isLetter
                let hinten = !ganz || wort.last?.isLetter != true || r.upperBound == text.endIndex || !text[r.upperBound].isLetter
                if vorn && hinten { return true }
                ab = text.index(after: r.lowerBound)
            }
            return false
        }
    }
}
