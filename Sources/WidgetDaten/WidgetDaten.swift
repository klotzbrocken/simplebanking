import Foundation

// MARK: - Was das Kontostand-Widget anzeigt
//
// Die App schreibt, das Widget liest, beides über den gemeinsamen Ordner der App Group.
// Das Widget fragt nie selbst die Bank an und kennt keine Zugangsdaten: Es zeigt, was
// die App zuletzt gesehen hat. Eigenes Ziel, weil App, Widget und Tests dieselbe
// Drahtform brauchen; das Widget ist ein Executable und lässt sich nicht importieren.

public struct WidgetSchnappschuss: Codable, Equatable, Sendable {

    /// Money-Mood des Kontos, nach den Schwellen, die der Nutzer je Konto eingestellt hat.
    public enum Stimmung: String, Codable, Sendable {
        case tief, dispo, niedrig, mittel, gut, sehrGut

        /// Money-Heat im hellen Modus, dieselben Werte wie `BalanceWash` im Flyout:
        /// Verlauf oben, unten, Farbe des Betrags (Hex ohne „#").
        public var waschHell: (oben: String, unten: String, betrag: String) {
            switch self {
            case .tief, .dispo: ("fbeeee", "f5e2e2", "b0242c")
            case .niedrig, .mittel: ("f7f3e8", "f1ece0", "8a6d1e")
            case .gut, .sehrGut: ("eef7f1", "e3f1e9", "177046")
            }
        }

        /// Grundton im dunklen Modus (`BalanceSignal.style`, dunkle Variante).
        public var tonDunkel: String {
            switch self {
            case .tief: "B05050"
            case .dispo: "D77979"
            case .niedrig: "D9A354"
            case .mittel: "E4BA78"
            case .gut: "67B487"
            case .sehrGut: "5DBE8B"
            }
        }

        /// Dieselben Worte wie im Flyout (`BalanceSignal.style`).
        public var text: String {
            switch self {
            case .tief: "Stark im Minus"
            case .dispo: "Konto überzogen"
            case .niedrig: "Niedriger Stand"
            case .mittel: "Mittlerer Stand"
            case .gut: "Gutes Polster"
            case .sehrGut: "Großes Polster"
            }
        }
    }

    public struct Konto: Codable, Equatable, Sendable {
        /// Slot-ID, damit ein Widget sein gewähltes Konto wiederfindet.
        public var id: String
        public var name: String
        public var saldo: Double
        public var waehrung: String
        /// Bankfarbe als Hex ohne „#", falls bekannt.
        public var farbe: String?
        public var stimmung: Stimmung?
        /// Dateiname des Banklogos im gemeinsamen Ordner (`WidgetDaten.logoURL`).
        public var logo: String?
        /// „Reicht bis 24.11.“, fertig aus der App, und bis wann das gilt.
        public var urteil: String?
        public var urteilBis: Date?

        /// Das Urteil, solange es gilt, sonst die Stimmung.
        public func zeile(_ jetzt: Date) -> String? {
            urteilBis.map { $0 > jetzt } == true ? urteil ?? stimmung?.text : stimmung?.text
        }

        public init(id: String, name: String, saldo: Double, waehrung: String,
                    farbe: String? = nil, stimmung: Stimmung? = nil, logo: String? = nil,
                    urteil: String? = nil, urteilBis: Date? = nil) {
            self.id = id
            self.logo = logo
            self.urteil = urteil
            self.urteilBis = urteilBis
            self.name = name
            self.saldo = saldo
            self.waehrung = waehrung
            self.farbe = farbe
            self.stimmung = stimmung
        }
    }

    public struct Summe: Equatable, Sendable {
        public let waehrung: String
        public let betrag: Double
        public init(waehrung: String, betrag: Double) {
            self.waehrung = waehrung
            self.betrag = betrag
        }
    }

    public var konten: [Konto]
    /// Ältester Abrufzeitpunkt der gezeigten Konten: Der Stand wird nie frischer
    /// behauptet, als das älteste Konto ist.
    public var stand: Date?

    public init(konten: [Konto], stand: Date?) {
        self.konten = konten
        self.stand = stand
    }

    /// Summe **je Währung**, größte zuerst. 1.000 EUR + 1.000 USD sind nicht 2.000 EUR.
    public var summen: [Summe] {
        var je: [String: Double] = [:]
        var reihenfolge: [String] = []
        for k in konten {
            if je[k.waehrung] == nil { reihenfolge.append(k.waehrung) }
            je[k.waehrung, default: 0] += k.saldo
        }
        return reihenfolge
            .map { Summe(waehrung: $0, betrag: je[$0] ?? 0) }
            .sorted { abs($0.betrag) > abs($1.betrag) }
    }
}

public enum WidgetDaten {

    /// Team-Präfix statt `group.`: Mit Developer ID braucht das kein Provisioning-Profil
    /// und löst keine Rückfrage aus (gemessen am 15.12.2026). Ad hoc signiert verweigert
    /// macOS den Zugriff, Entwicklungsbauten brauchen also die Developer-ID-Signatur.
    public static let gruppe = "FTJLR8JRNS.tech.yaxi.simplebanking"
    /// `kind` des Widgets.
    public static let art = "Kontostand"
    static let dateiname = "kontostand.json"

    public static func dateiURL() -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: gruppe)?
            .appendingPathComponent(dateiname)
    }

    /// `dunkel`: das einfarbige Zeichen für den Dunkelmodus, sonst das Farblogo.
    public static func logoURL(_ name: String, dunkel: Bool) -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: gruppe)?
            .appendingPathComponent(dunkel ? "dunkel-" + name : name)
    }

    private static var kodierer: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = .sortedKeys
        return e
    }

    public static func lesen(von url: URL? = dateiURL()) -> WidgetSchnappschuss? {
        guard let url, let daten = try? Data(contentsOf: url) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(WidgetSchnappschuss.self, from: daten)
    }

    public static func schreiben(_ s: WidgetSchnappschuss, nach url: URL? = dateiURL()) throws {
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try kodierer.encode(s).write(to: url, options: .atomic)
    }

    public static func loeschen(url: URL? = dateiURL()) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
