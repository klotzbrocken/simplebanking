import AppKit
import Foundation
import PDFKit
import Vision

// Rechnungserkennung nach Lastenheft simplesend 1.4 (5.3 bis 5.6), übernommen aus der iPhone-App
// (Repo simplebanking-mobile: App/Rechnung.swift, App/Vorlage.swift, `Iban` aus App/Ueberweisung.swift).
// Ein eigener Namensraum, damit die Namen der iPhone-App unverändert bleiben können. Wer hier etwas ändert,
// ändert es auch dort, sonst lesen beide Apps dieselbe Rechnung verschieden.
enum Rechnungserkennung {
    // Was aus einer Vorlage eine Überweisung macht. Rechnet nur mit Text, das Lesen steht in `Vorlage.swift`.
    // Im Zweifel bleibt ein Feld leer: Ein falscher Vorschlag ist schlimmer als keiner.

    /// Eine Seite der Vorlage, so wie sie gelesen wurde.
    struct Seite: Equatable, Sendable {
        /// Was auf einer Höhe steht, von links nach rechts. `kasten` in Anteilen der Seite, von oben links.
        struct Zeile: Equatable, Sendable { var teile: [String]; var kasten: CGRect? = nil }
        struct Code: Equatable, Sendable { var text: String; var kasten: CGRect? = nil }
        var zeilen: [Zeile] = [], codes: [Code] = []

        init(zeilen: [Zeile] = [], codes: [Code] = []) { (self.zeilen, self.codes) = (zeilen, codes) }

        /// Aus kopiertem Text.
        init(text: String) {
            zeilen = text.split(whereSeparator: \.isNewline).map { z in
                Zeile(teile: z.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }
            .filter { !$0.teile.isEmpty }
        }
    }

    // MARK: - GiroCode

    /// Der QR-Code für SEPA-Überweisungen nach EPC069-12. Was nicht genau passt, wird verworfen und nie zurechtgebogen.
    struct GiroCode: Equatable {
        let name: String, iban: String
        var bic: String?, cent: Int?, zweck: String?, referenz: String?

