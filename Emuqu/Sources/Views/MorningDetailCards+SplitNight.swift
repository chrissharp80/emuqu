// The split-night card: whether the sleep was really split, the merged
// segments with their unlink controls, and the awake gaps between them.

import Charts
import SwiftUI

extension MorningDetailCards {
    /// Split night indicator — only when BOTH conditions hold:
    ///   (1) ≥2 linked recording segments survive dedup/merge, and
    ///   (2) the actual sleep data (HealthKit or stored snapshot) shows
    ///       ≥2 sleep segments too.
    /// Recording-gap ≠ sleep-gap. Pause/resume of the strap or a second
    /// same-night recording produces linked sessions even though the user
    /// slept through without waking — reporting that as a "split night"
    /// is wrong.
    @ViewBuilder
    var splitNightSection: some View {
        if let segments = normalizedSplitNightSegments, segments.count > 1 {
            splitNightCard(segments: segments)
        }
    }

    /// The merged split-night segments, or nil when this wasn't a split night.
    private var normalizedSplitNightSegments: [LinkedSegmentInfo]? {
        guard let linked = linkedSegments, sleepWasActuallySplit else { return nil }
        let shown = vm.displaySession
        return ArchiveStore.normalizedSplitNightSegments(
            currentSessionId: shown.id,
            currentStartDate: shown.startDate,
            currentEndDate: shown.endDate ?? shown.startDate,
            linkedSegments: linked.filter { !removedSegmentIds.contains($0.id) }
        )
    }

    /// True when Apple Health says the *sleep* was split into multiple
    /// segments. Uses HealthKit's raw segment list as-is — if the Watch
    /// reported one continuous block, we show one. No gap-based
    /// re-derivation. Falls back to the session's stored sleep segments
    /// (frozen at acceptance) when the live snapshot isn't in hand, read from
    /// `displaySession` so a sleep refresh or re-analysis reload is honoured.
    var sleepWasActuallySplit: Bool {
        if let hk = vm.healthKitSleep, hk.segments.count > 1 {
            return true
        }
        if let stored = vm.displaySession.sleepSegments, stored.count > 1 {
            return true
        }
        return false
    }

    /// Compact card showing segment time ranges and gap duration for split-night recordings.
    func splitNightCard(segments: [LinkedSegmentInfo]) -> some View {
        let allSegments = segments.sorted { $0.startDate < $1.startDate }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.caption.bold())
                    .foregroundColor(AppTheme.primary)
                Text(String(localized: "Split Night — \(allSegments.count) segments", bundle: LanguageManager.appBundle))
                    .font(.caption.bold())
                    .foregroundColor(AppTheme.textPrimary)
            }
            ForEach(Array(allSegments.enumerated()), id: \.element.id) { idx, segment in
                segmentRow(segment, index: idx)
                gapRow(after: idx, in: allSegments)
            }
        }
        .padding(12)
        .background(AppTheme.primary.opacity(0.06))
        .cornerRadius(8)
    }

    /// One segment's clock range, with an unlink control on the linked ones
    /// (never on the session being viewed).
    private func segmentRow(_ segment: LinkedSegmentInfo, index idx: Int) -> some View {
        let timeStyle: Date.FormatStyle = .dateTime.hour().minute().locale(LanguageManager.appLocale)
        return HStack(spacing: 8) {
            Text(String(localized: "Segment \(idx + 1)", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundColor(AppTheme.textTertiary)
                .frame(width: 64, alignment: .leading)
            Text("\(segment.startDate.formatted(timeStyle)) – \(segment.endDate.formatted(timeStyle))")
                .font(.caption)
                .foregroundColor(AppTheme.textSecondary)
            Spacer()
            unlinkButton(for: segment)
        }
    }

    @ViewBuilder
    private func unlinkButton(for segment: LinkedSegmentInfo) -> some View {
        if segment.id != session.id, onUnlinkSegment != nil {
            Button {
                pendingUnlinkSegmentId = segment.id
                showingUnlinkConfirmation = true
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(AppTheme.textTertiary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            // It unlinks a segment; VoiceOver said "Close".
            .accessibilityLabel(String(localized: "Unlink segment", bundle: LanguageManager.appBundle))
            .buttonStyle(.plain)
        }
    }

    /// The awake gap between this segment and the next, when there is one.
    @ViewBuilder
    private func gapRow(after idx: Int, in allSegments: [LinkedSegmentInfo]) -> some View {
        if let gap = gapAfter(idx, in: allSegments) {
            HStack(spacing: 4) {
                Rectangle()
                    .fill(AppTheme.textTertiary.opacity(0.3))
                    .frame(width: 1, height: 12)
                    .padding(.leading, 30)
                Text(String(localized: "\(formatGapDuration(gap)) awake", bundle: LanguageManager.appBundle))
                    .font(.caption2)
                    .foregroundColor(AppTheme.textTertiary)
            }
        }
    }

    /// Seconds awake between one segment and the next, or nil at the last
    /// segment (or when the recordings abut).
    private func gapAfter(_ idx: Int, in allSegments: [LinkedSegmentInfo]) -> TimeInterval? {
        guard idx < allSegments.count - 1 else { return nil }
        let gap = allSegments[idx + 1].startDate.timeIntervalSince(allSegments[idx].endDate)
        return gap > 0 ? gap : nil
    }

    /// Format a time interval as "Xh Ym" or "Ym" for gap display.
    func formatGapDuration(_ interval: TimeInterval) -> String {
        LocalizedDuration.hoursMinutes(minutes: Int(interval / 60))
    }
}
