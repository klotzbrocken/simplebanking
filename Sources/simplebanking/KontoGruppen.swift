import Foundation

// MARK: - Kontogruppen in der Seitenleiste
//
// Gewünscht am 27.11.2026: Konten in der Seitenleiste gruppieren (etwa geschäftlich und
// privat), per Kontextmenü anlegen, ein- und ausklappen. Eine Gruppe ordnet nur die
// Anzeige; Abruf, Auswertungen und „Alle Konten" bleiben unberührt.

struct KontoGruppe: Codable, Equatable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    var slotIds: [String]
    var zu: Bool = false
}

/// Die reinen Regeln, ohne Speicher. Ein Konto steht in höchstens einer Gruppe; eine
/// leere Gruppe verschwindet.
enum KontoGruppenRegeln {

    static func anlegen(_ name: String, mit slotId: String, in gruppen: [KontoGruppe]) -> [KontoGruppe] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return gruppen }
        return aufraeumen(ohne(slotId, gruppen) + [KontoGruppe(name: name, slotIds: [slotId])])
    }

    static func verschieben(_ slotId: String, nach gruppeId: String, in gruppen: [KontoGruppe]) -> [KontoGruppe] {
        guard gruppen.contains(where: { $0.id == gruppeId }) else { return gruppen }
        var neu = ohne(slotId, gruppen)
        if let i = neu.firstIndex(where: { $0.id == gruppeId }) { neu[i].slotIds.append(slotId) }
        return aufraeumen(neu)
    }

    static func herausnehmen(_ slotId: String, aus gruppen: [KontoGruppe]) -> [KontoGruppe] {
        aufraeumen(ohne(slotId, gruppen))
    }

    static func umbenennen(_ gruppeId: String, in name: String, gruppen: [KontoGruppe]) -> [KontoGruppe] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return gruppen }
        return gruppen.map { $0.id == gruppeId ? KontoGruppe(id: $0.id, name: name, slotIds: $0.slotIds, zu: $0.zu) : $0 }
    }

    static func aufloesen(_ gruppeId: String, in gruppen: [KontoGruppe]) -> [KontoGruppe] {
        gruppen.filter { $0.id != gruppeId }
    }

    static func umschalten(_ gruppeId: String, in gruppen: [KontoGruppe]) -> [KontoGruppe] {
        gruppen.map { g in var g = g; if g.id == gruppeId { g.zu.toggle() }; return g }
    }

    /// Gelöschte Konten fallen heraus, leere Gruppen ebenso.
    static func bereinigt(_ gruppen: [KontoGruppe], gueltig: Set<String>) -> [KontoGruppe] {
        aufraeumen(gruppen.map { g in var g = g; g.slotIds = g.slotIds.filter(gueltig.contains); return g })
    }

    /// In welcher Gruppe steht dieses Konto?
    static func gruppe(von slotId: String, in gruppen: [KontoGruppe]) -> KontoGruppe? {
        gruppen.first { $0.slotIds.contains(slotId) }
    }

    /// Drag & Drop: `id` vor `ziel` setzen (`nil`: ans Ende).
    static func reihenfolge(_ ids: [String], verschiebe id: String, vor ziel: String?) -> [String] {
        guard id != ziel, ids.contains(id) else { return ids }
        var neu = ids.filter { $0 != id }
        if let ziel, let i = neu.firstIndex(of: ziel) { neu.insert(id, at: i) } else { neu.append(id) }
        return neu
    }

    /// Drag & Drop auf ein Konto: Das gezogene landet in dessen Gruppe (oder ohne
    /// Gruppe, wenn das Ziel keine hat).
    static func ablegen(_ id: String, bei ziel: String, in gruppen: [KontoGruppe]) -> [KontoGruppe] {
        guard id != ziel else { return gruppen }
        if let g = gruppe(von: ziel, in: gruppen) {
            return gruppe(von: id, in: gruppen)?.id == g.id ? gruppen : verschieben(id, nach: g.id, in: gruppen)
        }
        return herausnehmen(id, aus: gruppen)
    }

    private static func ohne(_ slotId: String, _ gruppen: [KontoGruppe]) -> [KontoGruppe] {
        gruppen.map { g in var g = g; g.slotIds.removeAll { $0 == slotId }; return g }
    }

    private static func aufraeumen(_ gruppen: [KontoGruppe]) -> [KontoGruppe] {
        gruppen.filter { !$0.slotIds.isEmpty }
    }
}

/// Die Gruppen, gespeichert in den Einstellungen.
@MainActor
final class KontoGruppenStore: ObservableObject {
    static let shared = KontoGruppenStore()
    static let schluessel = "kontoGruppen.v1"

    @Published private(set) var gruppen: [KontoGruppe]

    private init() {
        gruppen = UserDefaults.standard.data(forKey: Self.schluessel)
            .flatMap { try? JSONDecoder().decode([KontoGruppe].self, from: $0) } ?? []
    }

    func aendern(_ regel: ([KontoGruppe]) -> [KontoGruppe]) {
        gruppen = regel(gruppen)
        if let daten = try? JSONEncoder().encode(gruppen) {
            UserDefaults.standard.set(daten, forKey: Self.schluessel)
        }
    }
}
