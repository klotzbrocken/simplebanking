import Foundation

// Diese Datei liegt wortgleich in der Mac-App (Sources/simplebanking) und der iPhone-App (App/ im Repo simplebanking-mobile).
// Wer sie ändert, ändert beide.

/// Welche Zahlung vollständig zurückkam. Eine falsche Zuordnung würde jede Prognose schönen, eine fehlende macht sie nur
/// vorsichtiger. Darum zählt nur, was ein Hinweiswort und eine Referenz belegen und was in beide Richtungen eindeutig ist.
enum Erstattungen {
    /// Paare als Stellen in `buchungen`. `offen`: Gutschriften mit Hinweis, zu denen keine oder mehr als eine Zahlung passt.
    static func finde(_ buchungen: [Regelbuchung], _ kalender: Calendar) -> (paare: [(zahlung: Int, eingang: Int)], offen: [Int]) {
        let gutschriften = buchungen.indices.filter { istGutschrift(buchungen[$0]) }
        // Nummern im Zweck zählen nur beim selben Händler. Sie bei allen anderen zu suchen kostete fast die ganze Zeit.
        let haendler = Set(gutschriften.map { buchungen[$0].name ?? "" })
        var jeReferenz: [String: Set<Int>] = [:]
        for (i, z) in buchungen.enumerated() where z.abgang && z.datum != nil {
            for r in referenzen(z, nummern: haendler.contains(z.name ?? "")) { jeReferenz[r, default: []].insert(i) }
        }
        var ziele: [(eingang: Int, zahlungen: Set<Int>)] = [], jeZahlung: [Int: Int] = [:]
        for i in gutschriften {
            let g = buchungen[i]
            // Steht eine Nummer bei mehreren Zahlungen, ist es eine Kundennummer und zeigt auf keine davon.
            let genannt = referenzen(g).compactMap { r in jeReferenz[r].flatMap { $0.count == 1 ? $0.first : nil } }
            let passt = Set(genannt).filter { j in
                let z = buchungen[j]
                // Bei einer Rücklastschrift steht oft die eigene Bank als Absender da. Dann belegt sie die End-to-End-Referenz.
                guard z.name == g.name || Zahlungsart(g) == .ruecklaeufer, z.cent == -g.cent, let von = z.datum, let bis = g.datum else { return false }
                return (0...180).contains(kalender.tage(von: von, bis: bis))
            }
            ziele.append((i, passt))
            for j in passt { jeZahlung[j, default: 0] += 1 }
        }
        func ziel(_ z: Set<Int>) -> Int? { z.count == 1 && jeZahlung[z.first!] == 1 ? z.first : nil }
        return (ziele.compactMap { z in ziel(z.zahlungen).map { ($0, z.eingang) } }, ziele.filter { ziel($0.zahlungen) == nil }.map(\.eingang))
    }

    /// Sagt die Bank oder der Text, dass Geld zurückkommt?
    private static func istGutschrift(_ b: Regelbuchung) -> Bool {
        b.cent > 0 && [.erstattung, .ruecklaeufer].contains(Zahlungsart(b))
    }

    /// Die End-to-End-Referenz, und Bestellnummern im Zweck zusammen mit dem Händler.
    private static func referenzen(_ b: Regelbuchung, nummern: Bool = true) -> Set<String> {
        guard nummern else { return Set([kennung(b.referenz)].compactMap { $0.map { "E2E|\($0)" } }) }
        let mandat = "\(b.glaeubigerID ?? "")/\(b.mandat ?? "")".uppercased()
        let worte = (b.zweck ?? "").split { $0.isWhitespace || ",;:/()#\"".contains($0) }.map { $0.trimmingCharacters(in: .punctuationCharacters) }
        // Eine IBAN, ein Datum oder ein Betrag ist keine Bestellnummer.
        let nummern = worte.compactMap(kennung).filter {
            !mandat.contains($0) && $0.wholeMatch(of: /[A-Z]{2}\d{20}|20\d{6}|\d{1,4}[-.]\d{1,2}([-.]\d{2,4})?(T.*)?|[\d.]+,\d{2}/) == nil
        }
        return Set(nummern.map { "\(b.name ?? "")|\($0)" } + [kennung(b.referenz)].compactMap { $0.map { "E2E|\($0)" } })
    }

    /// Lang und verschieden genug, um eine einzelne Zahlung zu meinen. „NOTPROVIDED“ ist es nicht.
    static func kennung(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), s.count >= 6,
              s.count(where: \.isNumber) >= 4, Set(s).count >= 4 else { return nil }
        return s.uppercased()
    }
}
