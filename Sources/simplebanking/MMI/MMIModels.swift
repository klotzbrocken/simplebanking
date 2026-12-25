import SwiftUI

// MARK: - MMI Color Palette
// Mapped auf die Color Harmony Palette — keine MMI-eigenen Akzentfarben mehr.
// expense → Red, savings → Blue, liquid → Green (Strong-Variante für Ringe/Numbers)

enum MMIColors {
    static var expense: Color { .sbRedStrong }
    static var savings: Color { .sbBlueStrong }
    static var liquid:  Color { .sbGreenStrong }
}

// MARK: - Period

enum MMIPeriod: String, CaseIterable, Identifiable {
    case month, quarter, max

    var id: String { rawValue }

    /// Sagt, was gerechnet wird: „Dieser Monat" war ein rollierender Monat und „Max" begann
    /// am 1. Januar (UX-Audit 30.11.2026).
    var label: String {
        switch self {
        case .month:   return L10n.t("1 Monat", "1 month")
        case .quarter: return L10n.t("3 Monate", "3 months")
        case .max:     return L10n.t("Seit Jahresbeginn", "Year to date")
        }
    }

    /// Untergrenze des betrachteten Zeitraums. `.max` = Anfang des aktuellen Kalenderjahres
    /// (1. Jan) — gedeckelt auf „dieses Jahr", weil weiter zurück ohnehin keine Daten vorliegen.
    func cutoffDate(asOf now: Date = Date(), calendar: Calendar = .current) -> Date {
        switch self {
        case .month:
            return calendar.date(byAdding: .month, value: -1, to: now) ?? now
        case .quarter:
            return calendar.date(byAdding: .month, value: -3, to: now) ?? now
        case .max:
            let comps = calendar.dateComponents([.year], from: now)
            return calendar.date(from: comps) ?? now
        }
    }

    /// Nennlänge des Zeitraums in Monaten. Gerechnet wird mit der tatsächlich
    /// abgedeckten Spanne (`MMIViewModel.computeComponents`), diese hier ist nur die
    /// Obergrenze. `.max` = Monate seit Jahresbeginn (Januar → 1 … Dezember → 12).
    func monthsSpan(asOf now: Date = Date(), calendar: Calendar = .current) -> Double {
        switch self {
        case .month:   return 1
        case .quarter: return 3
        case .max:     return Double(calendar.component(.month, from: now))
        }
    }
}

// MARK: - Transaction Classification

enum MMITransactionKind {
    case income, expense, savings, transfer, refund
}

extension TransactionsResponse.Transaction {
    var mmiKind: MMITransactionKind {
        let amount = parsedAmount
        let rem    = (remittanceInformation ?? []).joined(separator: " ").lowercased()
        let add    = (additionalInformation ?? "").lowercased()
        let cred   = (creditor?.name ?? "").lowercased()
        let combined = rem + " " + add + " " + cred

        if amount > 0 {
            // Own-account transfers / Umbuchungen
            if purposeCode == "XBND" || combined.contains("umbuchung") || combined.contains("übertrag") {
                return .transfer
            }
            // Refunds
            let refundWords = ["erstattung", "rücküberweisung", "rückbuchung",
                               "refund", "storno", "cashback", "korrektur", "retoure"]
            // „Gutschrift" nur im Zweck: Als Buchungstext steht es bei vielen Banken an jedem Eingang, auch am Gehalt.
            if refundWords.contains(where: { combined.contains($0) }) || rem.contains("gutschrift") {
                return .refund
            }
            return .income
        } else {
            // Own-account / Umbuchungen
            if purposeCode == "XBND" || combined.contains("umbuchung") || combined.contains("übertrag") {
                return .transfer
            }
            // Savings / Vorsorge / Depot movements. Kurze Wörter nur als ganzes Wort: „etf" steckt in „Netflix".
            let savingsWords = ["sparplan", "investment", "vorsorge", "rürup", "tagesgeld", "festgeld", "wertpapier"]
            if WordMatch.containsAnyWord(combined, ["etf", "depot", "invest"]) || WordMatch.atWordStart(combined, "riester")
                || savingsWords.contains(where: { combined.contains($0) }),
               // Mit der Karte bezahlt ist es ein Einkauf, etwa im Einrichtungsgeschäft „Depot".
               !istKartenkauf {
                return .savings
            }
            return .expense
        }
    }
}

// MARK: - MMI Components

struct MMIComponents {
    let income:   Double
    let expenses: Double
    let savings:  Double    // Abflüsse zu Spar-/Vorsorgekonten
    let balance:  Double    // Aktueller Kontostand (Girokonto)
    let periodMonths: Double  // Monate, über die der Burn normiert wird (period.monthsSpan)
    /// Ohne abgerufenen Kontostand steht `balance` auf 0 und der Score wäre 0,00, genau
    /// wie bei einem echten Nullsaldo (Audit 04.12.2026). Dann gibt es keinen Score.
    var balanceBekannt: Bool = true

