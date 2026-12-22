// The Fitness-tab hero: loading the newest workout off the main actor, the
// empty, placeholder and rich states, and the facts the rich card shows.

import Charts
import CoreLocation
import SwiftUI

extension FitnessStrapSection {
    /// Fitness-tab hero. Loads the latest workout session (full, not index)
    /// and presents the session as a *story at a glance*: big sport icon,
    /// the headline number (distance), key badges (pace, elevation, peak
    /// HR, TRIMP, hrTSS), α1 band pill, a mini route polyline thumbnail
    /// when GPS is present, plus the α1-estimated LT1 if we captured one.
    /// Tap anywhere to open the full post-summary sheet so the hero
    /// doubles as the primary entry point into the detailed report.
    func heroCard(latest: SessionArchiveEntry?) -> some View {
        heroCardContent(latest: latest)
            .task(id: heroReloadKey) {
                // Refresh latest workout session whenever the archive's top
                // entry id changes (new recording, delete) OR the archive
                // version bumps (id-preserving rewrites from Re-smooth /
                // Re-analyze). Combining both inputs into a single Hashable
                // key lets `.task(id:)` refire across both cases, and
                // cancels a stale load when a newer one starts.
                await loadLatestWorkoutSession()
            }
    }

    @ViewBuilder
    private func heroCardContent(latest: SessionArchiveEntry?) -> some View {
        if let latest {
            if let full = latestWorkoutSession, full.id == latest.sessionId {
                // Rich hero — full session loaded, carries workoutMetadata.
                heroCardRich(session: full, latest: latest)
            } else {
                // Transitional placeholder while the full session loads
                // on first appear (or after an archive rewrite). Keeps
                // the tab from looking empty for ~a tick.
                heroCardPlaceholder(latest: latest)
            }
        } else {
            heroCardEmpty
        }
    }

