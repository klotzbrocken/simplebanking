import Foundation

// MARK: - IbanClipboardScanner
//
// Erkennt eine IBAN in beliebigem Text (Zwischenablage, Rechnung, GiroCode).
//
// Pure function — kein Logging (Pasteboard-Inhalt kann sensitiv sein).

enum IbanClipboardScanner {

    /// Pure: extrahiert eine IBAN aus beliebigem Text. Testbar ohne Pasteboard.
    static func extractIban(from text: String) -> String? {
        // Pattern: 2 Country-Letters + 2 Digits + 1–7 Vierergruppen + 1–4 Trailing-Chars.
        // 4er-Gruppen sind optional getrennt durch Whitespace (Mensch-formatiert)
        // oder zusammenhängend (Maschine-formatiert).
        let pattern = #"\b[A-Z]{2}\d{2}(?:\s*[A-Z0-9]{4}){2,7}\s*[A-Z0-9]{1,4}\b"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        else { return nil }
        let nsRange = NSRange(text.startIndex..., in: text)
        // ALLE Treffer prüfen, nicht nur den ersten: in Zeilen wie
        // „Sparkasse Siegen IBAN DE83… BIC WELADED1SIE" kann der erste (greedy)
        // Treffer Nachbartext einschließen und an mod-97 scheitern — dann wäre
        // die eigentlich vorhandene IBAN verloren.
        for m in re.matches(in: text, options: [], range: nsRange) {
            guard let r = Range(m.range, in: text) else { continue }
            let normalized = String(text[r])
                .uppercased()
                .replacingOccurrences(of: " ", with: "")
            // Mod-97 + Country-Length-Check über die existierende Validierung.
            if (try? TransferRequest.validateIban(normalized)) != nil {
                return normalized
            }
        }
        return nil
    }
}
