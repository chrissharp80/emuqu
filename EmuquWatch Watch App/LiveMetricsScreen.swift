// The Watch's live workout page: the heart rate, pace, time, alpha1, distance
// and elevation grid, the paused banner and the connection state.

import SwiftUI
import WatchKit

/// Dense glanceable layout. Users shouldn't need the AI to say "HR 152,
/// 78% of max, pace 5:12" when they can look at the wrist and see it.
/// Order is deliberate: HR + zone on top, then pace + elapsed, then
/// α1 / band / distance / elevation. Paused state dims + overlays a
/// banner so the user knows the clock is stopped.
struct LiveMetricsScreen: View {
    var sessionManager: WatchSessionManager
    var workoutManager: WatchWorkoutManager
    /// Wrist down with the display on: the secondary rows and the filled
    /// note backgrounds dim, as Apple asks for reduced luminance; the heart
    /// rate stays bright.
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    /// The grid only while a workout records: before the first one, and after
    /// one ends, it would show nothing live or the finished workout's numbers.
    /// A workout the Watch ended without the iPhone (`endedWithoutPhone`) is
    /// still recording as far as the iPhone last said, but its numbers have
    /// stopped, so the screen says what happened instead of freezing on them.
    var body: some View {
        Group {
            if sessionManager.isRecording, workoutManager.endedWithoutPhone {
                endedOnWatchView
            } else if sessionManager.isRecording {
                metrics
            } else {
                connectionStatusView
            }
        }
        .padding(6)
    }

