import Foundation
import os

/// Ein Eintrag der Einstellungen, nach dem für jede Buchung gefragt wird. Entschlüsselt wird er nur, wenn er sich geändert hat.
final class Einstellungsstand<Wert: Sendable>: Sendable {
    private let stand: OSAllocatedUnfairLock<(daten: Data?, wert: Wert)>
    private let lies: @Sendable (Data?) -> Wert

    init(_ lies: @escaping @Sendable (Data?) -> Wert) {
        self.lies = lies
        stand = .init(initialState: (nil, lies(nil)))
    }

    func wert(_ daten: Data?) -> Wert {
        stand.withLock {
            if $0.daten != daten { $0 = (daten, lies(daten)) }
            return $0.wert
        }
    }
}