        init?(_ nutzlast: String) {
            guard nutzlast.utf8.count <= 331 else { return nil }
            var z = nutzlast.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            while z.count > 12, z.last == "" { z.removeLast() }
            guard 7...12 ~= z.count else { return nil }
            z += Array(repeating: "", count: 12 - z.count)
            guard z[0] == "BCD", ["001", "002"].contains(z[1]), let satz = Int(z[2]), 1...8 ~= satz, z[3] == "SCT",
                  1...70 ~= z[5].count, Iban.gueltig(z[6]) else { return nil }
            (name, iban) = (z[5], Iban.normal(z[6]))
            if z[4].isEmpty {
                if z[1] == "001" || Iban.brauchtBic(iban) { return nil }
            } else {
                guard z[4].wholeMatch(of: /[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?/) != nil else { return nil }
                bic = z[4]
            }
            if !z[7].isEmpty {
                guard let m = z[7].wholeMatch(of: /EUR([0-9]{1,9})(?:\.([0-9]{1,2}))?/), let ganz = Int(m.1) else { return nil }
                let c = ganz * 100 + (Int((m.2 ?? "").padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0)
                guard c > 0 else { return nil }
                cent = c
            }
            if !z[9].isEmpty {
                guard z[10].isEmpty, z[9].count <= 35 else { return nil }
                let r = Iban.normal(z[9])
                if r.hasPrefix("RF") { guard r.wholeMatch(of: /RF[0-9]{2}[A-Z0-9]{1,21}/) != nil, Iban.pruefzifferStimmt(r) else { return nil } }
                referenz = z[9]
            }
            guard z[10].count <= 140 else { return nil }
            zweck = z[10].isEmpty ? nil : z[10]
            // Zweckcode (8) und Hinweis an den Zahler (11) sind nicht für die Überweisung.
        }
    }

    // MARK: - Vorschlag

    /// Ein gelesener Wert und wo er steht.
    struct Angabe: Equatable, Sendable {
        enum Quelle: Sendable { case code, text }
        var wert: String
        var quelle: Quelle
        var seite = 0
        var kasten: CGRect?
        /// Geschlossen, nicht beschriftet.
        var unsicher = false
    }

    /// Was zusammen eine Überweisung ergibt. Was fehlt, ist `nil`.
    struct Vorschlag: Equatable, Sendable {
        var name: Angabe?, iban: Angabe?, betrag: Angabe?, zweck: Angabe?
        var referenz: String?, bic: String?
        /// Die Rechnung will womöglich gar keine Überweisung. Dann gibt es keinen Betrag.
        var status: Zahlstatus?

        var angaben: [Angabe] { [betrag, name, iban, zweck].compactMap { $0 } }
    }

    /// Was die Vorlage über die Zahlung sagt (Lastenheft 5.4). Er beschreibt nur den Beleg, nicht, ob Geld angekommen ist.
    struct Zahlstatus: Equatable, Sendable {
        enum Art: Sendable { case einzug, bezahlt, nullrest, gutschrift, unklar, rueckfrage }
        var art: Art
        /// Wo es steht, für „Vorlage ansehen“.
        var stellen: [Angabe] = []

        var titel: String {
            switch art {
            case .einzug: String(localized: "Wird per Lastschrift eingezogen.")
            case .bezahlt: String(localized: "Laut Beleg bereits bezahlt.")
            case .nullrest: String(localized: "Kein Betrag mehr offen.")
            case .gutschrift: String(localized: "Keine Zahlung aus dieser Vorlage.")
            case .unklar, .rueckfrage: String(localized: "Bitte Zahlungsstatus prüfen")
            }
        }

        var text: String {
            switch art {
            case .einzug: String(localized: "Laut Rechnung zieht der Empfänger den Betrag selbst ein. Prüfe, ob du überhaupt überweisen musst.")
            case .bezahlt: String(localized: "Laut Rechnung ist sie schon beglichen. Prüfe deine Umsätze, bevor du noch einmal zahlst.")
            case .nullrest: String(localized: "Laut Rechnung ist nichts mehr offen.")
            case .gutschrift: String(localized: "Das ist eine Gutschrift oder ein Storno. Daraus folgt keine Überweisung.")
            case .unklar: String(localized: "Aus der Rechnung geht nicht sicher hervor, ob noch etwas offen ist. Sieh dir die markierten Stellen an.")
            case .rueckfrage: String(localized: "Laut Rechnung ist die Lastschrift fehlgeschlagen. Du sollst jetzt überweisen. Prüfe deine Umsätze. Ist der Betrag noch offen?")
            }
        }

        /// Eindeutig nichts zu zahlen. Nur dann darf der Empfänger allein übernommen werden.
        var eindeutig: Bool { [.einzug, .bezahlt, .nullrest, .gutschrift].contains(art) }
    }

    // MARK: - Auswertung

    struct Rechnung: Equatable, Sendable {
        enum Frage: Equatable, Sendable { case auftraege, konten, widerspruch }

        private(set) var vorschlaege: [Vorschlag] = []
        /// Warum die Wahl beim Nutzer liegt.
        private(set) var frage: Frage?
        /// Code und Rechnung nennen verschiedene Konten. Dann gibt es keinen Vorschlag.
        private(set) var abweichend: [Angabe] = []
        private(set) var hinweise: [String] = []
        /// Was die ganze Vorlage über die Zahlung sagt. Je Auftrag steht er im Vorschlag.
        private(set) var status: Zahlstatus?

        /// `geklaert`: Der Nutzer hat nach einer abgelehnten Lastschrift bestätigt, dass der Betrag noch offen ist (S31).
        init(_ seiten: [Seite], geklaert: Bool = false) {
            var codes: [(code: GiroCode, seite: Int, kasten: CGRect?)] = [], kaputt = false
            for (s, seite) in seiten.enumerated() {
                for c in seite.codes {
                    if let g = GiroCode(c.text) {
                        if !codes.contains(where: { $0.code == g }) { codes.append((g, s, c.kasten)) }
                    } else if c.text.hasPrefix("BCD") { kaputt = true }
                }
            }
            if kaputt { hinweise.append(String(localized: "Der Zahlungscode auf der Vorlage ist beschädigt oder ungültig. Er wurde nicht verwendet.")) }

            let text = Rechnungstext(seiten, geklaert: geklaert), gedruckt = text.ibans
            status = text.status
            var eigenerStatus = false
            let ausCode = codes.map { c in
                func a(_ w: String) -> Angabe { Angabe(wert: w, quelle: .code, seite: c.seite, kasten: c.kasten) }
                return Vorschlag(name: a(c.code.name), iban: a(c.code.iban), betrag: c.code.cent.map { a(Betragseingabe.text($0)) },
                                 zweck: c.code.zweck.map(a), referenz: c.code.referenz, bic: Iban.brauchtBic(c.code.iban) ? c.code.bic : nil)
            }
            let codeIbans = ausCode.compactMap(\.iban)
            if !codeIbans.isEmpty, !gedruckt.isEmpty, !gedruckt.contains(where: { g in codeIbans.contains { $0.wert == g.wert } }) {
                abweichend = codeIbans + gedruckt
                return
            }

            if ausCode.count > 1 {
                (vorschlaege, frage) = (ausCode, .auftraege)
            } else if let code = ausCode.first {
                vorschlaege = [code]
                // Nur dieselbe IBAN belegt, dass Text und Code zusammengehören.
                if gedruckt.contains(where: { $0.wert == code.iban?.wert }) {
                    var ergaenzt = code, gegen = code, streit = false
                    func gleiche(_ a: Angabe?, _ b: Angabe?, _ feld: WritableKeyPath<Vorschlag, Angabe?>, _ gleich: (String, String) -> Bool) {
                        guard let b else { return }
                        if let a { if !b.unsicher, !gleich(a.wert, b.wert) { gegen[keyPath: feld] = b; streit = true } }
                        else { ergaenzt[keyPath: feld] = b; gegen[keyPath: feld] = b }
                    }
                    gleiche(code.name, text.name, \.name, Self.aehnlich)
                    gleiche(code.betrag, text.betrag, \.betrag, ==)
                    if code.referenz == nil { gleiche(code.zweck, text.zweck, \.zweck) { text.zweckBeschriftet ? Self.aehnlich($0, $1) : true } }
                    vorschlaege = streit ? [ergaenzt, gegen] : [ergaenzt]
                    if streit { frage = .widerspruch }
                }
            } else {
                // Steht auf jeder Seite ein anderes Konto, sind es verschiedene Rechnungen.
                let jeSeite = seiten.indices.map { Rechnungstext(seiten, nur: $0, geklaert: geklaert) }.filter { !$0.ibans.isEmpty }
                if jeSeite.count > 1, jeSeite.allSatisfy({ $0.ibans.count == 1 }), Set(jeSeite.map { $0.ibans[0].wert }).count == jeSeite.count {
                    // Eine Bezahlbestätigung gilt nur für ihren eigenen Auftrag.
                    (vorschlaege, frage, eigenerStatus) = (jeSeite.map { $0.vorschlag($0.ibans[0]) }, .auftraege, true)
                } else if gedruckt.count > 1 {
                    (vorschlaege, frage) = (gedruckt.map { text.vorschlag($0) }, .konten)
                } else if !gedruckt.isEmpty || text.betrag != nil || text.name != nil {
                    vorschlaege = [text.vorschlag(gedruckt.first)]
                }
            }
            // Der Status schlägt jede sichtbare Summe, auch die im Code.
            for i in vorschlaege.indices {
                if !eigenerStatus { vorschlaege[i].status = text.status }
                if vorschlaege[i].status != nil { vorschlaege[i].betrag = nil }
            }
            // Ohne Betrag kann der Streit schon vorbei sein.
            if frage == .widerspruch, vorschlaege.count == 2, vorschlaege[0] == vorschlaege[1] { vorschlaege.removeLast(); frage = nil }
        }

        /// Groß und klein, Satzzeichen und Rechtsform machen noch keinen anderen Empfänger.
        private static func aehnlich(_ a: String, _ b: String) -> Bool {
            func kern(_ t: String) -> String {
                t.replacing(Rechnungstext.rechtsform, with: "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Zeitraum.sprache)
                    .filter { $0.isLetter || $0.isNumber }
            }
            let (x, y) = (kern(a), kern(b))
            return x.contains(y) || y.contains(x)
        }
    }

    // MARK: - Rechnungstext

    /// Sucht nach beschrifteten Werten. Geraten wird nur der Name, und das steht dann dabei.
    struct Rechnungstext {
        private(set) var ibans: [Angabe] = []
        private(set) var name: Angabe?, betrag: Angabe?, zweck: Angabe?
        /// Es steht „Verwendungszweck“ davor, nicht nur eine Rechnungsnummer da.
        private(set) var zweckBeschriftet = false
        /// Die Rechnung will womöglich gar keine Überweisung.
        private(set) var status: Zahlstatus?

        nonisolated(unsafe) static let rechtsform = /\b(?:g?GmbH|mbH|AG|UG|KG|OHG|GbR|SE|eG|Ltd\.?)(?![\p{L}\p{N}])|\be\.\s?[KV]\./
        private typealias Ort = (seite: Int, zeile: Int)
        private let zeilen: [(seite: Int, zeile: Seite.Zeile)]
        /// Zeilen mit einer IBAN.
        private var kontozeilen: [Int] = []
        private let geklaert: Bool

        init(_ seiten: [Seite], nur: Int? = nil, geklaert: Bool = false) {
            self.geklaert = geklaert
            zeilen = seiten.enumerated().filter { nur == nil || nur == $0.offset }.flatMap { s in
                // Bindestriche gibt es in vielen Schreibweisen.
                s.element.zeilen.map { z in (s.offset, Seite.Zeile(teile: z.teile.map { $0.replacing(/[‐‑‒–\u{2014}]/, with: "-") }, kasten: z.kasten)) }
            }
            for i in zeilen.indices {
                let gefunden = Iban.finde(in: zeilen[i].zeile.teile.joined(separator: " "))
                if !gefunden.isEmpty { kontozeilen.append(i) }
                for x in gefunden where !ibans.contains(where: { $0.wert == x }) { ibans.append(angabe(x, i)) }
            }
            leseBetrag()
            leseZweck()
            leseName()
        }

        func vorschlag(_ iban: Angabe?) -> Vorschlag { Vorschlag(name: name, iban: iban, betrag: betrag, zweck: zweck, status: status) }

        private func angabe(_ wert: String, _ i: Int, unsicher: Bool = false) -> Angabe {
            Angabe(wert: wert, quelle: .text, seite: zeilen[i].seite, kasten: zeilen[i].zeile.kasten, unsicher: unsicher)
        }

        /// Nur wenn überall dasselbe steht.
        private static func einzig(_ a: [Angabe]) -> Angabe? { Set(a.map(\.wert)).count == 1 ? a[0] : nil }

        // MARK: Betrag

        /// Geldbeträge in Cent. Mit Nachkommastellen oder mit Währung, sonst ist es eine Nummer.
        static func geld(_ text: String) -> [Int] {
            guard text.firstMatch(of: /USD|CHF|GBP|\$|£/) == nil else { return [] }
            return text.matches(of: /(?:(EUR|€)\s?)?(\d{1,3}(?:[.\u{a0} ]\d{3})+|\d{1,3}(?:,\d{3})+|\d+)(?:[.,](\d{2}))?(?![\d%]|[.,]\d|\.\S|\s%)(?:\s?(EUR|€))?/).compactMap { m in
                // Kein Teil einer längeren Nummer, kein Datum, kein Minusbetrag.
                let davor = text[..<m.range.lowerBound].trimmingCharacters(in: .whitespaces).last
                if davor == "-" || davor == "−" || text[..<m.range.lowerBound].last.map({ $0.isNumber || ".,/".contains($0) }) == true { return nil }
                guard m.3 != nil || m.1 != nil || m.4 != nil else { return nil }
                let ganz = m.2.filter(\.isNumber)
                guard ganz.count <= 9 else { return nil }
                return (Int(ganz) ?? 0) * 100 + (m.3.flatMap { Int($0) } ?? 0)
            }
        }

        private struct Treffer { var cent: Int?, zeile: Int, block = false, gesamt = false }

        private mutating func leseBetrag() {
            // Rang 1 ist die endgültige Forderung, Rang 2 die Rechnungssumme, Rang 3 nur die Bruttozeile eines Summenblocks.
            let raenge: [Regex<Substring>] = [
                /noch zu zahlen|noch offen|\boffen\b|offener? |restbetrag|restzahlung|restsumme|verbleib|zu zahlen|zahlbetrag|zahlungsbetrag|zu überweisen|überweisen sie|überweisungsbetrag|fälliger betrag/,
                /rechnungsbetrag|gesamtbetrag|endbetrag|gesamtsumme|rechnungssumme|bruttobetrag/,
                /\bgesamt\b|\bsumme\b|\bbetrag\b|\btotal\b/,
            ]
            let nie = /netto|skonto|anzahlung|abschlag|abzüglich|zwischensumme|teilsumme|rabatt|teilzahlung|gezahlt|bezahlt|geleistet|guthaben|fällig am|^(?:zzgl\.?|davon|inkl\.?)?\s*(?:mwst|ust|umsatzsteuer|mehrwertsteuer|steuer)/
            let steuer = /netto|mwst|\bust\b|umsatzsteuer|mehrwertsteuer|steuer/
            var funde = [[Treffer]](repeating: [], count: raenge.count)
            var teilzahlung = false
            for i in zeilen.indices {
                let teile = zeilen[i].zeile.teile
                for (j, teil) in teile.enumerated() {
                    let klein = teil.lowercased()
                    // „Bereits gezahlt 60,00 €“ ist eine Anzahlung, „Falls Sie bereits bezahlt haben“ nicht.
                    if klein.firstMatch(of: /anzahlung|abschlagszahlung|teilzahlung|vorforderung|verrechn/) != nil
                        || klein.firstMatch(of: /bereits (?:ge|be)zahlt/) != nil && !Self.geld(teil).isEmpty { teilzahlung = true }
                    guard klein.firstMatch(of: nie) == nil, let r = raenge.firstIndex(where: { klein.firstMatch(of: $0) != nil }),
                          let marke = klein.firstMatch(of: raenge[r]) else { continue }
                    var g = Self.geld(String(teil.dropFirst(klein.distance(from: klein.startIndex, to: marke.range.upperBound))))
                    // Der Wert steht oft in der Spalte daneben, sonst darunter.
                    if g.isEmpty { g = teile[(j + 1)...].prefix { !Self.geld($0).isEmpty }.flatMap(Self.geld) }
                    if g.isEmpty, i + 1 < zeilen.count, zeilen[i + 1].seite == zeilen[i].seite {
                        let unten = zeilen[i + 1].zeile.teile
                        if unten.count == teile.count, unten[j].firstMatch(of: /\p{L}{4}/) == nil { g = Self.geld(unten[j]) }
                    }
                    if g.isEmpty, let e = ganzeEuro(i, j) { g = [e] }
                    guard !g.isEmpty else { continue }
                    let block = r == 2 && (max(0, i - 7)..<i).contains { k in
                        zeilen[k].seite == zeilen[i].seite && zeilen[k].zeile.teile.joined(separator: " ").lowercased().firstMatch(of: steuer) != nil
                    }
                    funde[r].append(Treffer(cent: Set(g).count == 1 ? g[0] : nil, zeile: i, block: block, gesamt: marke.output == "gesamt"))
                }
            }
            // „Gesamt“ zählt nur am Ende eines Summenblocks, sonst ist es oft ein Spaltentitel oder eine Teilsumme.
            funde[2] = funde[2].contains(where: \.block) ? funde[2].filter(\.block) : funde[2].filter { !$0.gesamt }
            // Nennt der beste Rang zwei Beträge, entscheidet der Nutzer.
            func waehle(_ reihe: [Int]) -> (Angabe, Int)? {
                guard let r = reihe.first(where: { !funde[$0].isEmpty }), Set(funde[r].map(\.cent)).count == 1, let c = funde[r][0].cent, c > 0 else { return nil }
                return (angabe(Betragseingabe.text(c), funde[r][0].zeile), c)
            }
            // Nach Anzahlung oder Vorforderung ist die Gesamtsumme zu viel. Dann zählt nur die ausgewiesene Forderung.
            let kandidat = waehle(teilzahlung ? [0] : [0, 1, 2])
            let nullrest = funde[0].isEmpty || !funde[0].allSatisfy({ $0.cent == 0 }) ? nil : funde[0][0].zeile
            status = leseStatus(betrag: kandidat?.1, offen: funde[0].contains { ($0.cent ?? 0) > 0 }, nullrest: nullrest)
            if status?.art == .rueckfrage, geklaert {
                // Nach der Klärung nur ein ausdrücklich verlangter aktueller Betrag, nie die alte Einzugssumme.
                status = nil
                betrag = waehle([0])?.0
            } else if status == nil { betrag = kandidat?.0 }
        }

        /// Eine ganze Zahl ist nur ein Eurobetrag, wenn die Währung in derselben Zeile oder darüber in der Spalte steht.
        private func ganzeEuro(_ i: Int, _ j: Int) -> Int? {
            let teile = zeilen[i].zeile.teile
            guard j + 1 < teile.count, let m = teile[j + 1].wholeMatch(of: /\d{1,9}/), let wert = Int(m.output) else { return nil }
            if teile[(j + 2)...].contains(where: { $0.lowercased().wholeMatch(of: /eur|euro|€/) != nil }) { return wert * 100 }
            // shortcut: Spalten werden über ihre Reihenfolge verbunden, nicht über die Lage auf der Seite. Lage vergleichen, sobald Zellen einzeln einen Kasten haben.
            for k in stride(from: i - 1, through: max(0, i - 15), by: -1) where zeilen[k].seite == zeilen[i].seite && zeilen[k].zeile.teile.count == teile.count {
                let kopf = zeilen[k].zeile.teile[j + 1].lowercased()
                guard Self.geld(kopf).isEmpty, kopf.firstMatch(of: /\p{L}{3}|€|\$|£/) != nil else { continue }
                // Die erste Überschrift der Spalte entscheidet. Eine fremde Währung oder Menge ist nie ein Eurobetrag.
                return kopf.firstMatch(of: /\b(?:eur|euro)\b|€/) != nil && kopf.firstMatch(of: /usd|chf|gbp|\$|£/) == nil ? wert * 100 : nil
            }
            return nil
        }

        private func leseStatus(betrag: Int?, offen: Bool, nullrest: Int?) -> Zahlstatus? {
            // Alle Zeilen als ein Text, damit Sätze über Zeilenumbrüche hinweg zählen.
            var alles = "", anfang: [Int] = []
            for z in zeilen { anfang.append(alles.count); alles += z.zeile.teile.joined(separator: " ").lowercased() + " " }
            func zeile(_ i: String.Index) -> Int { let o = alles.distance(from: alles.startIndex, to: i); return anfang.lastIndex { $0 <= o } ?? 0 }
            func stellen(_ orte: String.Index...) -> [Angabe] {
                orte.map(zeile).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }.map { angabe(zeilen[$0].zeile.teile.joined(separator: " "), $0) }
            }
            /// Ein Bedingungswort im selben Satz davor.
            func bedingt(_ i: String.Index, _ woerter: Regex<Substring> = /falls|wenn|sollte|sofern|sobald/) -> Bool {
                var vor = alles[..<i].suffix(65)
                if let satz = vor.ranges(of: /[!?;]|\.\s(?!\d)/).last { vor = vor[satz.upperBound...] }
                return vor.firstMatch(of: woerter) != nil
            }

            // S31: Nach einer abgelehnten Lastschrift muss der Nutzer erst klären, ob noch etwas offen ist.
            var abgelehnt: String.Index?
            for m in alles.matches(of: /rücklastschrift|(?:lastschrift|einzug|abbuchung)[^.!?]{0,60}?(?:abgelehnt|fehlgeschlagen|zurückgegeben|zurückgebucht|nicht eingelöst|nicht ausgeführt|nicht möglich|gescheitert)/)
            where !bedingt(m.range.lowerBound) {
                if let u = alles[m.range.upperBound...].prefix(120).firstMatch(of: /überweis/) {
                    return Zahlstatus(art: .rueckfrage, stellen: stellen(m.range.lowerBound, u.range.lowerBound))
                }
                abgelehnt = abgelehnt ?? m.range.lowerBound
            }
            if let abgelehnt { return Zahlstatus(art: .unklar, stellen: stellen(abgelehnt)) }

            // Ein Angebot wie „Sie können auch per Lastschrift zahlen“ ist kein Einzug.
            let einzug = /per (?:sepa[- ]?)?lastschrift|sepa[- ]lastschrift(?!mandat)|lastschrifteinzug|lastschriftverfahren|ziehen wir|wir ziehen|buchen wir|wir buchen|(?:wird|werden) [^!?]{0,80}?(?:abgebucht|eingezogen|einziehen|abbuchen)/
            if let m = alles.matches(of: einzug).first(where: { !bedingt($0.range.lowerBound, /falls|wenn|sollte|sofern|sobald|können|könnten|kannst|möglich|alternativ|wahlweise|auf wunsch|künftig/) }) {
                return Zahlstatus(art: .einzug, stellen: stellen(m.range.lowerBound))
            }
            // „Falls Sie bereits bezahlt haben“ steht in jeder Mahnung.
            let bezahlt = /bereits (?:\S+ ){0,2}(?:bezahlt|beglichen)|dankend erhalten|zahlung erhalten|betrag erhalten|(?:wurde|wurden|ist) (?:\S+ ){0,3}(?:bezahlt|beglichen)|bezahlt (?:am|per|mit)\b/
            if !offen, let m = alles.matches(of: bezahlt).first(where: { !bedingt($0.range.lowerBound) && $0.output.firstMatch(of: /nicht|noch/) == nil }) {
                return Zahlstatus(art: .bezahlt, stellen: stellen(m.range.lowerBound))
            }
            if let nullrest { return Zahlstatus(art: .nullrest, stellen: [angabe(zeilen[nullrest].zeile.teile.joined(separator: " "), nullrest)]) }
            if !offen, let m = alles.firstMatch(of: /\bgutschrift\b|stornorechnung|rechnungskorrektur/) {
                return Zahlstatus(art: .gutschrift, stellen: stellen(m.range.lowerBound))
            }
            // Kartenbeleg: Karte, eigener Abschlussvermerk und derselbe Betrag wie die Rechnung. Abgelehnt oder vorgemerkt ist kein Abschluss.
            if let k = alles.firstMatch(of: /terminal-?id|kartenzahlung|kontaktlos|girocard|\bvisa\b|mastercard|maestro|kreditkarte|debitkarte|ec-karte|apple pay|google pay/) {
                let abschluss = /zahlung (?:erfolgt|genehmigt|erfolgreich)(?! innerhalb| bis| per| durch| an | nach| binnen| spätestens)|transaktion erfolgreich|\bbezahlt\b/
                if let a = alles.matches(of: abschluss).first(where: { !bedingt($0.range.lowerBound) && !alles[..<$0.range.lowerBound].suffix(12).contains("nicht") }) {
                    let (x, y) = (zeile(k.range.lowerBound), zeile(a.range.lowerBound))
                    let karte = Set((min(x, y)...max(x, y)).flatMap { zeilen[$0].zeile.teile.flatMap(Self.geld) })
                    return Zahlstatus(art: betrag.map { karte == [$0] } == true ? .bezahlt : .unklar, stellen: stellen(k.range.lowerBound, a.range.lowerBound))
                }
            }
            // Ohne Begründung lässt sich das nicht einordnen.
            if let m = alles.firstMatch(of: /bitte nicht (?:be)?zahlen|nicht überweisen/) { return Zahlstatus(art: .unklar, stellen: stellen(m.range.lowerBound)) }
            return nil
        }

        // MARK: Zweck und Name

        /// Der Wert hinter einer Beschriftung: im selben Feld, rechts daneben oder darunter.
        private func werte(_ marke: Regex<Substring>, gut: (String) -> Bool) -> [(wert: String, zeile: Int)] {
            var gefunden: [(String, Int)] = []
            for i in zeilen.indices {
                let teile = zeilen[i].zeile.teile
                for (j, teil) in teile.enumerated() {
                    let klein = teil.lowercased()
                    guard let m = klein.firstMatch(of: marke) else { continue }
                    var kandidaten = [String(teil.dropFirst(klein.distance(from: klein.startIndex, to: m.range.upperBound)))]
                    if j + 1 < teile.count { kandidaten.append(teile[j + 1]) }
                    if i + 1 < zeilen.count, zeilen[i + 1].seite == zeilen[i].seite, zeilen[i + 1].zeile.teile.count == teile.count {
                        kandidaten.append(zeilen[i + 1].zeile.teile[j])
                    }
                    let sauber = kandidaten.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " :.-–#\u{a0}")) }
                    // Steht im selben Feld etwas, zählt nur das.
                    if let w = sauber[0].isEmpty ? sauber.dropFirst().first(where: gut) : (gut(sauber[0]) ? sauber[0] : nil) { gefunden.append((w, i)) }
                }
            }
            return gefunden
        }

