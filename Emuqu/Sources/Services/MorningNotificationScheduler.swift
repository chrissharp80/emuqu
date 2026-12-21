import Foundation
import UserNotifications

/// Daily morning recovery push.
///
/// Plan calls for one notification per day fired 5 minutes after
/// device-detected sleep end (with 7am fallback). Payload format:
///
///   "Recovery 38 · Easy Z2 today — body still digesting Tuesday's load."
///
/// **What this implementation does:**
///   • Daily-repeating local notification at the user's fixed time
///     (`dailyReportFixedTime`). Its text is fixed when it is scheduled,
///     so it carries no number: "Open Emuqu for this morning's recovery
///     score." In Smart delivery it is the fallback behind the wake push.
///   • Wake-triggered one-shot push (Smart delivery only) delivered the
///     moment Apple Watch reports a fresh sleep-end via `HKObserverQuery`. Wired through
///     `deliverWakeTriggeredPushIfAppropriate(sleepEnd:)`, called from the
///     sleep observer's update handler in `HealthWriteAndObserve+Sleep`. Fires only
///     once per day, only for a wake inside the schedule's morning window,
///     and skipped if the user has notifications disabled or hasn't
///     granted authorization. It carries this morning's score when one
///     is archived, with a short prescription from the verdict bands.
///   • Auto format: teaser ("Your recovery is in.") until 30 nights of
///     reliable overnight readings, the full readout after, and only while
///     iOS hides notification previews on the locked screen and the morning's
///     feeling has been given. The score is health data; Auto is the default,
///     so it never puts it on a Lock Screen that shows previews, nor in front
///     of the question asked before the score. Full readout is the explicit
///     choice.
///   • Authorization request flow: caller (Settings page or
///     scheduler call site) invokes `requestAuthorizationIfNeeded`
///     before scheduling.
///   • Reschedules on settings change, on a language change and at launch.
///
/// **Not built:**
///   • 14-day re-engagement push (single reminder when the user has
///     not recorded an overnight session for 14 consecutive days).
///     Implementation is small (~100 LOC) but the payload + UX route
///     are undefined; landing the feature is gated on product spec.
///   • A/B-tested format-pick beyond the simple session-count gate.
///
/// **No marketing pushes ever.** Only the morning report fires here.
@MainActor
final class MorningNotificationScheduler {
    /// Identifier for the daily morning notification. Reused on every
    /// reschedule so we replace rather than stack pending notifications.
    private static let notificationIdentifier = "flow.recovery.morningReport"

    private let center = UNUserNotificationCenter.current()
    /// The settings the pushes are gated and timed by.
    private let settingsManager: SettingsManager
    /// The archive the wake push reads this morning's score from.
    private let archive: SessionArchive

    /// The daily request's text is frozen when it is scheduled, so a
    /// language change reschedules it in the new language.
    private var languageObserver: NSObjectProtocol?

    /// The last removal handed to iOS's notification service. Removing is a
    /// synchronous message to that service, so it runs off the main thread;
    /// each removal waits for the one before it, and an add waits for the
    /// last, so a cancel never removes a request scheduled after it.
    private var removal: Task<Void, Never>?