    /// Überschussquote: Anteil des Einkommens, der nicht verbraucht wurde. Kann negativ
    /// sein und wird auf [-1, 1] begrenzt.
    ///
    /// Gespartes steckt darin bereits, denn `expenses` enthält es nicht. Bis 2.3.1 stand
    /// hier `(income − expenses + savings) / income` und zählte es ein zweites Mal:
    /// 2.000 Einkommen, 1.500 Verbrauch, 200 in den Sparplan ergaben 35 % statt 25 %.
    /// Gefunden im Audit vom 20.11.2026. Wie viel davon aktiv angelegt wurde, zeigt
    /// `savings` getrennt.
    var savingsRate: Double {
        guard income > 0 else { return 0 }
        let raw = (income - expenses) / income
        return min(max(raw, -1), 1)
    }

    /// Lässt sich aus diesen Daten überhaupt eine Reichweite ableiten?
    ///
    /// Ohne erfasste Ausgaben wird der Puffer unendlich und der Score 1,00, ohne dass
    /// irgendetwas gemessen wäre. Und unter knapp einem Monat Daten ist der Monatsbedarf
    /// eine Hochrechnung aus Einzelfällen.
    var bewertbar: Bool { balanceBekannt && expenses > 0 && periodMonths >= 0.9 }

    /// Reichweite des Kontostands in Monaten gegen den durchschnittlichen Burn.
    var bufferMonths: Double {
        let monthlyExp = expenses / max(periodMonths, 1)
        guard monthlyExp > 0 else { return balance > 0 ? .infinity : 0 }
        return max(balance / monthlyExp, 0)
    }

    /// MMI Score [0,1]
    /// - Hauptkomponente: Pufferreichweite (paycheck-to-paycheck-tauglich)
    /// - Bonus: positiver Überschuss (`savingsRate`)
    /// Additiv, nicht multiplikativ — eine Null killt nicht alles.
    var score: Double {
        let base = Self.bufferScore(bufferMonths)
        let bonus = max(savingsRate, 0) * 0.15   // bis +0.15 bei 100% SR
        return min(base + bonus, 1.0)
    }

    /// Mappt Pufferreichweite (Monate) auf [0,1] mit sinnvollen Ankerpunkten:
    /// 0d→0 · 1 Wo→0.15 · 2 Wo→0.30 · 1 Mo→0.55 · 3 Mo→0.85 · 6+ Mo→1.0
    private static func bufferScore(_ months: Double) -> Double {
        guard months > 0 else { return 0 }
        if months >= 6 { return 1.0 }
        let pts: [(Double, Double)] = [
            (0.0,  0.00),
            (0.25, 0.15),
            (0.5,  0.30),
            (1.0,  0.55),
            (3.0,  0.85),
            (6.0,  1.00),
        ]
        for i in 0..<(pts.count - 1) {
            let (x0, y0) = pts[i]
            let (x1, y1) = pts[i + 1]
            if months <= x1 {
                let t = (months - x0) / (x1 - x0)
                return y0 + t * (y1 - y0)
            }
        }
        return 1.0
    }

    var rating: MMIRating { MMIRating(score: score) }

    /// Ringanteile (Rot / Blau / Grün) als Anteil an der Gesamtsumme
    /// Ausgaben + Sparbewegungen + aktueller Kontostand.
    /// → Liquidität ist immer sichtbar, auch wenn expenses ≥ income.
    var ringProportions: (expenses: Double, savings: Double, liquid: Double) {
        let liquid = max(balance, 0)
        let total = expenses + savings + liquid
        guard total > 0 else { return (0, 0, 0) }
        return (expenses / total, savings / total, liquid / total)
    }

    static let zero = MMIComponents(income: 0, expenses: 0, savings: 0, balance: 0, periodMonths: 3)
}

// MARK: - Rating

enum MMIRating: String {
    case critical  = "Kritisch"
    case weak      = "Angeschlagen"
    case solid     = "Solide"
    case healthy   = "Gesund"
    case excellent = "Exzellent"

    init(score: Double) {
        switch score {
        case ..<0.15: self = .critical   // < ~1 Woche Puffer
        case ..<0.30: self = .weak       // ~1–2 Wochen
        case ..<0.55: self = .solid      // ~2 Wochen – 1 Monat
        case ..<0.85: self = .healthy    // 1–3 Monate
        default:      self = .excellent  // 3+ Monate
        }
    }

    var color: Color {
        // Color Harmony Palette — Strong-Variante für Status-Indikatoren.
        switch self {
        case .critical:  return .sbRedStrong
        case .weak:      return .sbOrangeStrong
        case .solid:     return .sbOrangeMid
        case .healthy:   return .sbGreenMid
        case .excellent: return .sbGreenStrong
        }
    }
}
