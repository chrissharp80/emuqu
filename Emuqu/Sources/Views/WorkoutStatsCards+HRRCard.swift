// The heart-rate-recovery card: the 1- and 2-minute drops, the reference
// they are measured from, their grading and narrative.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension WorkoutStatsCards {
    /// Heart-rate recovery, a card of its own rather than part of the
    /// "Physiology" group below. HRR is one of the signature
    /// numbers for post-workout autonomic recovery (12+ bpm drop in the first
    /// minute = healthy parasympathetic reactivation).
    ///
    /// Capture UX: the backing task runs for up to 120 s after Stop. Rather
    /// than an opaque spinner, the
    /// header shows a live `MM:SS remaining` countdown and the HR at Stop is
    /// rendered inline so the user can sanity-check the drop once numbers
    /// arrive. While this process's capture is running the whole card is
    /// redrawn once a second for the countdown; it leaves the capturing state
    /// when the recorder sets the capture's terminal state
    /// (`WorkoutLifecycle.hrrCaptures`), not on a timer, and the countdown is
    /// replaced by the usual summary chip.
    @ViewBuilder
    var hrrCard: some View {
        if case .capturing = hrrCardState {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                hrrCardBody(now: ctx.date)
            }
        } else {
            hrrCardBody(now: Date())
        }
    }

    private func hrrCardBody(now: Date) -> some View {
        let hrrSamples = hrrReadings
        let state = hrrCardState
        let captureFinished = state.isFinished
        return VStack(alignment: .leading, spacing: 10) {
            hrrCardHeader(
                captureFinished: captureFinished,
                captureFailed: captureFinished && (hrrSamples?.isEmpty ?? true),
                readingChip: hrrSamples.flatMap { hrrReadingChip($0) },
                now: now
            )
            hrrReferenceRow
            hrrValueRow(hrrSamples, captureFinished: captureFinished)
            hrrNarrativeBlock(hrrSamples, state: state)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
    }

    /// Morning-parity header.
    private func hrrCardHeader(
        captureFinished: Bool,
        captureFailed: Bool,
        readingChip: (text: String, color: Color)?,
        now: Date
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "heart.text.square.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.fitnessAccent)
                .accessibilityHidden(true)
            Text(String(localized: "HEART RATE RECOVERY", bundle: LanguageManager.appBundle))
                .font(.caption.weight(.bold))
                .tracking(1.2)
                .foregroundStyle(AppTheme.textTertiary)
            Spacer()
            hrrStatusChip(
                captureFinished: captureFinished,
                captureFailed: captureFailed,
                readingChip: readingChip,
                now: now
            )
        }
    }

    /// Heart rate at the moment of Stop: the last per-second sample with HR,
    /// if it falls in the final `hrAtStopWindowSec` of the recording.
    /// Cole 1999's one-minute recovery (register `hrr-12bpm-band`) is the fall
    /// from HR at the end of exercise, not from the session's peak, so the
    /// card measures every drop from here.
    var hrAtStop: Int? {
        guard let samples = session.workoutMetadata?.samples,
              let lastOffset = samples.last?.offsetSec else { return nil }
        let tail = samples.last { $0.heartRate != nil && lastOffset - $0.offsetSec <= Self.hrAtStopWindowSec }
        guard let hr = tail?.heartRate, hr > 0 else { return nil }
        return hr
    }

    /// How far before the last sample a heart rate still counts as "at Stop".
    static let hrAtStopWindowSec = 15

    /// The drop shown for one HRR reading. A reading measured from Stop is
    /// shown from HR at Stop as the per-second samples hold it: the stored
    /// `drop` is measured from the recorder's live HR at Stop
    /// (`HRRCaptureService`), which can differ by a beat or two. Apple's own
    /// one-minute recovery value already uses the end of the workout as its
    /// reference, so it's shown as stored; so is any reading when the
    /// samples hold no HR at Stop, and any reading measured from the peak.
    func stopReferencedDrop(_ sample: HRRSample) -> Int {
        guard sample.measuredFrom == .stop else { return sample.shownDrop }
        guard sample.provenance != .healthKitComputed, let reference = hrAtStop else {
            return sample.drop
        }
        return reference - sample.hr
    }

    /// Whether this workout's recovery is shown from its peak: Settings asks
    /// for it and the workout kept its peak.
    var hrrMeasuredFromPeak: Bool {
        hrrReadings?.measuredFrom == .peak
    }

    /// The workout's HRR readings, shown from the reference Settings has now.
    var hrrReadings: [HRRSample]? {
        session.workoutMetadata?.hrrReadings(shownFrom: settingsManager.settings.hrrBaseline)
    }

    /// The heart rate the drops are measured from, so the user can
    /// sanity-check the drop numbers against their own sense of the effort:
    /// HR at Stop, or the peak the readings were measured from.
    private var hrrReference: (label: String, bpm: Int)? {
        if hrrMeasuredFromPeak, let peak = hrrReadings?.first?.referenceHR {
            return (String(localized: "Peak HR:", bundle: LanguageManager.appBundle), peak)
        }
        return hrAtStop.map { (String(localized: "HR at stop:", bundle: LanguageManager.appBundle), $0) }
    }

    @ViewBuilder
    private var hrrReferenceRow: some View {
        if let reference = hrrReference {
            HStack(spacing: 4) {
                Text(reference.label)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
                Text(String(localized: "\(reference.bpm) bpm", bundle: LanguageManager.appBundle))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// The 1- and 2-minute readings. Measured from Stop they are coloured by
    /// the conventional bands (12 / 8 bpm at one minute, 22 / 16 at two);
    /// measured from the peak no band applies (register
    /// `hrr-from-session-peak`), so they are not coloured. Nor is a 2-minute
    /// reading taken after the heart rate rose again (`roseAfterFirstMinute`).
    private func hrrValueRow(_ hrrSamples: [HRRSample]?, captureFinished: Bool) -> some View {
        let graded = !hrrMeasuredFromPeak
        return HStack(alignment: .lastTextBaseline, spacing: 24) {
            hrrValueBlock(
                label: LocalizedDuration.minutes(1),
                sample: hrrSamples?.bestAtOneMinute,
                bands: graded ? (good: 12, ok: 8) : nil,
                captureFinished: captureFinished,
                showsRate: false
            )
            hrrValueBlock(
                label: LocalizedDuration.minutes(2),
                sample: hrrSamples?.bestAtTwoMinutes,
                bands: graded && hrrSamples?.roseAfterFirstMinute != true ? (good: 22, ok: 16) : nil,
                captureFinished: captureFinished,
                showsRate: hrrSamples?.roseAfterFirstMinute == true
            )
        }
    }

    /// Morning cards always explain WHAT the number means. For HRR we interpret
    /// the 1-minute drop per clinical conventions (>12 bpm = strong vagal
    /// reactivation), and say so plainly while the window is still open or when
    /// the capture came back empty.
    @ViewBuilder
    private func hrrNarrativeBlock(_ hrrSamples: [HRRSample]?, state: HRRCardState) -> some View {
        if let samples = hrrSamples, let note = hrrRoseAgainNote(samples, bundle: LanguageManager.appBundle) {
            hrrNarrativeText(note)
        }
        if hrrSamples?.bestAtOneMinute != nil, hrrMeasuredFromPeak {
            hrrNarrativeText(Self.hrrFromPeakNarrative)
        } else if let drop = hrrSamples?.bestAtOneMinute.map(stopReferencedDrop) {
            hrrNarrativeText(Self.hrrNarrative(drop: drop))
        } else if !state.isFinished {
            hrrNarrativeText(String(localized: "Keep the strap on for about 2 minutes after Stop — your autonomic recovery rate is the HR drop at +1 min and +2 min. We'll fill this in automatically when the window closes.", bundle: LanguageManager.appBundle))
        } else if state == .healthUnanswered {
            hrrNarrativeText(String(localized: "Heart rate recovery wasn't captured: Apple Health didn't answer in the minutes after Stop.", bundle: LanguageManager.appBundle))
        } else if hrrSamples == nil || (hrrSamples?.isEmpty == true && hrAtStop == nil) {
            // With no heart rate at Stop the recorder does not run the
            // capture at all, so the strap is not blamed for the window after.
            hrrNarrativeText(String(localized: "Heart rate recovery wasn't captured for this workout.", bundle: LanguageManager.appBundle))
        } else if hrrSamples?.isEmpty == true {
            hrrNarrativeText(String(localized: "HRR couldn't be captured — the strap or Watch wasn't reporting HR in the 60–120 s after stop. Wear it for a couple of minutes next time.", bundle: LanguageManager.appBundle))
        }
    }

    /// The chip for a one-minute reading: its quality label ("strong" /
    /// "excellent") when measured from Stop, or "from peak", ungraded, when
    /// measured from the peak. Nil with no one-minute reading.
    func hrrReadingChip(_ samples: [HRRSample]) -> (text: String, color: Color)? {
        guard let one = samples.bestAtOneMinute else { return nil }
        guard one.measuredFrom == .stop else {
            return (String(localized: "from peak", bundle: LanguageManager.appBundle), AppTheme.textSecondary)
        }
        let drop = stopReferencedDrop(one)
        return (Self.hrrLabel(drop: drop), hrrColor(drop: drop, good: 12, ok: 8))
    }

    /// The quality word for a one-minute drop, graded against Cole 1999's
    /// 12 bpm convention.
    static func hrrLabel(drop: Int) -> String {
        if drop >= 18 { return String(localized: "excellent", bundle: LanguageManager.appBundle) }
        if drop >= 12 { return String(localized: "strong", bundle: LanguageManager.appBundle) }
        if drop >= 8 { return String(localized: "ok", bundle: LanguageManager.appBundle) }
        return String(localized: "slower", bundle: LanguageManager.appBundle)
    }

    static func hrrNarrative(drop: Int) -> String {
        if drop >= 18 {
            return String(localized: "A fast one-minute drop. Faster heart-rate recovery is associated with better aerobic fitness, though a single session says less than your own trend.", bundle: LanguageManager.appBundle)
        }
        if drop >= 12 {
            return String(localized: "At or above the 12 bpm convention for 1-minute recovery. Your own trend across sessions says more than one reading.", bundle: LanguageManager.appBundle)
        }
        if drop >= 8 {
            return String(localized: "Moderate HR drop. Consider whether you're accumulating fatigue; a well-recovered day typically shows > 12 bpm drop.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Slower-than-expected HR recovery. Can reflect fatigue, dehydration, heat, or a hard recent training block. Watch for trends.", bundle: LanguageManager.appBundle)
    }

    /// The reading of a workout measured from its peak. The bands above were
    /// set on the heart rate at Stop, so none is applied (register
    /// `hrr-from-session-peak`).
    static var hrrFromPeakNarrative: String {
        String(localized: "Measured from the highest heart rate of this workout, as set in Settings. The 12 bpm guideline is measured from the heart rate at Stop, so this drop is not graded against it. Compare it with your other workouts measured from peak.", bundle: LanguageManager.appBundle)
    }

    /// One HRR reading — big "N bpm" value on top with provenance underneath.
    /// Colour-codes against `bands` so glancing at the card conveys the
    /// recovery quality without the user reading the number; with no bands
    /// (measured from the peak) the number is shown plain.
    /// With no reading, the placeholder says "not yet" while the capture is
    /// open and "not captured" once it has finished or failed.
    func hrrValueBlock(
        label: String,
        sample: HRRSample?,
        bands: (good: Int, ok: Int)?,
        captureFinished: Bool,
        showsRate: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
            if let s = sample {
                hrrReading(s, bands: bands, showsRate: showsRate)
            } else {
                hrrPlaceholder(captureFinished: captureFinished)
            }
        }
    }

    /// The drop, or with `showsRate` the heart rate itself: a 2-minute
    /// reading taken after the heart rate rose again is no drop
    /// (`roseAfterFirstMinute`).
    private func hrrReading(_ s: HRRSample, bands: (good: Int, ok: Int)?, showsRate: Bool) -> some View {
        let drop = stopReferencedDrop(s)
        let color = bands.map { hrrColor(drop: drop, good: $0.good, ok: $0.ok) } ?? AppTheme.textPrimary
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("\(showsRate ? s.hr : drop)")
                    .scaledFont(size: 32, weight: .semibold)
                    .foregroundStyle(color)
                Text(String(localized: "bpm", bundle: LanguageManager.appBundle))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Text(Self.hrrProvenanceLabel(s.provenance))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private func hrrPlaceholder(captureFinished: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "—", bundle: LanguageManager.appBundle))
                .scaledFont(size: 32, weight: .semibold)
                .foregroundStyle(AppTheme.textTertiary)
            Text(captureFinished
                ? String(localized: "not captured", bundle: LanguageManager.appBundle)
                : String(localized: "not yet", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    func hrrColor(drop: Int, good: Int, ok: Int) -> Color {
        if drop >= good { return Color(red: 0.40, green: 0.80, blue: 0.55) }  // green
        if drop >= ok { return Color(red: 0.95, green: 0.80, blue: 0.30) }    // amber
        return Color(red: 0.95, green: 0.55, blue: 0.25)                       // orange
    }

    static func hrrProvenanceLabel(_ p: HRRSample.Provenance) -> String {
        switch p {
        case .strap: String(localized: "from strap", bundle: LanguageManager.appBundle)
        case .watchSamples: String(localized: "via Apple Watch", bundle: LanguageManager.appBundle)
        case .healthKitComputed: String(localized: "via Apple Health", bundle: LanguageManager.appBundle)
        }
    }
}

// MARK: - File-scope helpers
//
// Kept outside the view. Each touches none of the view's members —
// including its private statics — and calls nothing inside it. `private`
// at file scope is fileprivate, so every call site in this file resolves.

@MainActor
private func hrrNarrativeText(_ text: String) -> some View {
    Text(text)
        .font(.caption)
        .foregroundStyle(AppTheme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
}
