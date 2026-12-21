// The dashboard's score-changed-while-away banner: which scores changed, the
// caption and reason it shows, and its dismiss button.

import SwiftUI

extension DashboardV2View {
    @ViewBuilder
    func scoreChangedBanner(_ change: PendingScoreChange.Entry, shown: ShownScoreChange) -> some View {
        let delta = change.newScore - change.priorScore
        let tint: Color = delta >= 0 ? AppTheme.primary : .orange
        HStack(spacing: 12) {
            Image(systemName: delta >= 0 ? "arrow.up.right" : "arrow.down.right")
                .scaledFont(size: 16, weight: .semibold)
                .foregroundStyle(tint)
            scoreChangeCaption(change, shown: shown)
            Spacer()
            dismissScoreChangeButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .modifier(ScoreBannerChrome(tint: tint, opaque: reduceTransparency))
    }

    /// Reduce Transparency: fall back to the solid card background
    /// so the translucent tint wash doesn't compromise legibility for users who
    /// need opaque surfaces.
    struct ScoreBannerChrome: ViewModifier {
        let tint: Color
        let opaque: Bool

        func body(content: Content) -> some View {
            content
                .background(
                    opaque ? AppTheme.cardBackground : tint.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(tint.opacity(0.25), lineWidth: 1)
                )
        }
    }

    /// The two scores a score-changed banner shows.
    struct ShownScoreChange {
        let prior: Int
        let new: Int
    }

    /// The stored scores are on the 0–10 scale; the ring shows ×10, so the
    /// banner does too ("67 → 74", not "7 → 7"). Nil when either score is not
    /// a finite number: no banner is shown for it.
    static func shownScores(_ change: PendingScoreChange.Entry) -> ShownScoreChange? {
        guard let prior = ScoreVerdict.shownScore(change.priorScore * 10),
              let new = ScoreVerdict.shownScore(change.newScore * 10) else { return nil }
        return ShownScoreChange(prior: prior, new: new)
    }

    func scoreChangeCaption(_ change: PendingScoreChange.Entry, shown: ShownScoreChange) -> some View {
        let priorInt = shown.prior
        let newInt = shown.new
        return VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "\(Self.scoreChangeReason(change.reason)) — score updated", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Text("\(priorInt) → \(newInt)")
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    static func scoreChangeReason(_ reason: String) -> String {
        switch reason {
        case "sleep": return String(localized: "Sleep data finished syncing", bundle: LanguageManager.appBundle)
        case "training": return String(localized: "Training context refreshed", bundle: LanguageManager.appBundle)
        default: return String(localized: "New data arrived", bundle: LanguageManager.appBundle)
        }
    }

    /// 44pt min tap target + VoiceOver label for the icon-only
    /// dismiss button.
    var dismissScoreChangeButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                pendingScoreChange = nil
            }
            PendingScoreChange.clear()
        } label: {
            Image(systemName: "xmark")
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(AppTheme.textSecondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(String(localized: "Dismiss", bundle: LanguageManager.appBundle)))
    }
}