        private mutating func leseZweck() {
            func brauchbar(_ t: String) -> Bool {
                t.contains { $0.isLetter || $0.isNumber } && t.lowercased().firstMatch(of: /angeben|\bbitte\b/) == nil && Iban.finde(in: t).isEmpty
            }
            let klar = werte(/^(?:verwendungszweck|zahlungsreferenz|überweisungszweck|zweck)\b/, gut: brauchbar)
            if !klar.isEmpty {
                // Im Zahlungsblock steht, was für diese Überweisung verlangt wird. Das schlägt eine Angabe im Kopf.
                let block = klar.filter { k in kontozeilen.contains { (k.zeile - 5...k.zeile + 2) ~= $0 && zeilen[$0].seite == zeilen[k.zeile].seite } }
                (zweck, zweckBeschriftet) = (Self.einzig((block.isEmpty ? klar : block).map { angabe($0.wert, $0.zeile) }), true)
                return
            }
            // Bis zum nächsten Feld. Ein unklares Ende wie „0012-A?“ ist keine Nummer, dann lieber leer.
            let nummer = /^[\p{L}\p{N}][\p{L}\p{N}\/._-]{1,34}(?=$|\s|[,;)])/
            func nummern(_ marke: Regex<Substring>, _ vorn: String) -> [Angabe] {
                werte(marke) { t in t.firstMatch(of: nummer)?.output.contains(where: \.isNumber) == true }
                    .compactMap { w in w.wert.firstMatch(of: nummer).map { angabe("\(vorn) \($0.output.trimmingCharacters(in: CharacterSet(charactersIn: "._-/")))", w.zeile) } }
            }
            var gefunden = nummern(/rechnungsnummer|rechnungs-?\s?nr\.?|rechnung nr\.?|invoice (?:no\.?|number)/, "Rechnung")
            if gefunden.isEmpty { gefunden = nummern(/belegnummer|beleg-?\s?nr\.?/, "Beleg") }
            zweck = gefunden.isEmpty ? Self.einzig(werte(/^(?:betreff|referenz)\b/, gut: brauchbar).map { angabe($0.wert, $0.zeile) }) : Self.einzig(gefunden)
        }

