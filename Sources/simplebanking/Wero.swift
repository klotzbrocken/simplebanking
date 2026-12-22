import Foundation

/// Wero-Zahlungen laufen technisch als SEPA-Echtzeitüberweisung. Ein eigenes Feld dafür gibt es weder bei YAXI
/// noch im ISO-Standard, darum sucht die App „Wero“ in jedem Feld, das die Bank liefert. Wie in der iPhone-App.
/// shortcut: geraten ohne echte Wero-Buchung; sobald eine vorliegt, auf das Feld beschränken, in dem es wirklich steht.
enum Wero {
    /// In der Reihenfolge der Wahrscheinlichkeit.
    enum Feld: String, CaseIterable {
        case buchungstext, verwendungszweck, endToEnd, gegenseite, buchungsschluessel, referenz

        var name: String {
            switch self {
            case .buchungstext: L10n.t("Buchungstext", "Booking text")
            case .verwendungszweck: L10n.t("Verwendungszweck", "Reference")
            case .endToEnd: L10n.t("End-to-End-Referenz", "End-to-end reference")
            case .gegenseite: L10n.t("Name der Gegenseite", "Counterparty name")
            case .buchungsschluessel: L10n.t("Buchungsschlüssel", "Transaction code")
            case .referenz: L10n.t("Referenz der Bank", "Bank reference")
            }
        }
    }

    /// Das erste Feld, in dem „Wero“ steht, `nil` ohne Treffer.
    static func fundstelle(_ t: TransactionsResponse.Transaction) -> Feld? {
        let felder: [(Feld, [String?])] = [
            (.buchungstext, [t.additionalInformation]),
            (.verwendungszweck, t.remittanceInformation ?? []),
            (.endToEnd, [t.endToEndId]),
            (.gegenseite, [t.creditor?.name, t.creditor?.ultimate, t.debtor?.name, t.debtor?.ultimate]),
            (.buchungsschluessel, [t.bankTransactionCode, t.purposeCode]),
            (.referenz, [t.transactionId, t.entryReference, t.accountServicerReference, t.mandateId]),
        ]
        return felder.first { $0.1.contains { $0.map(enthaelt) == true } }?.0
    }

    /// „Wero“ als eigenes Wort oder als Anfang einer Kennung („WERO-4711“, „wero1234“), nicht in „Bowerok“.
    static func enthaelt(_ text: String) -> Bool {
        text.firstMatch(of: /(?i)(?:^|[^\p{L}])wero(?:$|[^\p{L}])/) != nil
    }
}
