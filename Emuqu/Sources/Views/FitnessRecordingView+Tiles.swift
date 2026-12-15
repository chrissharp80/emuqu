import CoreLocation
import MapKit
import SwiftUI

// The metric tiles and inline physiology block. The header and HR hero —
// the parts the user watches — are in `FitnessRecordingView.swift`.

extension FitnessRecordingView {
    // MARK: - Metric tiles (2×2)

    var metricTileGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            elapsedTile
            coreMetricTiles
            bodyMetricTiles
            conditionalMetricTiles
            liveTrendTiles
        }
    }

    /// The recorder publishes `elapsedSeconds` (Int) once per
    /// tick (1 Hz), and on a busy main thread the tick can slip — the display
    /// freezes for 2-3s and the user feels lag. TimelineView pulls its OWN
    /// clock at 0.5s cadence; while recording and not paused, elapsed is the
    /// time since `currentSession.startDate` minus every finished pause. A
    /// pause keeps the phase at `.recording` (it is the lifecycle's
    /// `isPaused` flag), so while paused, idle or finalizing the tile shows
    /// the published pause-aware `elapsedSeconds`, the value the average
    /// pace and the saved session use.
    private var elapsedTile: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let elapsed = elapsedInterval(at: context.date)
            metricTile(icon: "timer", label: labels.elapsed, value: CoachReportGenerator.formatDuration(elapsed))
        }
    }

    private func elapsedInterval(at now: Date) -> TimeInterval {
        let lifecycle = recorder.lifecycle
        if case .recording = recorder.lifecycle.phase, !lifecycle.isPaused,
           let start = recorder.lifecycle.currentSession?.startDate {
            let paused = lifecycle.pauseTimeline.spans.reduce(0) { $0 + $1.seconds }
            return max(0, now.timeIntervalSince(start) - paused)
        }
        return TimeInterval(recorder.lifecycle.elapsedSeconds)
    }

    @ViewBuilder
    private var coreMetricTiles: some View {
        metricTile(
            icon: usesGPS ? "location.fill" : "figure.walk",
            label: labels.distance,
            value: distanceLabel,
            caption: nil
        )
        metricTile(
            icon: "speedometer",
            label: labels.pace,
            value: currentPaceLabel,
            caption: avgPaceCaption
        )
    }

    @ViewBuilder
    private var bodyMetricTiles: some View {
        metricTile(
            icon: "heart.fill",
            label: labels.avgHR,
            value: avgHRLabel,
            caption: peakHRCaption
        )
        metricTile(
            icon: "shoe.2",
            label: labels.steps,
            value: recorder.motion.stepCount > 0 ? "\(recorder.motion.stepCount)" : "—",
            caption: cadenceCaption
        )
        metricTile(icon: "mountain.2", label: labels.elevation, value: elevationLabel)
    }

    /// Only rendered when their source has data, so the grid does not plaster
    /// "—" everywhere on a short indoor walk.
    @ViewBuilder
    private var conditionalMetricTiles: some View {
        // Conditional tiles — only render when their source has data, so
        if recorder.motion.footPodActive, let w = recorder.motion.powerWatts {
            metricTile(
                icon: "bolt.fill",
                label: labels.power,
                value: String(localized: "\(w) W", bundle: LanguageManager.appBundle),
                caption: labels.footPod
            )
        }
        if let mets = currentMETs {
            metricTile(
                icon: "flame.fill",
                label: String(localized: "METs", bundle: LanguageManager.appBundle),
                value: String(format: "%.1f", locale: LanguageManager.appLocale, mets),
                caption: labels.est
            )
        }
    }

    /// Live trend tiles, so the drift metrics the assistant reads are on the
    /// recording screen too. HR drift = how much HR has
    /// crept up vs the first quartile; decoupling = first-half vs second-half
    /// pace/HR efficiency. Both stay hidden until enough samples accumulate so
    /// they do not show "—" all session.
    @ViewBuilder
    private var liveTrendTiles: some View {
        if let drift = liveTally.hrDriftPercent {
            metricTile(
                icon: "waveform.path.ecg",
                label: labels.hrDrift,
                value: String(format: "%+.1f%%", locale: LanguageManager.appLocale, drift),
                caption: drift > 5 ? labels.fatiguing : labels.stable
            )
        }
        decouplingTile
        vo2MaxLiveTile
    }

    /// The live VO2max estimate (section 10), for sports the estimate reads.
    @ViewBuilder
    private var vo2MaxLiveTile: some View {
        if recorder.lifecycle.currentSession?.workoutMetadata.flatMap(VO2ArchiveInput.activity) != nil {
            VO2LiveTile(recorder: recorder) { reading in
                metricTile(icon: "lungs", label: VO2MaxCopy.liveLabel, value: VO2MaxCopy.liveValue(reading), caption: VO2MaxCopy.liveCaption(reading))
            }
        }
    }

    @ViewBuilder
    private var decouplingTile: some View {
        if let dec = liveTally.aerobicDecouplingPercent {
            metricTile(
                icon: "arrow.down.right.circle",
                label: labels.decoupling,
                value: String(format: "%+.1f%%", locale: LanguageManager.appLocale, dec),
                caption: dec > 5 ? labels.decoupled : labels.coupled
            )
        }
    }

    func metricTile(icon: String, label: String, value: String, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            metricTileHeader(icon: icon, label: label)
            metricTileValue(value)
            if let caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.cardBackground))
    }

    /// 48pt SF Pro Rounded Bold monospaced.
    /// minimumScaleFactor 0.5 lets the value shrink to ~24pt when the tile
    /// narrows on smaller phones / accessibility text scaling, so a 4-digit
    /// pace ("9:42") never truncates.
    private func metricTileValue(_ value: String) -> some View {
        Text(value)
            .scaledFont(size: 48, weight: .bold, design: .rounded)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .contentTransition(.numericText())
    }

    private func metricTileHeader(icon: String, label: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(AppTheme.primary)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    // MARK: - Physiology (inline)

    var physiologyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            alpha1Readout
            alpha1IndicatorBar
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.cardBackground))
    }

    private var alpha1Readout: some View {
        HStack(alignment: .top, spacing: 14) {
            alpha1Value
            Spacer()
            alpha1BandBadge
        }
    }

    private var alpha1BandBadge: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(displayedAlpha1Band.localizedLabel)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(AppTheme.dustyRose.opacity(0.2)))
                .foregroundStyle(AppTheme.dustyRose)
        }
    }

    private var alpha1Value: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(labels.dfaAlpha1)
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
            Text(alpha1Label)
                .scaledFont(size: 40, weight: .bold)
                .monospacedDigit()
            if let caption = alpha1Caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
                    .lineLimit(2)
            }
        }
    }

    /// Live α1 indicator: horizontal bar with a moving dot
    /// showing the current zone (Hard → Threshold → Easy, left to right).
    /// Educational element. Domain: 0.0 → 1.5 (`alpha1BarMax`), with the dot
    /// riding to the user's current value. The colour bands and the labels
    /// under them sit on the cuts the badge and caption use
    /// (`LiveDFAAnalyzer.Band.display(alpha1:)`, Rogers/Gronwald 2021):
    ///   Hard (0.0–0.50)        — above the second threshold
    ///   Threshold (0.50–0.75)  — between the thresholds
    ///   Easy (0.75–1.5)        — below the aerobic threshold, shading
    ///                             toward recovery as the value climbs
    /// Each label is centred under its band, so the dot always sits over the
    /// label the badge shows.
    @ViewBuilder
    var alpha1IndicatorBar: some View {
        GeometryReader { geo in
            alpha1BarLayers(width: geo.size.width)
        }
        .frame(height: 14)
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                alpha1BandLabels(width: geo.size.width)
            }
            .offset(y: 14)
        }
        .padding(.bottom, 14) // make room for the labels
    }

    /// Right edge of the bar on the α1 axis.
    static let alpha1BarMax = 1.5
    /// Where the Hard/Threshold and Threshold/Easy cuts fall along the bar (0–1).
    static let alpha1HardCut = CGFloat(HRVConstants.DFA.alpha1AnaerobicThreshold / alpha1BarMax)
    static let alpha1EasyCut = CGFloat(HRVConstants.DFA.alpha1AerobicThreshold / alpha1BarMax)

    /// "Hard / Threshold / Easy", each centred under its band.
    private func alpha1BandLabels(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            alpha1BandLabel(String(localized: "Hard", bundle: LanguageManager.appBundle), width: width * Self.alpha1HardCut)
            alpha1BandLabel(String(localized: "Threshold", bundle: LanguageManager.appBundle), width: width * (Self.alpha1EasyCut - Self.alpha1HardCut))
            alpha1BandLabel(String(localized: "Easy", bundle: LanguageManager.appBundle), width: width * (1 - Self.alpha1EasyCut))
        }
        .scaledFont(size: 9)
        .foregroundStyle(AppTheme.textTertiary)
    }

    private func alpha1BandLabel(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: max(0, width))
    }

    private func alpha1BarLayers(width total: CGFloat) -> some View {
        let value = recorder.dfa.currentAlpha1.map { min(Self.alpha1BarMax, max(0, $0)) }
        let dotX: CGFloat? = value.map { CGFloat($0 / Self.alpha1BarMax) * total }
        return ZStack(alignment: .leading) {
            alpha1BandGradient
            alpha1Dot(dotX: dotX, total: total)
        }
        .frame(maxWidth: .infinity)
    }

    /// Solid Hard and Threshold bands with hard edges at the band cuts; the
    /// Easy band shades from aerobic to recovery.
    private var alpha1BandGradient: some View {
        LinearGradient(
            stops: [
                .init(color: AppTheme.wongAttention.opacity(0.7), location: 0),
                .init(color: AppTheme.wongAttention.opacity(0.7), location: Self.alpha1HardCut),
                .init(color: AppTheme.wongCaution.opacity(0.7), location: Self.alpha1HardCut),
                .init(color: AppTheme.wongCaution.opacity(0.7), location: Self.alpha1EasyCut),
                .init(color: AppTheme.wongGood.opacity(0.7), location: Self.alpha1EasyCut),
                .init(color: AppTheme.wongOptimal.opacity(0.7), location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 8)
        .clipShape(Capsule())
    }

    @ViewBuilder
    private func alpha1Dot(dotX: CGFloat?, total: CGFloat) -> some View {
        if let dotX {
            Circle()
                .fill(.white)
                .overlay(Circle().stroke(AppTheme.textPrimary.opacity(0.4), lineWidth: 1))
                .frame(width: 14, height: 14)
                .shadow(radius: 1, y: 1)
                .offset(x: max(0, min(total - 14, dotX - 7)), y: 0)
                .animation(.easeOut(duration: 0.5), value: dotX)
                .accessibilityLabel(Text(String(localized: "Current α1 \(alpha1Label)", bundle: LanguageManager.appBundle)))
        }
    }

    // MARK: - Map (inline, smaller)
    //
    // Single persistent Map instance. Branching between three layouts (no
    // coords / 1 coord / many coords) with a Map in each would tear one down
    // and create another on every GPS-fix-count transition, which SwiftUI's
    // Map renders as a full flash + recenter, and drain the battery. One Map,
    // three *overlay* states, stable camera position — no recreate, no recenter.
    /// Hands the track array itself to the card (no per-tick copy into
    /// coordinates); the card maps it only when it draws.
    var mapCard: some View {
        StableMapCard(
            track: recorder.motion.liveTrack,
            accuracy: recorder.locationManager.lastHorizontalAccuracy
        )
    }

    // MARK: - Derived labels

    var distanceLabel: String {
        units.formatDistance(meters: recorder.motion.distanceMeters)
    }

    var elevationLabel: String {
        units.formatElevation(meters: recorder.motion.elevationGainMeters)
    }

    var cadenceCaption: String? {
        guard let c = recorder.motion.cadenceStepsPerMin, c > 0 else { return nil }
        return String(localized: "\(Int(c.rounded())) spm", bundle: LanguageManager.appBundle)
    }

    // Live-view metric helpers (added alongside the tile expansion so the
    // grid has something real to render even on short walks). Each returns
    // a formatted String (or nil to hide the caption); never a forced "—"
    // when the underlying data is genuinely absent.

    /// The live pace (`WorkoutRecorder.currentPaceSecPerKm`), the same value
    /// the Watch, the coach and the samples get. "—" while paused, stopped or
    /// not yet measured, never a stale number.
    var currentPaceLabel: String {
        guard let pace = recorder.currentPaceSecPerKm else { return "—" }
        return units.formatPace(secondsPerMeter: pace / 1000) ?? "—"
    }

    /// Overall avg pace = duration ÷ distance. Shown as the tile caption so
    /// the "Pace" tile tells you both "right now" (big) and "for the whole
    /// workout so far" (small).
    var avgPaceCaption: String? {
        guard recorder.motion.distanceMeters > WorkoutFigureMinimums.livePaceMeters,
              TimeInterval(recorder.lifecycle.elapsedSeconds) > WorkoutFigureMinimums.paceSeconds else { return nil }
        return units.formatPace(
            elapsedSec: recorder.lifecycle.elapsedSeconds,
            distanceMeters: recorder.motion.distanceMeters
        ).map { String(localized: "avg \($0)", bundle: LanguageManager.appBundle) }
    }

    /// Average HR over the captured samples. Live-computed so it reflects
    /// "the workout so far" not the current-beat number on the hero card.
    var avgHRLabel: String {
        guard let mean = liveTally.sessionAverageHR else { return "—" }
        return "\(Int(mean.rounded()))"
    }

    /// The recorder's live trend tally (`WorkoutLiveTrends.Tally`), brought up
    /// to its sample buffer: kept as the buffer grows, so a tick does not
    /// rescan every sample. Reading the buffer here keeps the tiles observing
    /// it as before.
    var liveTally: WorkoutLiveTrends.Tally {
        recorder.capture.syncedLiveTrends()
    }

    var peakHRCaption: String? {
        guard recorder.workoutHR.peakHR > 0 else { return nil }
        return String(localized: "peak \(recorder.workoutHR.peakHR)", bundle: LanguageManager.appBundle)
    }

    var currentMETs: Double? {
        recorder.samplesView.last?.mets
    }

    var alpha1Label: String {
        guard let alpha1 = recorder.dfa.currentAlpha1 else { return "—" }
        return String(format: "%.2f", locale: LanguageManager.appLocale, alpha1)
    }

    /// Strap-less workouts have no RR feed, so DFA stays at
    /// warmup-0% forever and the caption would read "warming up — 0 % of
    /// 2-min window" indefinitely, misleading users into thinking they just
    /// have to wait. Short-circuit when there is no strap source and explain the
    /// requirement directly. Pairs with LiveDFAAnalyzer nulling α1
    /// when the strap goes silent.
    ///
    /// Everything else routes by the analyzer's own status, so the caption can
    /// never silently say "warming up" after 10 min of a silent strap — the
    /// user (and the AI coach) can see WHY the number is not there.
    var alpha1Caption: String? {
        if recorder.lifecycle.activeHRSource != .strap {
            return String(localized: "Connect a chest strap to enable α1", bundle: LanguageManager.appBundle)
        }
        switch recorder.dfa.status {
        case .warmup(let fraction):
            let pct = Int(fraction * 100)
            return String(localized: "warming up — \(pct) % of 2-min window", bundle: LanguageManager.appBundle)
        case .stalled(let silent):
            return String(localized: "strap silent for \(Int(silent)) s", bundle: LanguageManager.appBundle)
        case .fitFailed:
            return String(localized: "fit failed — HR too flat for this window", bundle: LanguageManager.appBundle)
        case .tooManyArtifacts(let fraction):
            let pct = Int((fraction * 100).rounded())
            return String(localized: "signal too noisy — \(pct) % of beats corrected", bundle: LanguageManager.appBundle)
        case .ok:
            return alpha1BandCaption
        }
    }

    /// The live α1 on the same bands the post-summary uses
    /// (`LiveDFAAnalyzer.Band.display(alpha1:)`).
    private var displayedAlpha1Band: LiveDFAAnalyzer.Band {
        recorder.dfa.currentAlpha1.map { .display(alpha1: $0) } ?? .unknown
    }

    private var alpha1BandCaption: String? {
        switch displayedAlpha1Band {
        case .belowAeT: return String(localized: "below aerobic threshold", bundle: LanguageManager.appBundle)
        case .nearAeT: return String(localized: "near aerobic threshold", bundle: LanguageManager.appBundle)
        case .aboveVT2: return String(localized: "very hard intensity", bundle: LanguageManager.appBundle)
        case .unknown: return nil
        }
    }

    // MARK: - Bottom controls

    /// Are we mid-finalize? Drives the button's "Saving…" state so a
    /// user who already pressed Hold To End doesn't think nothing
    /// happened. The recorder transitions phase → .finalizing the
    /// moment stop() is called; the button no-ops further holds
    /// while in this state.
    var isFinalizing: Bool {
        switch recorder.lifecycle.phase {
        case .recording, .idle, .failed: return false
        case .finalizing, .finished: return true
        }
    }

    /// Hold-to-end: the progress bar IS the confirmation. Fills over 1.2 s of
    /// continuous press; release early cancels. No system dialog to scan for on
    /// a sun-washed screen.
    ///
    /// When phase is .finalizing the gesture no-ops (the
    /// recorder's `case .recording = phase else { return }` guard eats the
    /// second tap silently, which reads as a broken button). The button morphs to a "Saving…" affordance so the held
    /// tap is visibly acknowledged and held gestures are ignored.
    var stopButton: some View {
        withHoldGesture(stopButtonSurface)
    }

    private var stopButtonSurface: some View {
        GeometryReader { geo in
            stopButtonLayers(width: geo.size.width)
        }
        .frame(height: 52)
        .contentShape(Rectangle())
    }

    /// The press is tracked with `@GestureState`, which SwiftUI resets when
    /// the gesture ends OR is cancelled (a system interruption mid-press), so
    /// every way a press stops cancels the hold; leaving the screen cancels it
    /// too. A press while finalizing reaches `startHolding`, which answers it
    /// with a warning haptic once per press.
    private func withHoldGesture(_ content: some View) -> some View {
        withStopAccessibility(content
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($stopPressActive) { _, active, _ in active = true }
            )
            .onChange(of: stopPressActive) { _, pressing in
                if pressing { startHolding() } else { cancelHolding() }
            }
            .onDisappear { cancelHolding() }
        )
    }

    private func withStopAccessibility(_ content: some View) -> some View {
        content
            .accessibilityLabel(isFinalizing
                ? String(localized: "Saving workout", bundle: LanguageManager.appBundle)
                : String(localized: "End workout", bundle: LanguageManager.appBundle))
            .accessibilityHint(isFinalizing
                ? String(localized: "Saving in progress, please wait", bundle: LanguageManager.appBundle)
                : String(localized: "Press and hold for \(formatHoldDuration(holdDurationSec)) to end the session", bundle: LanguageManager.appBundle))
            .accessibilityAction(named: String(localized: "End workout now", bundle: LanguageManager.appBundle)) {
                guard !isFinalizing else { return }
                onStop()
            }
    }

    private func stopButtonLayers(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            stopButtonTrack
            stopButtonFill(width: width)
            stopButtonLabel
        }
        .frame(height: 52)
        .shadow(color: AppTheme.fitnessAccent.opacity(0.3), radius: 8, y: 3)
    }

    private var stopButtonTrack: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(isFinalizing
                ? AppTheme.fitnessAccent.opacity(0.45)
                : AppTheme.fitnessAccent.opacity(0.85))
    }

    /// The fill layer grows to the right under the user's finger.
    @ViewBuilder
    private func stopButtonFill(width: CGFloat) -> some View {
        // Fill layer grows to the right under the user's finger.
        if !isFinalizing {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.red, Color.red.opacity(0.85)],
                        startPoint: .leading, endPoint: .trailing
                    )
                )
                .frame(width: max(0, width * holdProgress))
        }
    }
    @ViewBuilder
    private var stopButtonLabel: some View {
        HStack(spacing: 8) {
            if isFinalizing {
                savingLabel
            } else {
                holdToEndLabel
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var savingLabel: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .tint(.white)
            .scaleEffect(0.8)
        Text(String(localized: "Saving workout…", bundle: LanguageManager.appBundle))
            .fontWeight(.semibold)
    }

    /// A bare "Hold to End Workout" gives no hint at the
    /// duration the user has to wait for. Shows the cap explicitly
    /// ("Hold 1.2s to end") so the mechanic and timing are obvious before the
    /// first press; switches to a visible countdown once the press starts.
    @ViewBuilder
    private var holdToEndLabel: some View {
        // Each value is bound before use. As one expression — a ternary
        // between two `String(localized:)` calls, one of them interpolating
        // literal arithmetic — this getter cost 171 ms to type-check. The
        // countdown is the remaining time to a tenth of a second, in the same
        // format as the idle label, since the hold is shorter than two seconds.
        let tenthsLeft: Double = ((1 - holdProgress) * holdDurationSec * 10).rounded(.up)
        let remaining: Double = max(0.1, tenthsLeft / 10)
        let counting = String(localized: "Hold to end… \(formatHoldDuration(remaining))", bundle: LanguageManager.appBundle)
        let idle = String(localized: "Hold \(formatHoldDuration(holdDurationSec)) to end workout", bundle: LanguageManager.appBundle)
        Image(systemName: "stop.fill")
        Text(isHolding ? counting : idle)
            .fontWeight(.semibold)
            .contentTransition(.numericText())
    }

    /// When the user begins the hold, immediately give
    /// them a tactile cue ("yes, you're holding"). A gesture that stays
    /// silent until the progress bar visibly fills is a slow signal on a
    /// sun-washed outdoor screen. The light impact here is the same
    /// one Apple uses for slider thumbs / drag starts. If the recorder is
    /// ALREADY finalizing (a second hold attempt while the save is in flight),
    /// give a warning haptic instead so the user knows the tap was registered
    /// but the action is gated.
    func startHolding() {
        guard !isHolding else { return }
        if isFinalizing {
            let warning = UINotificationFeedbackGenerator()
            warning.prepare()
            warning.notificationOccurred(.warning)
            return
        }
        isHolding = true
        holdProgress = 0
        let startGen = UIImpactFeedbackGenerator(style: .light)
        startGen.prepare()
        startGen.impactOccurred()
        holdTimer?.invalidate()
        holdTimer = makeHoldTimer()
    }

    /// Run loop `.common` mode so the hold timer fires WHILE the
    /// user is actively touching the button (which puts the run loop in
    /// `.eventTracking`). With `Timer.scheduledTimer`'s default-mode
    /// behavior the hold progress could stall mid-press, ironically right
    /// when the user is most actively holding.
    private func makeHoldTimer() -> Timer {
        let stepSec = 0.05
        let increment = stepSec / holdDurationSec
        let t = Timer(timeInterval: stepSec, repeats: true) { _ in
            // Timers fire on the run loop they were added to — the main one here.
            MainActor.assumeIsolated { advanceHold(by: increment) }
        }
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    private func advanceHold(by increment: Double) {
        holdProgress = min(1.0, holdProgress + increment)
        guard holdProgress >= 1.0 else { return }
        holdTimer?.invalidate()
        holdTimer = nil
        isHolding = false
        completeHold()
    }

    /// Success cue at the moment the workout actually ends — the same haptic
    /// the OS uses for "task completed", so muscle memory carries the semantic.
    /// Fires `onStop` once, then resets so a re-show doesn't start pre-filled.
    private func completeHold() {
        let successGen = UINotificationFeedbackGenerator()
        successGen.prepare()
        successGen.notificationOccurred(.success)
        onStop()
        holdProgress = 0
    }

    /// Pretty-format the hold duration for the resting button label, in the
    /// app language. Whole seconds drop the decimal ("1s"); fractional
    /// values keep one decimal place ("1.2s").
    func formatHoldDuration(_ sec: Double) -> String {
        let style = Measurement<UnitDuration>.FormatStyle(
            width: .narrow,
            locale: LanguageManager.appLocale,
            usage: .asProvided,
            numberFormatStyle: FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0 ... 1))
        )
        return Measurement(value: sec, unit: UnitDuration.seconds).formatted(style)
    }

    func cancelHolding() {
        // If the user was mid-hold and lifted
        // off before the bar filled, give a gentle "nope" cue so
        // they know the hold was abandoned (vs a phantom finger
        // movement actually registering).
        if isHolding, holdProgress > 0.05, holdProgress < 1.0 {
            let cancelGen = UIImpactFeedbackGenerator(style: .soft)
            cancelGen.prepare()
            cancelGen.impactOccurred()
        }
        holdTimer?.invalidate()
        holdTimer = nil
        isHolding = false
        withAnimation(.easeOut(duration: 0.15)) {
            holdProgress = 0
        }
    }

    var voiceBar: some View {
        HStack(spacing: 10) {
            voiceToggleButton

            voiceStopButton
        }
    }

    @ViewBuilder
    private var voiceStopButton: some View {
        if conversation.state != .idle {
            Button {
                conversation.stop()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Close", bundle: LanguageManager.appBundle))
        }
    }

    private var voiceToggleButton: some View {
        Button {
            conversation.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: voiceButtonIcon)
                Text(voiceButtonLabel)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(voiceButtonColor)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    var voiceButtonIcon: String {
        switch conversation.state {
        case .idle: "mic.circle.fill"
        case .starting: "ellipsis.circle.fill"
        case .listening: "waveform.circle.fill"
        case .speaking: "speaker.wave.3.fill"
        case .triggerSpeaking: "exclamationmark.circle.fill"
        }
    }

    var voiceButtonLabel: String {
        switch conversation.state {
        case .idle: String(localized: "Talk", bundle: LanguageManager.appBundle)
        case .starting: String(localized: "Connecting…", bundle: LanguageManager.appBundle)
        case .listening: String(localized: "Listening…", bundle: LanguageManager.appBundle)
        case .speaking: String(localized: "Tap to interrupt", bundle: LanguageManager.appBundle)
        case .triggerSpeaking: String(localized: "Alert", bundle: LanguageManager.appBundle)
        }
    }

    @MainActor var voiceButtonColor: Color {
        switch conversation.state {
        case .idle: AppTheme.primary
        case .starting: AppTheme.mist
        case .listening: AppTheme.sage
        case .speaking: AppTheme.dustyRose
        case .triggerSpeaking: AppTheme.fitnessAccent
        }
    }
}

// MARK: - Stable Map Card
//
// Single Map instance whose camera is owned by @State. Updates are applied
// as *camera moves* on the same Map rather than as new Map construction,
// which fixes both the visible flicker ("screen shifting between map and
// something else") and the battery drain (MKMapView teardown is not cheap).
//
// Placeholder and polyline live as overlays on the same frame so the card's
// footprint never changes size — users mid-workout shouldn't see layout
// jumps.
private struct StableMapCard: View {
    let track: [CLLocation]
    let accuracy: CLLocationAccuracy?

    @State private var position: MapCameraPosition = .automatic
    /// Tracks how many coordinates we've seen so we only update the camera
    /// when the track grows meaningfully, not every tick. Keeps the map
    /// from panning with every GPS sample.
    @State private var lastFramedCount: Int = 0
    /// The track's coordinates, kept in step with `track` by `syncCoordinates`
    /// on each new fix, so a body pass (about once a second) does not remap
    /// the whole route.
    @State private var coordinates: [CLLocationCoordinate2D] = []

    var body: some View {
        ZStack {
            mapBackdrop
            if track.isEmpty {
                waitingForFixPlaceholder
            } else {
                liveRouteMap
            }
        }
        .frame(height: 180)
        .overlay(alignment: .topTrailing) { gpsAccuracyBadge }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // Keyed on the newest fix, not the count: a seed fix replaced by the
        // first accurate one keeps the count at 1 but must still reframe.
        // `.onAppear` frames a track that is already there when the card mounts.
        .onChange(of: track.last?.timestamp) { _, _ in trackChanged() }
        .onAppear { trackChanged() }
    }

    private func trackChanged() {
        syncCoordinates()
        reframe()
    }

    /// The track only grows once it has two fixes, so only the new tail is
    /// mapped then; a first fix replacing the seed, or a track that did not
    /// grow, is mapped whole.
    private func syncCoordinates() {
        if coordinates.count > 1, track.count > coordinates.count {
            coordinates.append(contentsOf: track[coordinates.count...].map(\.coordinate))
        } else {
            coordinates = track.map(\.coordinate)
        }
    }

    /// Always present so the card height never shifts while GPS is still
    /// looking for a fix.
    private var mapBackdrop: some View {
        // Background frame is always present so height never shifts.
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(AppTheme.cardBackground)
            .frame(height: 180)
    }

    private var waitingForFixPlaceholder: some View {
        VStack(spacing: 6) {
            Image(systemName: "location.magnifyingglass")
                .font(.title2)
                .foregroundStyle(AppTheme.textTertiary)
                .accessibilityHidden(true)
            Text(String(localized: "Waiting for GPS fix…", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
            Text(String(localized: "Outdoor sky view improves accuracy", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(String(localized: "Waiting for GPS fix", bundle: LanguageManager.appBundle)))
    }

    private var liveRouteMap: some View {
        Map(position: $position) {
            if coordinates.count >= 2 {
                MapPolyline(coordinates: coordinates)
                    .stroke(AppTheme.fitnessAccent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
            if let last = coordinates.last {
                Marker("", coordinate: last)
                    .tint(coordinates.count >= 2 ? AppTheme.primary : AppTheme.sage)
            }
        }
        .mapStyle(.standard(elevation: .flat))
        .frame(height: 180)
        .accessibilityLabel(Text(String(localized: "Live workout route map", bundle: LanguageManager.appBundle)))
    }

    @ViewBuilder
    private var gpsAccuracyBadge: some View {
        if let acc = accuracy, acc > 20 {
            Text(String(localized: "GPS ±\(Int(acc.rounded()))m", bundle: LanguageManager.appBundle))
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(.black.opacity(0.55)))
                .foregroundStyle(.white)
                .padding(6)
                .accessibilityLabel(Text(String(localized: "GPS accuracy plus or minus \(Int(acc.rounded())) metres", bundle: LanguageManager.appBundle)))
        }
    }

    /// Reframe only when the track has grown meaningfully (first fix, then
    /// every +10 points) so the camera does not jitter with every 1-Hz GPS
    /// sample. A single-point track reframes on every new fix (the seed is
    /// replaced by a real one), and a track that shrank (replaced) frames
    /// afresh. The user can still pan manually — position is only reset on
    /// these bulk updates.
    private func reframe() {
        let newCount = track.count
        guard newCount > 0, Self.shouldReframe(count: newCount, lastFramed: lastFramedCount) else { return }
        lastFramedCount = newCount
        if newCount >= 2 {
            position = .region(Self.regionForTrack(coordinates))
        } else if let last = track.last?.coordinate {
            position = .region(MKCoordinateRegion(
                center: last,
                latitudinalMeters: 200,
                longitudinalMeters: 200
            ))
        }
    }

    private static func shouldReframe(count: Int, lastFramed: Int) -> Bool {
        lastFramed == 0 || count == 1 || count < lastFramed || count - lastFramed >= 10
    }

    private static func regionForTrack(_ coordinates: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        MapBoundsHelper.region(for: coordinates)
    }
}