        private mutating func leseName() {
            // Hinter dem Inhaber steht oft noch die ganze Bankzeile.
            func kurz(_ t: String) -> String {
                let ende = t.firstMatch(of: /\s*(?:\||·|,|\s[-–]\s|\b(?:BIC|IBAN|SWIFT|Kto|Konto)\b)/)?.range.lowerBound ?? t.endIndex
                return t[..<ende].trimmingCharacters(in: .whitespaces)
            }
            func brauchbar(_ t: String) -> Bool {
                let k = kurz(t)
                return 2...70 ~= k.count && k.first.map { $0.isUppercase || $0.isNumber } == true && k.filter(\.isLetter).count >= 2
                    && !k.contains(":") && Iban.finde(in: k).isEmpty && Self.geld(k).isEmpty
            }
            let klar = werte(/^(?:zahlungsempfänger(?:in)?|kontoinhaber(?:in)?|empfänger(?:in)?|begünstigter?|inhaber(?:in)?)\b/, gut: brauchbar)
            if !klar.isEmpty { name = Self.einzig(klar.map { angabe(kurz($0.wert), $0.zeile) }); return }
            if let n = bankblock(brauchbar) { name = angabe(kurz(n.wert), n.zeile); return }
            if let n = unterschrift(brauchbar) { name = angabe(kurz(n.wert), n.zeile, unsicher: true); return }
            // Sonst die Firma, die gleich neben der IBAN steht. Das Geldinstitut ist es nie.
            let nah = zeilen.indices.filter { i in
                ibans.contains { b in zeilen.indices.contains { abs($0 - i) <= 4 && zeilen[$0].seite == b.seite && zeilen[$0].zeile.kasten == b.kasten
                    && Iban.finde(in: zeilen[$0].zeile.teile.joined(separator: " ")).contains(b.wert) } }
            }
            var firmen: [Angabe] = []
            for i in nah {
                for teil in zeilen[i].zeile.teile.flatMap({ $0.split(whereSeparator: { "|·,".contains($0) }) }).map({ $0.trimmingCharacters(in: .whitespaces) }) {
                    let benannt = teil.lowercased().hasPrefix("name:") ? teil.dropFirst(5).trimmingCharacters(in: .whitespaces) : nil
                    let w = benannt ?? teil
                    if brauchbar(w), benannt != nil || w.firstMatch(of: Self.rechtsform) != nil,
                       w.lowercased().firstMatch(of: /bank|sparkasse|\bbic\b/) == nil { firmen.append(angabe(kurz(w), i, unsicher: true)) }
                }
            }
            name = Self.einzig(firmen)
        }