    init(settingsManager: SettingsManager, archive: SessionArchive) {
        self.settingsManager = settingsManager
        self.archive = archive
        languageObserver = NotificationCenter.default.addObserver(
            forName: LanguageManager.languageDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.rescheduleIfNeeded() }
        }
    }

    // MARK: - Public API

    /// Request notification authorization if not yet decided. Idempotent —
    /// safe to call on every settings-toggle flip. Returns the resulting
    /// authorization status so callers can surface a "denied → Settings"
    /// banner if the user said no.
    func requestAuthorizationIfNeeded() async -> UNAuthorizationStatus {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            } catch {
                debugLog("[MorningScheduler] auth request failed: \(error)")
            }
            return await center.notificationSettings().authorizationStatus
        default:
            return settings.authorizationStatus
        }
    }

    /// The daily push at the user's set time. In Fixed mode it is the only
    /// push; in Smart mode it is the fallback behind the wake-triggered one.
    ///
    /// Any existing pending request is replaced before the new one is added,
    /// so a settings change (time, format) takes effect immediately rather
    /// than queueing a stale one alongside a new one. Also run at launch, so
    /// settings that changed without the Notifications page (a CloudKit
    /// pull, Delete All My Data) take effect.
    ///
    /// The settings are read again after the authorization check awaits: a
    /// report turned off, or a `cancelAll` with it (Delete All My Data),
    /// while it waited is not undone by adding the request it had prepared.
    func rescheduleIfNeeded() async {
        guard settingsManager.settings.dailyReportEnabled else { cancelAll(); return }
        let auth = await center.notificationSettings().authorizationStatus
        guard auth == .authorized || auth == .provisional || auth == .ephemeral else { cancelAll(); return }
        let settings = settingsManager.settings
        guard settings.dailyReportEnabled else { cancelAll(); return }
        let time = Calendar.current.dateComponents([.hour, .minute], from: settings.dailyReportFixedTime)
        let request = UNNotificationRequest(
            identifier: Self.notificationIdentifier,
            content: morningContent(),
            trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
        )
        // A request added under the same identifier replaces the pending one.
        await removal?.value
        guard settingsManager.settings.dailyReportEnabled else { return }
        do {
            try await center.add(request)
            debugLog("[MorningScheduler] scheduled morning push for \(time.hour ?? 0):\(time.minute ?? 0)")
        } catch {
            debugLog("[MorningScheduler] schedule failed: \(error)")
        }
    }

    /// Built from the latest overnight session. If there's nothing to show
    /// yet, `buildPayload` falls back to a generic first-reading nudge instead
    /// of skipping — a notification that arrives early in calibration is still
    /// useful.
    private func morningContent() -> UNMutableNotificationContent {
        let (title, body) = Self.buildPayload()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        return content
    }

    /// Cancel any pending morning report, and with `includingDelivered`
    /// clear the ones already shown. Called when the toggle goes off, auth
    /// is revoked or the user's data is deleted. Returns at once; the
    /// removal runs in order behind any earlier one (`removal`).
    func cancelAll(includingDelivered: Bool = false) {
        let identifiers = [Self.notificationIdentifier, Self.wakeTriggeredIdentifier]
        let previous = removal
        removal = Task.detached(priority: .utility) {
            await previous?.value
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
            if includingDelivered { center.removeAllDeliveredNotifications() }
        }
    }

    // MARK: - Wake-triggered push

    /// Identifier for the one-shot wake-triggered notification. Distinct
    /// from the daily-repeating identifier so removing one doesn't drop
    /// the daily fallback's repeat schedule.
    private static let wakeTriggeredIdentifier = "flow.recovery.morningReport.wake"

    /// UserDefaults key tracking the calendar day (startOfDay) on which
    /// the wake-triggered push last fired. Used to gate same-day re-fire
    /// when Apple Watch syncs additional sleep samples after the user
    /// has already received the morning notification.
    private static let wakeTriggeredFiredDateKey = "MorningNotificationScheduler.wakeFiredDate.v1"

    /// Whether today's wake push is settled: it went out carrying this
    /// morning's reading (score or teaser), or a call is building one now.
    /// A push sent before the night was scored is not settled, and one more
    /// may follow that day, replacing it, once the score exists.
    private static let wakeTriggeredSettledKey = "MorningNotificationScheduler.wakeSettled.v1"

    /// Called from the sleep observer in `HealthWriteAndObserve+Sleep` when a fresh
    /// sleep-end sample arrives. Delivers a one-shot morning push within
    /// seconds of detected wake — far closer to the user's actual wake
    /// time than the fixed-time fallback. Idempotent: subsequent observer
    /// fires on the same calendar day are no-ops, so re-syncs of refined
    /// sleep stages don't re-fire the push.
    ///
    /// The fixed-time daily-repeating push stays scheduled as the
    /// fallback. iOS doesn't expose "skip today's occurrence" for a
    /// repeating trigger, so on days where both fire the user gets two
    /// notifications (the wake push first, then the fallback's number-free
    /// "Open Emuqu for this morning's recovery score."); the alternative —
    /// removing today's daily occurrence — would risk dropping the fallback
    /// entirely.
    ///
    /// The settings are read after the authorization check awaits, so a
    /// report turned off meanwhile sends nothing.
    func deliverWakeTriggeredPushIfAppropriate(sleepEnd: Date) async {
        // Fixed means the set time and nothing else.
        guard Self.sendsWakePush(settingsManager.settings) else { return }
        let notificationSettings = await center.notificationSettings()
        let auth = notificationSettings.authorizationStatus
        guard auth == .authorized || auth == .provisional || auth == .ephemeral else { return }
        let settings = settingsManager.settings
        guard Self.sendsWakePush(settings) else { return }
        let today = Calendar.current.startOfDay(for: Date())
        guard Self.isMorningWake(sleepEnd, schedule: settings.sleepSchedule),
              let claim = Self.claimWakePush(today: today, sleepEnd: sleepEnd) else { return }
        let payload = buildPayloadFromArchive(
            settings: settings, previewsHiddenWhileLocked: notificationSettings.showPreviewsSetting != .always
        )
        if claim == .replacingUnscored, !payload.hasReading {
            // Still no score: the number-free push already sent stands.
            Self.settleWakePush(false)
            return
        }
        Self.settleWakePush(payload.hasReading)
        await deliverImmediately(title: payload.title, body: payload.body, today: today, sleepEnd: sleepEnd)
    }

    private static func sendsWakePush(_ settings: UserSettings) -> Bool {
        settings.dailyReportEnabled && settings.dailyReportDelivery == .smart
    }

    /// A wake from 3 hours before the schedule's expected wake to 4 hours
    /// after it. A 3 pm nap or a couch doze that ends after midnight synced
    /// by the Watch is not this morning's wake, and must neither send the
    /// "morning" push nor use up the day's one push.
    private static func isMorningWake(_ sleepEnd: Date, schedule: SleepSchedule) -> Bool {
        let nightStart = schedule.overnightWindowStart(relativeTo: sleepEnd)
        let cutoff = schedule.morningCutoff(forNightStartingAt: nightStart)
        return sleepEnd >= cutoff.addingTimeInterval(-7 * 3600) && sleepEnd <= cutoff
    }

    /// What a claimed wake push is.
    private enum WakeClaim {
        /// The day's first.
        case first
        /// A second one, replacing the number-free push sent before the
        /// night was scored; sent only if the score now exists.
        case replacingUnscored
    }

    /// One wake-triggered push per calendar day, for a fresh wake only, and
    /// at most one more that day when the first went out before the night
    /// was scored. The day is claimed here, settled included, so a call
    /// already building one turns the others away: each batch of Watch sleep
    /// samples starts its own call, and two close together both passed the
    /// check and both sent the alert. Nil when the day is taken.
    ///
    /// Freshness: Apple Watch occasionally back-syncs sleep samples from
    /// previous nights when the user opens the Health app — those carry an
    /// old endDate we don't want firing a notification for.
    private static func claimWakePush(today: Date, sleepEnd: Date) -> WakeClaim? {
        let defaults = UserDefaults.standard
        let claimedToday = (defaults.object(forKey: wakeTriggeredFiredDateKey) as? Date)
            .map { Calendar.current.isDate($0, inSameDayAs: today) } ?? false
        if claimedToday, defaults.bool(forKey: wakeTriggeredSettledKey) { return nil }
        let ageSeconds = Date().timeIntervalSince(sleepEnd)
        guard ageSeconds >= 0, ageSeconds <= 90 * 60 else { return nil } // 90 min window
        defaults.set(today, forKey: wakeTriggeredFiredDateKey)
        defaults.set(true, forKey: wakeTriggeredSettledKey)
        return claimedToday ? .replacingUnscored : .first
    }

    /// Records whether today's wake push carries this morning's reading.
    private static func settleWakePush(_ hasReading: Bool) {
        UserDefaults.standard.set(hasReading, forKey: wakeTriggeredSettledKey)
    }

    private func deliverImmediately(title: String, body: String, today: Date, sleepEnd: Date) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: Self.wakeTriggeredIdentifier,
            content: content,
            trigger: nil // deliver immediately
        )
        await removal?.value
        guard Self.sendsWakePush(settingsManager.settings) else { return }
        do {
            try await center.add(request)
            debugLog("[MorningScheduler] wake-triggered push delivered for sleepEnd=\(sleepEnd)")
        } catch {
            // Not sent, so the day is open again for the next wake signal.
            UserDefaults.standard.removeObject(forKey: Self.wakeTriggeredFiredDateKey)
            debugLog("[MorningScheduler] wake-triggered schedule failed: \(error)")
        }
    }

    /// A wake push's text, and whether it carries this morning's reading
    /// (the score or the teaser) rather than the number-free nudge.
    private struct WakePayload {
        let title: String
        let body: String
        let hasReading: Bool
    }

    /// Variant of `buildPayload` that doesn't require an RRCollector —
    /// reads directly from the scheduler's `archive`. Used by the sleep
    /// observer's wake-triggered push path, where no collector
    /// reference is in scope.
    private func buildPayloadFromArchive(settings: UserSettings, previewsHiddenWhileLocked: Bool) -> WakePayload {
        let title = "Emuqu"
        // The score is looked for first: the teaser said "Your recovery is
        // in." on mornings with no reading at all.
        guard let reading = Self.todaysReading(in: archive) else {
            return WakePayload(title: title, body: String(localized: "Open Emuqu for this morning's recovery score.", bundle: LanguageManager.appBundle), hasReading: false)
        }
        let scoreInt = reading.score
        let format = Self.resolvedFormat(
            settings.dailyReportFormat, archive: archive,
            previewsHiddenWhileLocked: previewsHiddenWhileLocked, feelingGiven: reading.feelingGiven
        )
        guard format == .full else {
            return WakePayload(title: title, body: String(localized: "Your recovery is in.", bundle: LanguageManager.appBundle), hasReading: true)
        }
        let prescription = Self.shortPrescription(for: ScoreVerdict(score: Double(scoreInt)), goHardAllowed: reading.goHardAllowed)
        return WakePayload(title: title, body: String(localized: "Recovery \(scoreInt) · \(prescription)", bundle: LanguageManager.appBundle), hasReading: true)
    }

    /// `.auto` shows the full number once there are 30 nights of overnight
    /// readings, one per day, not 30 archive entries of any kind (workouts and
    /// naps counted), and only when iOS hides notification previews until
    /// the phone is unlocked (`previewsHiddenWhileLocked`: Show Previews set
    /// to When Unlocked or Never). The score is health data and Auto is the
    /// default, which the user never chose; with previews shown on the Lock
    /// Screen it stays a teaser. `.full` is the user's explicit choice and
    /// shows the number regardless. The count comes off a lock-safe snapshot —
    /// raw `index` reads outside `archiveLock` race locked mutations.
    ///
    /// Auto also waits for the morning's feeling (`feelingGiven`): the app
    /// asks how you feel before it shows the score, so the answer is not
    /// anchored to the number, and a push carrying the score first would
    /// undo that.
    static func resolvedFormat(
        _ format: UserSettings.DailyReportFormat, archive: SessionArchive, previewsHiddenWhileLocked: Bool, feelingGiven: Bool
    ) -> UserSettings.DailyReportFormat {
        switch format {
        case .full: .full
        case .teaser: .teaser
        case .auto:
            autoShowsTheScore(
                previewsHiddenWhileLocked: previewsHiddenWhileLocked, feelingGiven: feelingGiven, nights: overnightNights(in: archive)
            ) ? .full : .teaser
        }
    }

    /// Auto's rule: the score only behind a locked screen that hides
    /// previews, after the morning's feeling is given, once 30 nights of
    /// readings stand behind it.
    nonisolated static func autoShowsTheScore(previewsHiddenWhileLocked: Bool, feelingGiven: Bool, nights: Int) -> Bool {
        previewsHiddenWhileLocked && feelingGiven && nights >= 30
    }

    private static func overnightNights(in archive: SessionArchive) -> Int {
        let calendar = Calendar.current
        let nights = archive.store.entries
            .filter { $0.sessionType == .overnight && $0.isReliableForHRVAggregates }
            .map { calendar.startOfDay(for: $0.date) }
        return Set(nights).count
    }

    /// Only surface a number if it belongs to THIS morning's reading. The
    /// most-recent scored overnight is *yesterday's* until today's session is
    /// recorded and processed — a notification that shows yesterday's score
    /// reads as a bug. Gated on the session's wake time
    /// (endDate) falling in today; nil means the caller falls back to a
    /// number-free nudge until this morning's reading exists.
    ///
    /// The same choice the dashboard hero makes
    /// (`DashboardSessionPolicy.latestOvernightComplete`): only readings
    /// reliable for HRV aggregates (not `.insufficient` / `.preSleep`), and
    /// the longest of the night's sessions first, so the push and the
    /// dashboard show the same number.
    ///
    /// With the score comes whether that night's feeling has been given, and
    /// whether the push may say to train hard (`goHardAllowed(for:)`).
    private static func todaysReading(in archive: SessionArchive) -> (score: Int, feelingGiven: Bool, goHardAllowed: Bool)? {
        let calendar = Calendar.current
        let entries = archive.store.entries
            .filter { $0.sessionType == .overnight && $0.isReliableForHRVAggregates && calendar.isDateInToday($0.endDate ?? $0.date) }
            .sorted { recordedSeconds($0) > recordedSeconds($1) }
            .prefix(7)
        for entry in entries {
            if let session = archive.retrieveLightweightOrLog(entry.sessionId), session.recoveryScore != nil {
                return reading(of: session)
            }
        }
        return nil
    }

    /// The reading a scored session gives; nil when its score is not a finite
    /// number, which takes the no-score path.
    private static func reading(of session: HRVSession) -> (score: Int, feelingGiven: Bool, goHardAllowed: Bool)? {
        guard let score = session.recoveryScore.flatMap({ ScoreVerdict.shownScore($0 * 10) }) else { return nil }
        return (score, session.morningFeeling != nil, goHardAllowed(for: session))
    }

    /// Whether the push may say to train hard (`TrainingAdviceGate.allowsHardDay`),
    /// on the load frozen with the morning.
    nonisolated static func goHardAllowed(for session: HRVSession) -> Bool {
        guard let score10 = session.recoveryScore else { return false }
        return TrainingAdviceGate.allowsHardDay(
            recoveryScore: score10 * 10, breakdown: session.scoreBreakdown, load: .about(session, live: nil)
        )
    }

    private static func recordedSeconds(_ entry: SessionArchiveEntry) -> TimeInterval {
        (entry.endDate ?? entry.date).timeIntervalSince(entry.date)
    }

    // MARK: - Payload builder

    /// Returns (title, body) for the **fixed-time daily fallback** push.
    ///
    /// This push uses a repeating `UNCalendarNotificationTrigger`; iOS freezes
    /// its content at schedule time and replays it unchanged every morning. It
    /// therefore must NOT embed today's recovery score — a baked-in number is
    /// correct for at most one day, then silently shows a stale ("yesterday's")
    /// value on every later fire. So this fallback is
    /// deliberately number-free. The actual score is carried by the live
    /// wake-triggered push (`buildPayloadFromArchive`), which is rebuilt fresh
    /// each morning and gated to today's session.
    /// `nonisolated static` so the number-free property can be
    /// asserted by a test. It returns a constant and reads no instance state;
    /// a "no baked-in score" rule that is documented but pinned nowhere
    /// is how a stale-score bug gets in.
    nonisolated static func buildPayload() -> (String, String) {
        ("Emuqu", String(localized: "Open Emuqu for this morning's recovery score.", bundle: LanguageManager.appBundle))
    }

    /// Short one-line prescription per verdict band. Voice
    /// rules: observe-don't-diagnose, suggest-not-prescribe for
    /// health, prescribe for training. All are <60 chars to fit on the
    /// lock-screen notification preview without truncation.
    /// An Excellent score says to train hard only when `goHardAllowed`;
    /// otherwise it reads as a good one.
    nonisolated static func shortPrescription(for verdict: ScoreVerdict, goHardAllowed: Bool) -> String {
        let bundle = LanguageManager.appBundle
        switch verdict {
        case .excellent where goHardAllowed:
            return String(localized: "A high score — a good day to train hard.", bundle: bundle)
        case .excellent, .good:
            return String(localized: "A good score — normal training fits today.", bundle: bundle)
        case .fair:
            return String(localized: "A middling score — see how you feel.", bundle: bundle)
        case .payAttention:
            return String(localized: "A lowish score — consider an easy day.", bundle: bundle)
        case .low:
            return String(localized: "A low score — consider skipping intensity.", bundle: bundle)
        case .veryLow:
            return String(localized: "A very low score — a rest day may help.", bundle: bundle)
        }
    }
}
