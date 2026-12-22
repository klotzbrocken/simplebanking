import Foundation

/// Was eine Überweisung mit dem Konto macht, alles in Cent (Lastenheft simplesend 8.2 und 8.3).
/// Dieselbe Rechnung wie `Spielraum` in der iPhone-App, damit beide Apps dieselbe Warnung zeigen.
/// shortcut: Gebühren und Tageslimits der Bank fehlen, der Dienst nennt beides nicht vorab.
struct Spielraum: Equatable {
    /// Der eigene Stand, so wie die Kontozeile ihn zeigt.
    let stand: Int
    /// Vereinbarter Dispo und persönlicher Puffer, beide ≥ 0.
    let dispo: Int
    let puffer: Int

    enum Lage: Equatable {
        case gut
        /// Um so viel unter dem Puffer.
        case unterPuffer(Int)
        case nutztDispo(Int)
        /// `guthaben`: Es gibt keinen Dispo.
        case ueber(Int, guthaben: Bool)
    }

    func danach(_ betrag: Int) -> Int { stand - betrag }

    func lage(_ betrag: Int) -> Lage {
        let z = danach(betrag)
        if z < -dispo { return .ueber(-dispo - z, guthaben: dispo == 0) }
        if z < 0 { return .nutztDispo(-z) }
        return z < puffer ? .unterPuffer(puffer - z) : .gut
    }

    var ohnePuffer: Int { max(0, stand - puffer) }
    var bisLimit: Int { max(0, stand + dispo) }

    static func hinweis(_ l: Lage, euro: (Int) -> String) -> String? {
        switch l {
        case .gut: nil
        case .unterPuffer(let c): L10n.t("\(euro(c)) unter deinem Puffer.", "\(euro(c)) below your buffer.")
        case .nutztDispo(let c): L10n.t("Du nutzt danach \(euro(c)) Dispo. Es können Zinsen anfallen.",
                                        "You'll use \(euro(c)) of your overdraft. Interest may apply.")
        case .ueber(let c, let guthaben):
            guthaben ? L10n.t("\(euro(c)) über deinem Guthaben.", "\(euro(c)) over your balance.")
                     : L10n.t("\(euro(c)) über deinem Dispolimit.", "\(euro(c)) over your overdraft limit.")
        }
    }

    /// Euro als Cent, ohne Umweg über `Double`.
    static func cent(_ euro: Decimal) -> Int {
        var c = euro * 100, r = Decimal()
        NSDecimalRound(&r, &c, 0, .plain)
        return NSDecimalNumber(decimal: r).intValue
    }
}