        /// Die ersten Zeilen der Seite, dort steht der Absender.
        private func kopf(_ i: Int, _ n: Int) -> String {
            zeilen.indices.filter { zeilen[$0].seite == zeilen[i].seite }.prefix(n).filter { $0 != i }
                .map { zeilen[$0].zeile.teile.joined(separator: " ") }.joined(separator: "\n").lowercased()
        }

        /// „Bankverbindung“, darunter der Name, darunter die IBAN, alles in einer Spalte. Gilt nur, wenn der Name auch als Absender oben steht.
        private func bankblock(_ brauchbar: (String) -> Bool) -> (wert: String, zeile: Int)? {
            for i in zeilen.indices where i + 2 < zeilen.count && zeilen[i + 2].seite == zeilen[i].seite {
                let teile = zeilen[i].zeile.teile, unten = zeilen[i + 1].zeile.teile
                // Steht links daneben der Adressat, zählt nur die Spalte der Bankverbindung.
                guard let j = teile.firstIndex(where: { $0.lowercased().wholeMatch(of: /bankverbindung:?/) != nil }), unten.count == teile.count,
                      kontozeilen.contains(i + 2) else { continue }
                let n = unten[j]
                if brauchbar(n), n.lowercased().firstMatch(of: /bank|sparkasse|\bbic\b/) == nil, kopf(i + 1, 5).contains(n.lowercased()) { return (n, i + 1) }
            }
            return nil
        }

