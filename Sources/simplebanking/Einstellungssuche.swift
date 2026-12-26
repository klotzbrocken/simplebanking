import SwiftUI

/// Die Suche in den Einstellungen. Eine zweite Liste gibt es nicht: `SettingsView` baut dafür ihre Seiten einmal auf,
/// und jeder Titel meldet sich dabei selbst. Gefunden wird also, was gerade da ist, auch jede künftige Einstellung.
@MainActor
enum Einstellungssuche {
    struct Fund: Identifiable {
        let bereich: Int
        /// Steht auf der Seite eines einzelnen Kontos.
        let imKonto: Bool
        let titel: String
        /// Der Titel und was darunter steht. Darin wird gesucht.
        fileprivate(set) var texte: [String]
        var id: String { "\(bereich) \(imKonto) \(titel)" }
    }

    /// Leer, solange niemand sammelt.
    private static var sammlung: [Fund] = []

    /// Der erste Fund steht für den Bereich selbst, die übrigen für seine Titel.
    static func sammle(_ bereich: Int, _ titel: String, dazu: String = "", imKonto: Bool = false, aufbau: () -> Void) -> [Fund] {
        sammlung = [Fund(bereich: bereich, imKonto: imKonto, titel: titel, texte: [titel, dazu])]
        defer { sammlung = [] }
        aufbau()
        return sammlung
    }

    static func text(_ text: String) {
        guard !sammlung.isEmpty else { return }
        sammlung[sammlung.count - 1].texte.append(text)
    }

    /// Titel und Untertitel sind hier schon als Text gemeldet und stehen noch beim vorigen Fund: Ab dem Titel ziehen sie um.
    static func titel(_ titel: String, dazu: String = "") {
        guard var voriger = sammlung.popLast() else { return }
        let ab = voriger.texte.lastIndex(of: titel) ?? voriger.texte.endIndex
        let eigene = voriger.texte[ab...]
        voriger.texte.removeSubrange(ab...)
        sammlung += [voriger, Fund(bereich: voriger.bereich, imKonto: voriger.imKonto, titel: titel, texte: [titel, dazu] + eigene)]
    }

    /// Jedes Wort muss vorkommen. Kurze zählen nur am Wortanfang, sonst fände „KI“ auch „Cookies“.
    static func passt(_ suche: String, auf texte: [String]) -> Bool {
        func falte(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let text = falte(texte.joined(separator: "\n"))
        return falte(suche).split(whereSeparator: \.isWhitespace).allSatisfy {
            text.range(of: ($0.count < 4 ? "\\b" : "") + NSRegularExpression.escapedPattern(for: String($0)), options: .regularExpression) != nil
        }
    }
}

// MARK: - Sprungziel

private struct SuchzielKey: EnvironmentKey {
    static var defaultValue: String? { nil }
}

extension EnvironmentValues {
    /// Titel, zu dem die Suche gerade gesprungen ist. Er leuchtet kurz auf.
    var suchziel: String? {
        get { self[SuchzielKey.self] }
        set { self[SuchzielKey.self] = newValue }
    }
}

private struct Fundstelle: ViewModifier {
    let titel: String
    @Environment(\.suchziel) private var ziel

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(Color.accentColor.opacity(ziel == titel ? 0.3 : 0))
                .padding(.horizontal, -5)
                .padding(.vertical, -2))
            .animation(.easeInOut(duration: 0.3), value: ziel)
            .id(titel)
    }
}

extension View {
    func fundstelle(_ titel: String) -> some View { modifier(Fundstelle(titel: titel)) }
}

/// Titel einer Einstellung, die sich keine fertige Zeile (`SettingsToggleRow`, `SettingsRow`) nimmt.
struct Einstellungstitel: View {
    let titel: String

    init(_ titel: String) {
        self.titel = titel
        Einstellungssuche.titel(titel)
    }

    var body: some View {
        Text(titel)
            .font(ThemeFonts.body(size: 13, weight: .medium))
            .fundstelle(titel)
    }
}
