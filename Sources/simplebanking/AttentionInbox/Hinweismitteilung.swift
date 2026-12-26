import Foundation
import UserNotifications

/// Käufe, für die der Nutzer Geld zurück erwartet, mit dem Zeitpunkt der Vormerkung. Kommt das Geld
/// (`Hinweisregeln.gutschrift`), schließt sich der Punkt von selbst.
enum Erstattungswunsch {
    private static let speicher = "erstattungErwartet"

    /// Je Buchung `slotId|txID`.
    static var alle: [String: Double] { UserDefaults.standard.dictionary(forKey: speicher) as? [String: Double] ?? [:] }

    static func schluessel(_ tx: TransactionsResponse.Transaction) -> String {
        "\(tx.slotId ?? TransactionsDatabase.activeSlotId)|\(tx.anreicherungsSchluessel)"
    }

    static func setze(_ tx: TransactionsResponse.Transaction, _ erwartet: Bool, jetzt: Date = Date()) {
        // Nach einem Jahr kommt nichts mehr.
        var neu = alle.filter { $0.value > jetzt.timeIntervalSinceReferenceDate - 400 * 86400 }
        neu[schluessel(tx)] = erwartet ? jetzt.timeIntervalSinceReferenceDate : nil
        UserDefaults.standard.set(neu, forKey: speicher)
    }

    /// Ab diesem Tag erinnert die App.
    static func erinnern(_ vorgemerkt: Double) -> Date {
        Calendar.current.date(byAdding: .day, value: Hinweisregeln.erstattungstage, to: Date(timeIntervalSinceReferenceDate: vorgemerkt)) ?? .distantFuture
    }
}

/// Hinweise als Mitteilung: höchstens eine am Tag, jede Lage nur einmal und nur, solange sie neu ist.
enum Hinweismitteilung {
    static let schalter = "hinweisMitteilungen", kennung = "hinweis-"
    private static let speicherGemeldet = "hinweisMitteilungen.gemeldet", speicherKnapp = "hinweisMitteilungen.knappSeit"

    private static func stand(_ schluessel: String) -> [String: Double] { UserDefaults.standard.dictionary(forKey: schluessel) as? [String: Double] ?? [:] }

    /// Seit wann das Geld auf einem Konto voraussichtlich nicht reicht, 0 heißt: Es reicht.
    static var knappSeit: [String: Double] { stand(speicherKnapp) }

    /// Gemeldet wird nur der Wechsel. War es beim ersten Blick schon knapp, bleibt es still.
    static func knappSeit(_ bisher: Double?, knapp: Bool, jetzt: Date) -> Double {
        knapp ? bisher.map { $0 > 0 ? $0 : jetzt.timeIntervalSinceReferenceDate } ?? 1 : 0
    }

    static func naechste(_ karten: [AttentionCard], gemeldet: [String: Double], jetzt: Date) -> AttentionCard? {
        let heute = Calendar.current.startOfDay(for: jetzt).timeIntervalSinceReferenceDate, ab = jetzt.addingTimeInterval(-14 * 86400)
        guard !gemeldet.values.contains(where: { $0 >= heute }) else { return nil }
        return karten.filter { k in k.seit.map { $0 >= ab } == true && gemeldet[k.snoozeKey] == nil }.min { $0.priority < $1.priority }
    }

    /// Nach jedem Abruf. Fragt nie nach der Erlaubnis: Ohne sie bleibt der Hinweis in der Liste.
    @MainActor
    static func melden(_ aufgaben: [AttentionCard], lagen: [String: Reichweite.Lage], konten: [String: String], jetzt: Date = Date()) {
        let d = UserDefaults.standard
        var knapp = knappSeit
        for (slot, lage) in lagen {
            // Ohne Urteil bleibt offen, ob sich etwas geändert hat.
            guard let v = lage.vorschau else { continue }
            knapp[slot] = knappSeit(knapp[slot], knapp: v.urteil == .reichtNicht, jetzt: jetzt)
        }
        d.set(knapp, forKey: speicherKnapp)
        guard d.object(forKey: "attentionInboxEnabled") as? Bool ?? true, d.object(forKey: schalter) as? Bool ?? true else { return }
        let stumm = AttentionSnooze.gueltige(stand(AttentionSnooze.storageKey), jetzt: jetzt)
        let karten = aufgaben + lagen.compactMap { slot, lage in
            AttentionInboxDetector.geldKnapp(lage, slot: slot, konto: konten.count > 1 ? konten[slot] : nil, seit: knapp[slot])
        }
        let gemeldet = stand(speicherGemeldet)
        guard let karte = naechste(karten.filter { !stumm.contains($0.snoozeKey) }, gemeldet: gemeldet, jetzt: jetzt) else { return }
        let inhalt = UNMutableNotificationContent()
        (inhalt.title, inhalt.body, inhalt.sound) = (karte.title, karte.body, .default)
        let anfrage = UNNotificationRequest(identifier: kennung + karte.snoozeKey, content: inhalt, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            do {
                try await center.add(anfrage)
                // Ein Jahr lang nicht noch einmal.
                d.set(gemeldet.filter { $0.value > jetzt.timeIntervalSinceReferenceDate - 400 * 86400 }
                    .merging([karte.snoozeKey: jetzt.timeIntervalSinceReferenceDate]) { $1 }, forKey: speicherGemeldet)
            } catch {
                AppLogger.log("Hinweis-Mitteilung: \(error.localizedDescription)", category: "Notif", level: "WARN")
            }
        }
    }
}