        /// „Ich bitte um Überweisung“, Konto, Gruß und darunter ein Name, der auch im Briefkopf steht. Belegt keine Kontoinhaberschaft, also nur zum Prüfen.
        private func unterschrift(_ brauchbar: (String) -> Bool) -> (wert: String, zeile: Int)? {
            for k in kontozeilen {
                let seite = zeilen[k].seite
                guard (max(0, k - 4)...k).contains(where: { zeilen[$0].seite == seite && zeilen[$0].zeile.teile.joined(separator: " ").lowercased().firstMatch(of: /überweis|bitte um zahlung|bitte zahlen|zahlen sie/) != nil }),
                      let g = (k + 1..<min(zeilen.count, k + 5)).first(where: { zeilen[$0].seite == seite && zeilen[$0].zeile.teile.joined(separator: " ").lowercased().firstMatch(of: /grüße|grüßen|\bgruß\b|\bmfg\b/) != nil }),
                      g + 1 < zeilen.count, zeilen[g + 1].seite == seite else { continue }
                let n = zeilen[g + 1].zeile.teile.joined(separator: " ")
                if brauchbar(n), kopf(g + 1, 3).contains(n.lowercased()) { return (n, g + 1) }
            }
            return nil
        }
    }


    // MARK: - IBAN

    enum Iban {
        private static let laengen = [
            "DE": 22, "AT": 20, "CH": 21, "FR": 27, "IT": 27, "ES": 24, "NL": 18, "BE": 16, "LU": 20, "PT": 25, "IE": 22, "FI": 18,
            "DK": 18, "SE": 24, "NO": 15, "PL": 28, "CZ": 24, "HU": 28, "GB": 22, "GR": 27, "LI": 21, "MT": 31, "MC": 27, "SM": 27,
            "EE": 20, "LV": 21, "LT": 20, "SI": 19, "SK": 24, "BG": 22, "RO": 24, "HR": 21, "CY": 28, "IS": 26,
        ]

        static func normal(_ text: String) -> String { text.filter { !$0.isWhitespace }.uppercased() }

        /// Länge und Prüfziffer stimmen. Ob es das Konto gibt, weiß nur die Bank.
        static func gueltig(_ text: String) -> Bool { fehler(text) == nil }

        /// `nil`, wenn alles stimmt.
        static func fehler(_ text: String) -> String? {
            let i = normal(text)
            guard i.wholeMatch(of: /[A-Z]{2}[0-9]{2}[A-Z0-9]+/) != nil else { return String(localized: "Eine IBAN beginnt mit zwei Buchstaben und zwei Ziffern.") }
            guard let soll = laengen[String(i.prefix(2))] else { return String(localized: "Überweisungen in dieses Land kann simplesend nicht.") }
            guard i.count == soll else { return String(localized: "Die IBAN hat \(i.count) statt \(soll) Zeichen.") }
            return pruefzifferStimmt(i) ? nil : String(localized: "Diese IBAN stimmt nicht. Prüfe die Ziffern.")
        }

        /// Mod 97 über die umgestellte Zeichenkette, Buchstaben zählen ab 10. Gilt auch für RF-Referenzen.
        static func pruefzifferStimmt(_ i: String) -> Bool {
            (i.dropFirst(4) + i.prefix(4)).reduce(0) { r, z in
                let wert = z.wholeNumberValue ?? Int(z.asciiValue ?? 55) - 55
                return (r * (wert > 9 ? 100 : 10) + wert) % 97
            } == 1
        }

        /// Außerhalb des EWR braucht eine Überweisung auch die BIC.
        static func brauchtBic(_ iban: String) -> Bool { ["CH", "GB", "MC", "SM"].contains(normal(iban).prefix(2)) }

        static func gruppen(_ text: String) -> String {
            let i = Array(normal(text))
            return stride(from: 0, to: i.count, by: 4).map { String(i[$0..<min($0 + 4, i.count)]) }.joined(separator: " ")
        }

        /// Alle gültigen IBANs in einem Text, jede einmal. Was dahinter steht, gehört nicht dazu.
        static func finde(in text: String) -> [String] {
            let gross = text.uppercased()
            var gefunden: [String] = []
            for m in gross.matches(of: /[A-Z]{2}[0-9]{2}/) where gross[..<m.range.lowerBound].last.map({ $0.isLetter || $0.isNumber }) != true {
                guard let soll = laengen[String(m.output.prefix(2))] else { continue }
                var i = "", ende = m.range.lowerBound
                while ende < gross.endIndex, i.count < soll, gross[ende].isLetter || gross[ende].isNumber || gross[ende] == " " || gross[ende] == "\u{a0}" {
                    if !gross[ende].isWhitespace { i.append(gross[ende]) }
                    ende = gross.index(after: ende)
                }
                if i.count == soll, gueltig(i), !gefunden.contains(i) { gefunden.append(i) }
            }
            return gefunden
        }
    }


    // MARK: - Betrag und Sprache

    /// Am Mac nur die Ausgabe; die Eingabe prüft simplesend selbst.
    enum Betragseingabe {
        static func text(_ cent: Int) -> String {
            (Double(cent) / 100).formatted(.number.precision(.fractionLength(2)).locale(Zeitraum.sprache))
        }
    }

    enum Zeitraum { static let sprache = Locale(identifier: "de_DE") }

    // MARK: - Lesen

    /// Eine Rechnung als PDF oder Bild. Liegt nur im Speicher und verlässt das iPhone nie: Codes und Text liest das System hier.
    struct Vorlage: Identifiable, Sendable {
        enum Fehler: LocalizedError {
            case geschuetzt, unlesbar, zuLang
            var errorDescription: String? {
                switch self {
                case .geschuetzt: String(localized: "Die Datei ist mit einem Kennwort geschützt.")
                case .unlesbar: String(localized: "Die Datei lässt sich nicht lesen. Es gehen PDFs und Bilder.")
                case .zuLang: String(localized: "Das Dokument hat mehr als \(Vorlage.hoechstens) Seiten. Wähle nur die Rechnung.")
                }
            }
        }

        static let hoechstens = 30
        let id = UUID()
        let seiten: Int
        /// Ein PDF oder ein Bild je Seite.
        private let daten: [Data]
        private let pdf: Bool

        init(_ datei: Data) throws {
            daten = [datei]
            // Vor der Kennung darf laut Norm noch etwas stehen.
            pdf = datei.prefix(1024).range(of: Data("%PDF".utf8)) != nil
            if pdf {
                guard let d = PDFDocument(data: datei) else { throw Fehler.unlesbar }
                if d.isLocked { throw Fehler.geschuetzt }
                guard d.pageCount > 0 else { throw Fehler.unlesbar }
                guard d.pageCount <= Self.hoechstens else { throw Fehler.zuLang }
                seiten = d.pageCount
            } else {
                guard let q = CGImageSourceCreateWithData(datei as CFData, nil), CGImageSourceGetCount(q) > 0 else { throw Fehler.unlesbar }
                seiten = 1
            }
        }

        /// Aus der Kamera.
        init(bilder: [Data]) { (daten, seiten, pdf) = (bilder, bilder.count, false) }

        /// Aufrecht und höchstens 2600 Punkte lang: genug für Kleingedrucktes und kleine Codes.
        func bild(_ seite: Int) -> CGImage? {
            if pdf { return PDFDocument(data: daten[0])?.page(at: seite).flatMap(Self.bild) }
            guard let q = CGImageSourceCreateWithData(daten[seite] as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(q, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2600,
            ] as CFDictionary)
        }

        private static func bild(_ p: PDFPage) -> CGImage? {
            let r = p.bounds(for: .cropBox)
            guard r.width > 1, r.height > 1 else { return nil }
            let f = 2600 / max(r.width, r.height), quer = p.rotation % 180 != 0
            // In Pixeln, sonst käme der Faktor des Bildschirms noch dazu.
            return p.thumbnail(of: CGSize(width: (quer ? r.height : r.width) * f, height: (quer ? r.width : r.height) * f), for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
        }

        /// Alle Seiten, abbrechbar zwischen den Seiten. `nonisolated`: rechnet nie auf dem Hauptthread.
        nonisolated func lies(fortschritt: @Sendable (Int) async -> Void) async throws -> [Seite] {
            var ergebnis: [Seite] = []
            let dokument = pdf ? PDFDocument(data: daten[0]) : nil
            for i in 0..<seiten {
                try Task.checkCancellation()
                await fortschritt(i + 1)
                let s: Seite? = try autoreleasepool {
                    let blatt = dokument?.page(at: i)
                    guard let b = pdf ? blatt.flatMap(Self.bild) : bild(i) else { return nil }
                    var stuecke = blatt.map(Self.textebene) ?? []
                    // Ein digitaler Briefkopf sagt nichts über eine eingescannte Zahlungsanweisung darunter.
                    if Iban.finde(in: stuecke.map(\.text).joined(separator: "\n")).isEmpty {
                        let erkannt = try Self.texterkennung(b)
                        stuecke += erkannt.filter { e in !stuecke.contains { $0.kasten.intersects(e.kasten) } }
                    }
                    return Seite(zeilen: Textstueck.zeilen(stuecke), codes: try Self.codes(b))
                }
                ergebnis.append(s ?? Seite())
            }
            return ergebnis
        }

        /// Gedrehte Seiten gehen durch die Texterkennung, dort stimmt die Lage ohne Umrechnen.
        private static func textebene(_ p: PDFPage) -> [Textstueck] {
            let r = p.bounds(for: .cropBox)
            guard p.rotation == 0, let alles = p.selection(for: r) else { return [] }
            return alles.selectionsByLine().compactMap { z in
                guard let t = z.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
                let b = z.bounds(for: p)
                return Textstueck(text: t, kasten: CGRect(x: (b.minX - r.minX) / r.width, y: (r.maxY - b.maxY) / r.height,
                                                          width: b.width / r.width, height: b.height / r.height))
            }
        }

        private static func texterkennung(_ b: CGImage) throws -> [Textstueck] {
            let a = VNRecognizeTextRequest()
            a.recognitionLevel = .accurate
            a.recognitionLanguages = ["de-DE", "en-US"]
            a.usesLanguageCorrection = true
            try fuehreAus(a, b)
            return (a.results ?? []).compactMap { o in
                guard let t = o.topCandidates(1).first?.string else { return nil }
                let breit = o.topRight.x - o.topLeft.x
                return Textstueck(text: t, kasten: oben(o.boundingBox), neigung: breit > 0.15 ? -(o.topRight.y - o.topLeft.y) / breit : nil)
            }
        }

        private static func codes(_ b: CGImage) throws -> [Seite.Code] {
            let a = VNDetectBarcodesRequest()
            a.symbologies = [.qr]
            try fuehreAus(a, b)
            return (a.results ?? []).compactMap { o in o.payloadStringValue.map { Seite.Code(text: $0, kasten: oben(o.boundingBox)) } }
        }

        private static func fuehreAus(_ a: VNImageBasedRequest, _ b: CGImage) throws {
            try VNImageRequestHandler(cgImage: b).perform([a])
        }

        /// Vision zählt von unten.
        private static func oben(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }
    }

    /// Ein Stück Text mit seiner Lage in Anteilen der Seite, von oben links.
    struct Textstueck: Equatable, Sendable {
        var text: String
        var kasten: CGRect
        /// Wie weit die Zeile über die ganze Breite absinkt. Nur bei langen Stücken verlässlich.
        var neigung: CGFloat?

        /// Beschriftung und Betrag stehen oft weit auseinander. Auf schiefen Fotos gehören sie trotzdem in eine Zeile.
        static func zeilen(_ stuecke: [Textstueck]) -> [Seite.Zeile] {
            let n = stuecke.compactMap(\.neigung).sorted(), schief = n.isEmpty ? 0 : n[n.count / 2]
            func hoehe(_ s: Textstueck) -> CGFloat { s.kasten.midY - s.kasten.midX * schief }
            // Schief ist der Kasten höher als die Schrift.
            func schrift(_ s: Textstueck) -> CGFloat { max(0.004, s.kasten.height - abs(schief) * s.kasten.width) }
            var zeilen: [[Textstueck]] = []
            for s in stuecke.sorted(by: { hoehe($0) < hoehe($1) }) {
                if let vor = zeilen.last?[0], abs(hoehe(vor) - hoehe(s)) < 0.5 * min(schrift(vor), schrift(s)) { zeilen[zeilen.count - 1].append(s) }
                else { zeilen.append([s]) }
            }
            return zeilen.map { z in
                Seite.Zeile(teile: z.sorted { $0.kasten.minX < $1.kasten.minX }.map(\.text), kasten: z.dropFirst().reduce(z[0].kasten) { $0.union($1.kasten) })
            }
        }
    }
}
