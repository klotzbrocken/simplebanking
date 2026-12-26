import SwiftUI

/// Wege, das Projekt zu unterstützen. Einmal hier, damit alle Knöpfe zum selben Ziel führen.
enum Unterstuetzen {
    static let kofi = URL(string: "https://ko-fi.com/N4N11K1NC")!
    static let github = URL(string: "https://github.com/klotzbrocken/simplebanking")!
}

/// Einstellungen → Unterstützen.
struct UnterstuetzenAnsicht: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "heart.fill")
                .font(.system(size: 32))
                .foregroundColor(.white)
                .frame(width: 80, height: 80)
                .background(Circle().fill(Color.themeAccent.gradient))
                .padding(.top, 20)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(L10n.t("Hilf simplebanking zu wachsen", "Help simplebanking grow"))
                    .font(ThemeFonts.heading(size: 18, weight: .bold))
                Text(L10n.t("simplebanking ist quelloffen und bis auf simplesend gratis. Wenn dir die App hilft, gib der Entwicklung einen Kaffee aus.",
                            "simplebanking is open source, and everything except simplesend is free. If the app helps you, buy its development a coffee."))
                    .font(ThemeFonts.body(size: 13))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
            }
            Link(destination: Unterstuetzen.kofi) {
                knopf(L10n.t("Über Ko-fi unterstützen", "Support on Ko-fi"), "cup.and.saucer.fill")
                    .foregroundColor(.white)
                    .background(Capsule().fill(Color.themeAccent))
            }
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "star.fill")
                    .font(.system(size: 17))
                    .foregroundColor(.yellow)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.yellow.opacity(0.18)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("Geld wird nie erwartet. Ein Stern auf GitHub hilft genauso: So entdecken mehr Menschen simplebanking.",
                                "Money is never expected. A star on GitHub helps just as much: it lets more people discover simplebanking."))
                        .font(ThemeFonts.body(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Link(destination: Unterstuetzen.github) {
                        knopf(L10n.t("Auf GitHub einen Stern geben", "Give it a star on GitHub"), "star.fill")
                            .foregroundColor(.primary)
                            .background(Capsule().fill(Color.primary.opacity(0.09)))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.settingsCard))
            Text(L10n.t("Danke, dass du hier bist. 🤍", "Thanks for being here. 🤍"))
                .font(ThemeFonts.body(size: 11))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func knopf(_ titel: String, _ symbol: String) -> some View {
        Label(titel, systemImage: symbol)
            .font(ThemeFonts.body(size: 13, weight: .semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Capsule())
    }
}