    private var endedOnWatchView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "iphone.slash")
                    .foregroundStyle(.orange)
                Text(String(localized: "Ended on Watch. Open Emuqu on your iPhone to finish the workout."))
                    .font(.caption.weight(.medium))
            }
            Text(sessionManager.statusLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            Spacer(minLength: 0)
        }
    }

    /// Paused dims the grid and overlays a banner, so the user can see at a
    /// glance that the clock is stopped.
    private var metrics: some View {
        ZStack(alignment: .top) {
            metricsGrid
                .opacity(sessionManager.isPaused ? 0.4 : 1.0)
            if sessionManager.isPaused { pausedBanner }
        }
        .overlay(alignment: .bottom) { startErrorNote }
    }

    /// Why wrist-HR fallback is not running, when the Watch's workout
    /// session failed to start.
    @ViewBuilder
    private var startErrorNote: some View {
        if let error = workoutManager.lastStartError {
            Text(error)
                .font(.caption2)
                .foregroundStyle(.orange)
                .lineLimit(3)
                .padding(4)
                .background(noteBackground)
                .cornerRadius(6)
        }
    }

    /// A filled backdrop for the notes over the grid, dropped when luminance
    /// is reduced.
    private var noteBackground: Color {
        isLuminanceReduced ? .clear : Color.black.opacity(Self.noteBackdropOpacity)
    }

    private static let noteBackdropOpacity = 0.7
    /// How bright the secondary rows stay with the wrist down.
    private static let reducedLuminanceOpacity = 0.6

    private var pausedBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(.yellow)
            Text(sessionManager.autoPaused ? String(localized: "Auto-paused") : String(localized: "Paused"))
                .font(.caption.weight(.bold))
                .foregroundStyle(.yellow)
            Spacer()
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(noteBackground)
        .cornerRadius(6)
    }

    private var metricsGrid: some View {
        VStack(alignment: .leading, spacing: 4) {
            topBar
            heartRateRow
            Divider()
            Group {
                paceAndTimeRow
                alphaAndDistanceRow
                elevationRow
            }
            .opacity(isLuminanceReduced ? Self.reducedLuminanceOpacity : 1)
        }
    }

    private var heartRateRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // `formatted()` writes the locale's digits, Arabic-Indic in Arabic,
            // as the time, distance and α1 beside it do.
            Text(sessionManager.displayedHeartRate.map { $0.formatted() } ?? "—")
                .watchScaledFont(size: 44, weight: .bold, design: .rounded,
                                 monospacedDigit: true, relativeTo: .title)
                .foregroundStyle(hrColor)
            VStack(alignment: .leading, spacing: 0) {
                Text("bpm").font(.caption2).foregroundStyle(.secondary)
                heartRateSubLabel
            }
            Spacer()
        }
    }

    /// Percent-of-max when the number shown is the phone's and the phone has
    /// sent one (`displayedPercentOfMax`), otherwise the session peak — and
    /// nothing at all until one of the two exists.
    @ViewBuilder
    private var heartRateSubLabel: some View {
        if let pct = sessionManager.displayedPercentOfMax {
            Text(String(localized: "\(pct)% max"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(hrColor)
        } else if sessionManager.peakHR > 0 {
            Text(String(localized: "peak \(sessionManager.peakHR)"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var paceAndTimeRow: some View {
        HStack {
            metricCell(label: String(localized: "Pace"), value: sessionManager.paceDisplay ?? "—")
            Spacer(minLength: 8)
            metricCell(label: String(localized: "Time"), value: sessionManager.formattedElapsed, alignment: .trailing)
        }
    }

    private var alphaAndDistanceRow: some View {
        HStack {
            metricCell(label: sessionManager.band, value: "α1 \(sessionManager.alpha1Label)")
            Spacer(minLength: 8)
            metricCell(label: String(localized: "Dist"), value: sessionManager.distanceDisplay, alignment: .trailing)
        }
    }

    /// The right-hand cell is cadence when a foot pod is reporting, and the
    /// target zone otherwise — the two are never both useful at this size.
    private var elevationRow: some View {
        HStack {
            metricCell(label: String(localized: "Elev"), value: sessionManager.elevationDisplay)
            Spacer(minLength: 8)
            if let cadence = sessionManager.cadenceDisplay {
                metricCell(label: String(localized: "Cad"), value: cadence, alignment: .trailing)
            } else if let zone = sessionManager.targetZone {
                metricCell(label: String(localized: "Target"), value: String(localized: "Z\(zone)"), alignment: .trailing)
            }
        }
    }

    private var topBar: some View {
        HStack {
            Text(sessionManager.sportLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Circle()
                .fill(sessionManager.isReachable ? .green : .orange)
                .frame(width: 6, height: 6)
                .accessibilityLabel(Text(sessionManager.isReachable
                    ? String(localized: "iPhone ready")
                    : String(localized: "iPhone not reachable")))
        }
    }

    /// The zone colour of the number shown, on the iPhone's zone buckets
    /// (`WatchMessageDecoding.heartRateZone`): neutral below 50 % of max, and
    /// neutral when the number is a direct-strap reading the phone's
    /// percentage was not computed from.
    private var hrColor: Color {
        guard let pct = sessionManager.displayedPercentOfMax,
              let zone = WatchMessageDecoding.heartRateZone(percentOfMax: pct) else { return .primary }
        switch zone {
        case 1: return .blue
        case 2: return .green
        case 3: return .yellow
        case 4: return .orange
        default: return .red
        }
    }

    @ViewBuilder
    private func metricCell(
        label: String,
        value: String,
        alignment: HorizontalAlignment = .leading
    ) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.caption.monospacedDigit())
                .lineLimit(1)
        }
    }

    private var connectionStatusView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: sessionManager.isReachable ? "iphone.radiowaves.left.and.right" : "iphone.slash")
                    .foregroundStyle(sessionManager.isReachable ? .green : .orange)
                Text(connectionTitle)
                    .font(.caption.weight(.medium))
            }
            Text(sessionManager.statusLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            Spacer(minLength: 0)
            Text(connectionHint)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    private var connectionTitle: String {
        sessionManager.isReachable
            ? String(localized: "Waiting for workout")
            : String(localized: "iPhone not reachable")
    }

    private var connectionHint: String {
        sessionManager.isReachable
            ? String(localized: "Swipe down to start a workout from the Watch.")
            : String(localized: "Open Emuqu on iPhone to wake the connection.")
    }
}
