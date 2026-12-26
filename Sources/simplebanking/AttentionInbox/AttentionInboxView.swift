import SwiftUI

// MARK: - Attention Inbox Sheet

struct AttentionInboxView: View {
    let cards: [AttentionCard]
    var onViewTransaction: ((String) -> Void)? = nil
    var onMarkAllRead: (() -> Void)? = nil
    /// Öffnet sich über der Karte `unknownMerchants`.
    var runde: Fragerundenblatt? = nil
    /// Eine einzelne Karte so viele Tage nicht mehr zeigen.
    var onRuhe: ((AttentionCard, Int) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var fragt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(alignment: .center) {
                Image(systemName: cards.isEmpty ? "bell" : "bell.badge.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(cards.isEmpty ? .secondary : .orange)
                Text(L10n.t("Braucht Aufmerksamkeit", "Attention Inbox"))
                    .font(.headline)
                Spacer()
                if !cards.isEmpty {
                    Button("Gelesen") {
                        onMarkAllRead?()
                        dismiss()
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()

            if cards.isEmpty {
                // Leerer Zustand — positives Ergebnis
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 42))
                        .foregroundColor(.sbGreenStrong)
                    Text("Heute nichts Auffälliges")
                        .font(.headline)
                    Text("Alle Umsätze sehen normal aus.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(cards) { card in
                            AttentionCardView(card: card, onRuhe: { onRuhe?(card, $0) }) {
                                if card.type == .unknownMerchants {
                                    fragt = true
                                } else if let txId = card.relatedTxId {
                                    onViewTransaction?(txId)
                                    dismiss()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
            }
        }
        .frame(width: 440, height: 520)
        .background(Color.panelBackground)
        .sheet(isPresented: $fragt) { runde }
    }
}

// MARK: - Single Card

private struct AttentionCardView: View {
    let card: AttentionCard
    let onRuhe: (Int) -> Void
    let onAction: () -> Void

    private var accentColor: Color {
        switch card.priority {
        case 1: return .red
        case 2: return .orange
        default: return .blue
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: card.type.iconName)
                .font(.system(size: 22))
                .foregroundColor(accentColor)
                .frame(width: 30, alignment: .center)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                Text(card.title)
                    .font(.body)
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)

                Text(card.body)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(card.detail)
                    .font(.footnote.monospacedDigit())
                    .foregroundColor(.secondary.opacity(0.8))
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 8) {
                if card.relatedTxId != nil || card.type == .unknownMerchants {
                    Button(card.type == .unknownMerchants ? L10n.t("Einordnen", "Sort") : "Ansehen", action: onAction)
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Menu {
                    Button(L10n.t("In einer Woche wieder", "Again in a week")) { onRuhe(7) }
                    Button(L10n.t("Nicht mehr zeigen", "Don't show again")) { onRuhe(400) }
                } label: {
                    Image(systemName: "bell.slash")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .foregroundColor(.secondary)
                .help(L10n.t("Diesen Hinweis stumm schalten", "Mute this hint"))
                .accessibilityLabel(Text(L10n.t("Diesen Hinweis stumm schalten", "Mute this hint")))
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(accentColor.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(accentColor.opacity(0.15), lineWidth: 1)
        )
    }
}
