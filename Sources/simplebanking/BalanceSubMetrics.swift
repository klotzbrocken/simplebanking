import Foundation
import SwiftUI

/// „Ehrliche" Kontostand-Metriken unter dem großen Saldo:
/// • Wie viel bleibt bis zum Gehaltseingang (Saldo − erwartete Fixkosten)?
/// • Wie viel pro Tag steht dir davon zur Verfügung (÷ Resttage)?
///
/// Baut auf `LeftToPayCalculator.cycleEnd(...)` auf, damit der Zyklus konsistent
/// zum Rest der App definiert ist (Salary-Day + Toleranz).
struct BalanceSubMetrics: Equatable {
    let availableAmount: Double   // Saldo − leftToPay − Puffer (negativ nur ohne den Puffer)
    let daysUntilSalary: Int      // Tage bis Gehaltseingang, 0 = fällig und noch nicht da
    let dailyBudget: Double       // availableAmount / daysUntilSalary, abgerundet, 0 bei überfälligem Gehalt
    let salaryDayOfMonth: Int     // Tag-des-Monats des nächsten Gehaltseingangs
    let cycleEnd: Date            // konkretes Datum des Cycle-Ends, fürs Compact-Format im Flyout
    let state: State

    /// Das Gehalt ist fällig und noch nicht da.
    var wartet: Bool { state != .unknown && daysUntilSalary == 0 }

    enum State: Equatable {
        case normal         // availableAmount >= 0
        case overdrawn      // availableAmount < 0
        case unknown        // balance ODER leftToPay fehlen → Fallback auf Classic-Subtitle
    }

    /// - Parameters:
    ///   - balance: aktueller Kontostand (nil ⇒ .unknown)
    ///   - leftToPay: erwartete Fixkosten bis Gehaltseingang
    ///     (nil ⇒ .unknown — wichtig: ein nicht-berechneter Wert darf NICHT still als 0
    ///     interpretiert werden, sonst zeigt die App eine zu optimistische „verfügbare" Zahl)
    ///   - salaryDay: `BankSlotSettings.effectiveSalaryDay` (1/15/custom)
    ///   - toleranceBefore: `BankSlotSettings.salaryDayToleranceBefore` (0 oder 4)
    ///   - toleranceAfter:  `BankSlotSettings.salaryDayToleranceAfter` (0 oder 1)
    ///   - puffer: soll auf dem Konto bleiben. Er macht den freien Betrag kleiner, aber nie „überzogen".
    ///   - today: injectable für Tests
    static func compute(
        balance: Double?,
        leftToPay: Double?,
        salaryDay: Int,
        toleranceBefore: Int,
        toleranceAfter: Int,
        puffer: Double = 0,
        today: Date = Date(),
        cycleEndOverride: Date? = nil
    ) -> BalanceSubMetrics {
        guard let balance, let ltp = leftToPay else {
            return BalanceSubMetrics(availableAmount: 0, daysUntilSalary: 0,
                                     dailyBudget: 0, salaryDayOfMonth: salaryDay,
                                     cycleEnd: today, state: .unknown)
        }

        let available = balance - ltp

        // Wenn der Aufrufer das Zyklusende kennt (gleiche Berechnung wie leftToPay),
        // dieses verwenden — sonst aus Gehaltstag + Toleranz herleiten.
        let cycleEnd = cycleEndOverride ?? LeftToPayCalculator.cycleEnd(
            salaryDay: salaryDay,
            toleranceBefore: toleranceBefore,
            toleranceAfter: toleranceAfter,
            today: today)
        let cal = Calendar.current
        // Ein überfälliges Gehalt liegt in der Vergangenheit (`Faelligkeit.gehalt`).
        let tage = max(cal.tage(von: today, bis: cycleEnd), 0)

        // Der angezeigte Tag ist immer der NOMINALE Gehaltstag, nicht das cycleEnd-Datum.
        // cycleEnd hat `+toleranceAfter` schon eingerechnet — würden wir das Day-Component
        // nehmen, käme bei salaryDay=15, toleranceAfter=1 fälschlicherweise „bis zum 16."
        // in der Anzeige. Der User hat „15." eingestellt, „15." soll er sehen.
        let salaryDom = salaryDay

        if available < 0 {
            return BalanceSubMetrics(availableAmount: available, daysUntilSalary: tage,
                                     dailyBudget: 0, salaryDayOfMonth: salaryDom,
                                     cycleEnd: cycleEnd, state: .overdrawn)
        }

        let frei = max(0, available - puffer), daily = Faelligkeit.proTag(frei, tage)
        return BalanceSubMetrics(availableAmount: frei, daysUntilSalary: tage,
                                 dailyBudget: daily, salaryDayOfMonth: salaryDom,
                                 cycleEnd: cycleEnd, state: .normal)
    }
}

// MARK: - View

struct BalanceSubMetricsLabel: View {
    let metrics: BalanceSubMetrics
    /// `true` = nur die Tages-Budget-Zeile („€ Z/Tag frei") zeigen, ohne „bis zum X.".
    /// Overdrawn-Warnung bleibt unverändert (kritisch), `.unknown` rendert nichts.
    /// Fehlt das Gehalt noch, gibt es keinen Betrag pro Tag, dann steht hier der ganze.
    var dayOnly: Bool = false
    /// `true` = Kompakt-Format für schmale Container (z.B. 348-px-Flyout): „1.234 € bis 15.05."
    /// statt „1.234 € frei bis zum 15.". Der breite Transactions-Panel nutzt weiter das
    /// längere Format.
    var compact: Bool = false

