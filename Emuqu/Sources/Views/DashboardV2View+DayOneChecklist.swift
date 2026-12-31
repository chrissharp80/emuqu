// The dashboard's first-day checklist: pair a device, connect Apple Health,
// take a first reading.

import SwiftUI

extension DashboardV2View {
    /// Day-1 dashboard state. Three-item checklist
    /// replaces chips / Today's Loop / Recent strip until the user has
    /// completed their first reading. Each row shows: glyph + title +
    /// subtle subtitle + state (✓ done / ◯ pending). Tap-to-act on each.
    @ViewBuilder
    var day1Checklist: some View {
        VStack(alignment: .leading, spacing: 12) {
            day1Header
            pairDeviceRow
            connectHealthRow
            firstReadingRow
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(AppTheme.cardBackground)
        )
    }

    @ViewBuilder
    private var day1Header: some View {
        Text(String(localized: "Get started", bundle: LanguageManager.appBundle))
            // Dynamic Type via @ScaledMetric.
            .font(.system(size: headingFontSize, weight: .semibold))
            .foregroundStyle(AppTheme.textPrimary)
        Text(String(localized: "Three quick steps to your first recovery score.", bundle: LanguageManager.appBundle))
            .font(.system(size: subheadingFontSize))
            .foregroundStyle(AppTheme.textSecondary)
            .padding(.bottom, 4)
    }

    private var pairDeviceRow: some View {
        let strapPaired = !collector.polarManager.knownDevices.isEmpty
        return day1Row(
            done: strapPaired,
            glyph: "antenna.radiowaves.left.and.right",
            title: String(localized: "Pair device", bundle: LanguageManager.appBundle),
            subtitle: strapPaired ? String(localized: "Paired", bundle: LanguageManager.appBundle) : String(localized: "Polar H10 or Verity Sense", bundle: LanguageManager.appBundle),
            // Pairing lives on the Record tab's sensor panel.
            action: { onStartRecording() }
        )
    }

    private var connectHealthRow: some View {
        // HealthKit never reveals whether read access was granted, only that
        // the prompt was shown; the subtitle says exactly that.
        let healthRequested = collector.healthKit.authorization.authorizationRequested
        return day1Row(
            done: healthRequested,
            glyph: "heart.text.square",
            title: String(localized: "Connect Apple Health", bundle: LanguageManager.appBundle),
            subtitle: healthRequested ? String(localized: "Access requested", bundle: LanguageManager.appBundle) : String(localized: "For sleep + vitals", bundle: LanguageManager.appBundle),
            action: {
                Task { await requestHealthAccess() }
            }
        )
    }

    /// Asks for Apple Health access. A failure is logged and shown as a toast
    /// rather than leaving the row unchecked with no word.
    private func requestHealthAccess() async {
        do {
            try await collector.healthKit.authorization.requestAuthorization()
        } catch {
            debugLog("[Dashboard] HK authorization request failed: \(error)", level: .warning)
            toast = ToastPayload(
                glyph: "exclamationmark.triangle",
                message: String(localized: "Apple Health authorization failed: \(error.localizedDescription)", bundle: LanguageManager.appBundle),
                tint: AppTheme.alert
            )
        }
    }

    private var firstReadingRow: some View {
        day1Row(
            done: false,
            glyph: "waveform.path.ecg",
            title: String(localized: "Take your first reading", bundle: LanguageManager.appBundle),
            subtitle: String(localized: "5-min spot check or overnight", bundle: LanguageManager.appBundle),
            action: { onStartRecording() }
        )
    }

    func day1Row(done: Bool, glyph: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { day1RowContent(done: done, glyph: glyph, title: title, subtitle: subtitle) }
            .buttonStyle(.plain)
            .disabled(done)
    }

    func day1RowContent(done: Bool, glyph: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .scaledFont(size: 22)
                .foregroundStyle(done ? AppTheme.wongOptimal : AppTheme.textTertiary)
            Image(systemName: glyph)
                .scaledFont(size: 16)
                .foregroundStyle(AppTheme.primary)
                .frame(width: 24)
            day1RowCaption(title: title, subtitle: subtitle)
            Spacer()
            day1RowChevron(done: done)
        }
    }

    @ViewBuilder
    func day1RowChevron(done: Bool) -> some View {
        if !done {
            Image(systemName: "chevron.forward")
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    /// Dynamic Type via @ScaledMetric.
    func day1RowCaption(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.system(size: rowTitleFontSize, weight: .medium))
                .foregroundStyle(AppTheme.textPrimary)
            Text(verbatim: subtitle)
                .font(.system(size: rowSubtitleFontSize))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }
}