    /// Empty-state hero — big sport icon, inviting copy, single CTA.
    var heroCardEmpty: some View {
        VStack(spacing: 10) {
            Image(systemName: "figure.run.circle.fill")
                .scaledFont(size: 48)
                .foregroundStyle(AppTheme.fitnessAccent)
                // Decorative empty-state art; "No workouts yet" directly below
                // carries the meaning. Without this VoiceOver reads
                // "figure.run.circle.fill".
                .accessibilityHidden(true)
            Text(String(localized: "No workouts yet", bundle: LanguageManager.appBundle))
                .font(.title3.weight(.semibold))
            Text(String(localized: "Pick a sport and tap Start above to record your first session.", bundle: LanguageManager.appBundle))
                .font(.callout)
                .foregroundStyle(AppTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    func heroCardPlaceholder(latest: SessionArchiveEntry) -> some View {
        HStack(spacing: 14) {
            Image(systemName: SessionType.workout.icon)
                .font(.title2)
                .foregroundStyle(AppTheme.fitnessAccent)
                .frame(width: 44, height: 44)
                .background(AppTheme.fitnessAccent.opacity(0.15))
                .clipShape(Circle())
            placeholderCaption(latest: latest)
            Spacer()
            if !latestWorkoutLoadFailed {
                ProgressView().scaleEffect(0.7)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func placeholderCaption(latest: SessionArchiveEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "Last workout", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
            Text(latestWorkoutLoadFailed
                ? String(localized: "Couldn't load this workout.", bundle: LanguageManager.appBundle)
                : relativeDate(latest.endDate ?? latest.date))
                .font(.subheadline.weight(.semibold))
        }
    }

    func heroCardRich(session: HRVSession, latest: SessionArchiveEntry) -> some View {
        let facts = heroFacts(session: session)
        return Button {
            // Tapping the hero opens the full summary sheet — most users
            // will want the report, not just the card, so the whole card
            // is the affordance. Opened as a history item: Done must not
            // acknowledge the recorder as if this were the just-recorded run.
            selectedHistorySession = session
        } label: {
            heroCardBody(session: session, latest: latest, facts: facts)
        }
        .buttonStyle(.plain)
    }

    private func heroCardBody(session: HRVSession, latest: SessionArchiveEntry, facts: HeroFacts) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heroTopRow(sport: facts.sport, latest: latest)
            heroHeadline(facts: facts)
            // Mini polyline preview: the route `loadLatestWorkoutSession` decoded.
            if facts.polyline != nil {
                heroPolylinePreview(route: latestWorkoutRoute, starts: session.workoutMetadata?.gpsSegmentStarts(count: latestWorkoutRoute.count) ?? [])
            }
            // Badges — a compact "why this workout mattered" row
            heroBadgesRow(
                peakHR: facts.peakHR,
                elevation: facts.elevationGain,
                alpha1Avg: facts.alpha1Avg,
                trimp: facts.preferredLoad?.value,
                loadSource: facts.preferredLoad?.source,
                hrTSS: facts.hrTSS
            )
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(HeroCardChrome())
    }

    /// Gradient ground, hairline accent border, rounded clip.
    private struct HeroCardChrome: ViewModifier {
        func body(content: Content) -> some View {
            content
                .background(
                    LinearGradient(
                        colors: [AppTheme.cardBackground, AppTheme.cardBackground.opacity(0.85)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(AppTheme.fitnessAccent.opacity(0.18), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    /// Everything the hero card renders, resolved once so the view body stays a
    /// layout description rather than a mix of layout and arithmetic.
    struct HeroFacts {
        /// Nil when the session carries no sport; the hero then says "Workout".
        let sport: Sport?
        let distance: String
        let duration: String
        let pace: String?
        let peakHR: String?
        let alpha1Avg: Double?
        let preferredLoad: (value: Double, source: WorkoutMetadata.TrainingLoadSource)?
        let hrTSS: Double?
        let elevationGain: Double?
        let polyline: Data?
    }

    private func heroFacts(session: HRVSession) -> HeroFacts {
        let meta = session.workoutMetadata
        // Prefer powerTSS over luciaTRIMP via the shared resolver.
        // Power-equipped sessions show their accurate load number on the
        // hero card, matching the post-summary tile.
        return HeroFacts(
            sport: meta?.sport,
            distance: meta?.distanceMeters.map { units.formatDistance(meters: $0) } ?? "—",
            duration: Self.heroDurationString(WorkoutActiveTime.seconds(metadata: meta, wallClock: session.duration)),
            pace: heroPaceString(session: session, meta: meta),
            peakHR: meta?.samples?.compactMap { $0.heartRate }.max().map { String(localized: "\($0) bpm", bundle: LanguageManager.appBundle) },
            alpha1Avg: Self.heroAlpha1Average(meta: meta),
            preferredLoad: meta?.preferredTrainingLoad(ftp: .current(settings), heartRate: WorkoutLoadRestingHR.anchors),
            hrTSS: meta?.hrTSS,
            elevationGain: meta?.elevationGainMeters,
            polyline: meta?.gpsPolyline
        )
    }

    private static func heroDurationString(_ duration: TimeInterval?) -> String {
        guard let d = duration else { return "—" }
        let s = Int(d)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }

    /// Active (un-paused) time over distance, as the summary hero computes it.
    private func heroPaceString(session: HRVSession, meta: WorkoutMetadata?) -> String? {
        guard let d = meta?.distanceMeters, d > WorkoutFigureMinimums.paceMeters,
              let dur = WorkoutActiveTime.seconds(metadata: meta, wallClock: session.duration),
              dur > WorkoutFigureMinimums.paceSeconds else { return nil }
        return units.formatPace(elapsedSec: Int(dur), distanceMeters: d)
    }

    private static func heroAlpha1Average(meta: WorkoutMetadata?) -> Double? {
        guard let vals = meta?.samples?.compactMap(\.alpha1), !vals.isEmpty else { return nil }
        return vals.reduce(0, +) / Double(vals.count)
    }

    /// Sport + relative time.
    private func heroTopRow(sport: Sport?, latest: SessionArchiveEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: sport?.icon ?? SessionType.workout.icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.fitnessAccent)
                .frame(width: 40, height: 40)
                .background(AppTheme.fitnessAccent.opacity(0.14))
                .clipShape(Circle())
            heroSportLabel(sport: sport, latest: latest)
            Spacer()
            Image(systemName: "chevron.forward")
                .accessibilityHidden(true)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private func heroSportLabel(sport: Sport?, latest: SessionArchiveEntry) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text((sport?.localizedName ?? String(localized: "Workout", bundle: LanguageManager.appBundle)).uppercased())
                .font(.caption.weight(.heavy))
                .tracking(1.0)
                .foregroundStyle(AppTheme.fitnessAccent)
            Text(relativeDate(latest.endDate ?? latest.date))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    /// Composite Hashable key driving the hero's `.task(id:)` refresh.
    /// Combining the latest entry's UUID with the archive version means
    /// re-analyze / re-smooth rewrites (same id, new version) still
    /// cause the task to fire.
    var heroReloadKey: String {
        let id = recentWorkoutEntries().first?.sessionId.uuidString ?? "empty"
        return "\(id)-\(archiveSignal.version)"
    }

    /// Awaited inside `.task(id:)`, so a load superseded by a newer key is
    /// dropped instead of overwriting the newer result. A nil read marks the
    /// load failed, which swaps the placeholder spinner for a message. The
    /// GPS polyline is decoded in the same detached read, so the hero's route
    /// trace never decodes in `body`.
    func loadLatestWorkoutSession() async {
        guard let first = recentWorkoutEntries().first else {
            latestWorkoutSession = nil
            latestWorkoutRoute = []
            latestWorkoutLoadFailed = false
            return
        }
        // Lightweight (no rrSeries, no hash check) and detached: the hero
        // reads only fields outside rrSeries, and the tab must not wait on
        // archive I/O on the main actor.
        let archive = collector.archive
        let sessionId = first.sessionId
        latestWorkoutLoadFailed = false
        let (full, route) = await Task.detached(priority: .userInitiated) { () -> (HRVSession?, [CLLocation]) in
            let session = archive.retrieveLightweightOrLog(sessionId, caller: "Fitness.loadLatest")
            return (session, session.map(Self.decodedRoute) ?? [])
        }.value
        guard !Task.isCancelled else { return }
        latestWorkoutSession = full
        latestWorkoutRoute = route
        latestWorkoutLoadFailed = full == nil
    }

    /// The session's GPS polyline as locations; empty without one.
    nonisolated private static func decodedRoute(_ session: HRVSession) -> [CLLocation] {
        guard let polyline = session.workoutMetadata?.gpsPolyline else { return [] }
        return GPXExporter.decode(polyline: polyline, startDate: session.startDate, duration: session.duration)
    }
}

/// Distance + duration.
@MainActor
private func heroHeadline(facts: FitnessStrapSection.HeroFacts) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(facts.distance)
            .scaledFont(size: 40, weight: .heavy)
            .foregroundStyle(AppTheme.textPrimary)
            .minimumScaleFactor(0.6)
            .lineLimit(1)
        Spacer()
        heroDurationAndPace(facts: facts)
    }
}

@ViewBuilder
@MainActor
private func heroDurationAndPace(facts: FitnessStrapSection.HeroFacts) -> some View {
    VStack(alignment: .trailing, spacing: 0) {
        Text(facts.duration)
            .font(.title3.monospacedDigit().weight(.semibold))
        if let pace = facts.pace {
            Text(pace)
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
        }
    }
}
