import SwiftUI

/// The dashboard's one-line Training Readiness: the bolt, the word
/// "Readiness", a thin bar over the card's four zones with a marker at the
/// value, and the value with its word in the band's color. The full card
/// stays on the morning report.
struct ReadinessStrip: View {
    /// Readiness, 0-10.
    let readiness: Double
    /// The word the advice gate gives ("Ready", "Moderate", ...).
    let word: String
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            label
            ReadinessStripBar(share: min(max(readiness / 10, 0), 1))
                .frame(height: 6)
            value
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14).fill(AppTheme.cardBackground))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Training readiness: \(Self.formatted(readiness)) out of 10, \(word)", bundle: LanguageManager.appBundle))
    }

    private var label: some View {
        HStack(spacing: 5) {
            Image(systemName: "bolt.fill")
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(tint)
            Text(String(localized: "Readiness", bundle: LanguageManager.appBundle))
                .scaledFont(size: 13, weight: .medium)
                .foregroundStyle(AppTheme.textTertiary)
                .lineLimit(1)
        }
        .fixedSize()
    }

    private var value: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(verbatim: Self.formatted(readiness))
                .scaledFont(size: 16, weight: .semibold, design: .rounded, monospacedDigit: true)
                .foregroundStyle(tint)
            Text(verbatim: word)
                .scaledFont(size: 13, weight: .semibold)
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .fixedSize()
    }

    static func formatted(_ readiness: Double) -> String {
        String(format: "%.1f", locale: LanguageManager.appLocale, readiness)
    }
}

/// The strip's bar: the card's zones, faded, and a marker at `share` of the
/// width.
struct ReadinessStripBar: View {
    let share: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                zones(width: geo.size.width)
                marker.offset(x: geo.size.width * share - 5)
            }
        }
    }

    private func zones(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(TrainingReadinessCard.zoneShares.indices, id: \.self) { index in
                Rectangle()
                    .fill(TrainingReadinessCard.zoneColors[index].opacity(0.45))
                    .frame(width: width * TrainingReadinessCard.zoneShares[index])
            }
        }
        .clipShape(Capsule())
    }

    private var marker: some View {
        Circle()
            .fill(.white)
            .frame(width: 10, height: 10)
            .shadow(color: .black.opacity(0.2), radius: 1.5, y: 0.5)
    }
}