    private static let eurNoDecimals: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.locale = Locale(identifier: "de_DE")
        f.currencyCode = "EUR"
        f.maximumFractionDigits = 0
        return f
    }()

    private nonisolated static let shortDateDE: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "dd.MM."
        return f
    }()

    private nonisolated static let shortDateEN: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "M/d"
        return f
    }()

    private func euro(_ amount: Double) -> String {
        Self.eurNoDecimals.string(from: NSNumber(value: amount.rounded())) ?? "\(Int(amount.rounded())) €"
    }

    private func shortCycleEnd() -> String {
        // Am 26. „bis 25.11." zu lesen hieße, der Termin sei verpasst.
        metrics.wartet ? L10n.t("Geldeingang", "income") : Self.kurzdatum(metrics.cycleEnd)
    }

    /// „24.11.“ oder „11/24“. Konsistent mit `L10n.t`: respektiert User-Override in den Settings (`appLanguage`)
    /// statt nur `Locale.current.language` zu lesen — sonst zeigt der Flyout das US-Format
    /// „05/15", obwohl die App-Strings auf DE stehen.
    nonisolated static func kurzdatum(_ d: Date) -> String {
        (AppLanguage.resolved() == .de ? shortDateDE : shortDateEN).string(from: d)
    }

    /// „X € frei bis zum 15.". Liegt das Zyklusende NICHT im aktuellen Monat
    /// (Gehalt kam → neuer Zyklus → Folgemonat greift), wird der Monat numerisch
    /// ergänzt: „X € frei bis 15.08.". Der ausgeschriebene Monatsname wurde
    /// im Panel abgeschnitten — das Kurzdatum passt immer.
    /// „Frei" heißt der Betrag überall. „Verfügbar" ist der Stand ohne Vorgemerktes, wie ihn die Bank zeigt.
    func untilText() -> String {
        let cal = Calendar.current
        let amount = euro(metrics.availableAmount)
        let day = cal.component(.day, from: metrics.cycleEnd)
        let isDE = AppLanguage.resolved() == .de
        let sameMonth = cal.isDate(metrics.cycleEnd, equalTo: Date(), toGranularity: .month)
        if isDE, sameMonth, !metrics.wartet { return "\(amount) frei bis zum \(day)." }
        let short = shortCycleEnd()
        return isDE ? "\(amount) frei bis \(short)" : "\(amount) free until \(short)"
    }

    func normalText() -> String {
        if dayOnly, !metrics.wartet {
            let amount = euro(metrics.dailyBudget.rounded(.down))
            return L10n.t("\(amount)/Tag frei", "\(amount)/day free")
        }
        guard compact else { return untilText() }
        let amount = euro(metrics.availableAmount)
        return L10n.t("\(amount) bis \(shortCycleEnd())", "\(amount) until \(shortCycleEnd())")
    }

    func overdrawnText() -> String {
        // Kurzdatum mit Monat: beim überzogenen Konto liegt der Gehaltstag praktisch
        // immer im Folgemonat — „bis 1." wäre mehrdeutig, „01.08." ist eindeutig UND kurz.
        let amount = euro(-metrics.availableAmount)
        let until = shortCycleEnd()
        // Nicht „überzogen": Das ist ein Konto im Minus. Hier fehlt das Geld erst nach den festen Posten.
        return L10n.t("Es fehlen \(amount) bis \(until)", "\(amount) short until \(until)")
    }

    // Bei aktivem Theme trägt der Untertitel Theme-Schrift und -Farbe. BTX setzt die
    // Verfügbarkeits-Zeile grün (Leitfarbe „verfügbar" der Originalseiten), die
    // Dispo-Warnung bleibt rot — beides über die Theme-Betragsfarben.
    // Lo-Fi (BTX): Raster-Typografie + Signalfarben. Farb-Themes behalten die
    // Default-Metriken (13 pt, Sekundärgrau) — nur die Schriftfamilie folgt dem Theme.
    private var themed: Bool { !ThemeManager.shared.currentTheme.isDefault }
    private var lofi: Bool { themed && ThemeChrome.lofi }

    private var normalFont: Font {
        lofi ? ThemeFonts.flyoutBody(size: 16)
             : themed ? ThemeFonts.flyoutBody(size: 13)
                      : .system(size: 13, weight: .regular)
    }
    private var normalColor: Color {
        themed ? .themedIncome : Color(NSColor.secondaryLabelColor)
    }
    private var textCase: Text.Case? { ThemeChrome.textCase }

    var body: some View {
        switch metrics.state {
        case .overdrawn:
            Text(overdrawnText())
            .font(normalFont)
            .textCase(textCase)
            .foregroundColor(themed ? .themedExpense : .sbRedStrong)
            .lineLimit(1)

        case .normal:
            Text(normalText())
                .font(normalFont)
                .textCase(textCase)
                .foregroundColor(normalColor)
                .lineLimit(1)
                .truncationMode(.tail)

        case .unknown:
            EmptyView()
        }
    }
}
