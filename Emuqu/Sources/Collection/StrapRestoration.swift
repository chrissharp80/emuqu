import CoreBluetooth
import Foundation
import UIKit

/// Continues an overnight recording iOS ended, when iOS launches the app in
/// the background for the strap.
///
/// The Polar SDK's central carries a restore identifier
/// (`PolarSDKFactory.restoreIdentifier`), so iOS relaunches the app for a
/// strap it held a link to after ending the app (memory pressure while the
/// phone is locked, say). Apple asks a scene-based app to build that central
/// on every launch it should restore on: "launchOptions is always nil on
/// launch … pass it to init(delegate:queue:options:) on every launch". This
/// builds it, through the strap connect, only when such a launch has a night
/// to continue; any other launch has no link worth taking back, and building
/// the central at launch is otherwise avoided (`RRCollector.boot()`).
///
/// The night continues through the machinery the "Session Interrupted"
/// alert's Resume uses, so no beat is lost or counted twice: the night is
/// rebuilt from its backup and kept paused in the archive
/// (`SessionRecoveryCoordinator.recoverToPausedState`), then a segment linked
/// to it starts streaming (`CollectorSessionControl.resumeOvernightStreaming`).
/// Arming the strap for that segment downloads what the strap recorded across
/// the gap first and lists it as a rescue (`IdLedger.strapRescues`), merged
/// into the night when it ends. While this runs it holds the session's
/// recovery claim (`InterruptedWorkoutAutoRecovery`), and the launch alert
/// waits for it (`EmuquApp.checkForInterruptedSession`). When it cannot run,
/// or stops partway, what is left is the alert (nothing restored) or the
/// paused night on the Record tab, with Resume and Done.
///
/// Only a background launch continues the night: a launch the user made
/// shows the alert, which asks them. The application state read in
/// `application(_:didFinishLaunchingWithOptions:)` can say `.background` for
/// a launch from the icon too, because no scene is connected yet, so the
/// continuation checks again before it touches the night: a scene in the
/// foreground hands the night back to the alert
/// (`NightContinuation.Outcome.leftToTheAlert`). Only a user who already
/// allowed Bluetooth reaches the central, so no prompt can appear.
@MainActor
struct StrapRestoration {
    /// What a launch does about the strap.
    enum Decision: Equatable {
        /// The user opened the app; the launch alert offers the night.
        case foregroundLaunch
        case bluetoothNotAllowed
        case noRecording
        /// A workout, a quick reading or a strap-only recording, none of
        /// which a streamed segment continues.
        case notAnOvernightStream
        /// The user had ended the night; it was being saved.
        case recordingEnded
        /// Interrupted longer ago than `SessionConstants.maxResumableSessionAge`,
        /// measured from the last backup write (`Inputs.interruptedAt`).
        case tooOld
        /// The user dismissed this night's alert.
        case dismissed
        /// Resuming would record behind the paywall.
        case noAccess
        case noKnownStrap
        case restore(sessionId: UUID, deviceId: String)
    }

    /// The facts a launch decides on, read once.
    struct Inputs {
        var launchedInBackground: Bool
        var bluetoothAuthorization: CBManagerAuthorization
        var recording: PersistedRecordingState?
        /// When the recording last wrote its backup, the latest the app is
        /// known to have been recording; nil when the backup index has no
        /// row or cannot be read, and the night's start stands in.
        var interruptedAt: Date?
        var isDismissed: Bool
        var hasAccess: Bool
        var lastStrapId: String?
        var now: Date
    }

    /// How long the continuation waits for the strap to connect. No Apple
    /// figure: iOS relaunched the app for an event on a link it held, so the
    /// strap is in range, and a connect that has not answered in a minute is
    /// left to the alert. Kept well under the 150 s the launch alert waits on
    /// a recovery claim.
    static let connectionWaitSeconds: TimeInterval = 60

    private let discovery: StrapDiscoveryCoordinator
    private let pairings: StrapPairings
    /// Resolved only for a night to continue: the collector's recovery and
    /// session control are built on first use, and most launches need neither.
    private let night: @MainActor () -> NightContinuation.Parts
    private let readRecording: () -> PersistedRecordingState?
    private let lastBackupTime: (UUID) -> Date?
    private let isDismissed: (UUID) -> Bool
    private let hasAccess: @MainActor () -> Bool

    init(
        discovery: StrapDiscoveryCoordinator,
        pairings: StrapPairings,
        night: @escaping @MainActor () -> NightContinuation.Parts,
        hasAccess: @escaping @MainActor () -> Bool,
        readRecording: @escaping () -> PersistedRecordingState? = PersistedRecordingState.load,
        lastBackupTime: @escaping (UUID) -> Date? = StrapRestoration.storedLastBackupTime,
        isDismissed: @escaping (UUID) -> Bool = PersistedRecordingState.isDismissed
    ) {
        self.discovery = discovery
        self.pairings = pairings
        self.night = night
        self.hasAccess = hasAccess
        self.readRecording = readRecording
        self.lastBackupTime = lastBackupTime
        self.isDismissed = isDismissed
    }

    /// The last backup write of a session, read straight off the backup
    /// index (lockless, as at launch the crash forensics read it); nil, and
    /// logged, when the index cannot be read.
    nonisolated static func storedLastBackupTime(_ sessionId: UUID) -> Date? {
        let summary = attempt("StrapRestore.lastBackupTime") { try RawRRBackup.terminationForensicsSummary(for: sessionId) }
        return summary??.lastBackupTime
    }

    /// The restoration over the app's collector: its strap's discovery and
    /// pairings, and the parts a continued night goes through.
    static func app(collector: RRCollector, hasAccess: @escaping @MainActor () -> Bool) -> StrapRestoration {
        let polar = collector.polarManager
        let night: @MainActor () -> NightContinuation.Parts = {
            NightContinuation.Parts(
                archive: collector.archive, link: polar.link, recovery: collector.recovery, control: collector.control,
                userOpenedApp: { NightContinuation.aSceneIsInForeground() }
            )
        }
        return StrapRestoration(discovery: polar.discovery, pairings: polar.pairings, night: night, hasAccess: hasAccess)
    }

    // MARK: - Deciding

    nonisolated static func decide(_ inputs: Inputs) -> Decision {
        guard inputs.launchedInBackground else { return .foregroundLaunch }
        guard inputs.bluetoothAuthorization == .allowedAlways else { return .bluetoothNotAllowed }
        guard let recording = inputs.recording else { return .noRecording }
        guard isOvernightStream(recording) else { return .notAnOvernightStream }
        guard recording.stopRequestedAt == nil else { return .recordingEnded }
        let interruptedFor = inputs.now.timeIntervalSince(inputs.interruptedAt ?? recording.startTime)
        guard interruptedFor < SessionConstants.maxResumableSessionAge else { return .tooOld }
        guard !inputs.isDismissed else { return .dismissed }
        guard inputs.hasAccess else { return .noAccess }
        guard let deviceId = inputs.lastStrapId else { return .noKnownStrap }
        return .restore(sessionId: recording.sessionId, deviceId: deviceId)
    }

    /// A night or nap the app was streaming: the persisted phase is the one
    /// the stream's start and a resumed segment write.
    nonisolated static func isOvernightStream(_ recording: PersistedRecordingState) -> Bool {
        let streamedTypes: Set<SessionType> = [.overnight, .nap]
        return streamedTypes.contains(recording.sessionType)
            && recording.phase == RecordingPhase.overnightStreaming.description
    }

    // MARK: - Acting

    /// Decides, logs the decision, and on `.restore` claims the night, asks
    /// for the strap (which builds the SDK's central with the restore
    /// identifier) and continues the night on a task of its own.
    @discardableResult
    func restoreIfNeeded(launchedInBackground: Bool) -> Decision {
        let decision = Self.decide(inputs(launchedInBackground: launchedInBackground))
        debugLog("[StrapRestore] launch decision: \(decision)", level: .info)
        guard case let .restore(sessionId, deviceId) = decision, let recording = readRecording() else { return decision }
        guard InterruptedWorkoutAutoRecovery.claim(sessionId) else {
            debugLog("[StrapRestore] night \(sessionId.uuidString.prefix(8)) already being recovered; not continued", level: .info)
            return decision
        }
        discovery.connect(deviceId: deviceId)
        let continuation = NightContinuation(parts: night(), sessionId: sessionId, sessionType: recording.sessionType)
        Task { await continuation.run() }
        return decision
    }

    private func inputs(launchedInBackground: Bool) -> Inputs {
        let recording = readRecording()
        return Inputs(
            launchedInBackground: launchedInBackground,
            bluetoothAuthorization: CBManager.authorization,
            recording: recording,
            interruptedAt: recording.flatMap { lastBackupTime($0.sessionId) },
            isDismissed: recording.map { isDismissed($0.sessionId) } ?? false,
            hasAccess: hasAccess(),
            lastStrapId: pairings.lastConnectedDeviceId,
            now: Date()
        )
    }
}

/// One night's continuation after a background relaunch: wait for the
/// strap, rebuild the night paused, start a segment linked to it. Holds the
/// night's recovery claim until it ends, and a background task assertion so
/// the rebuild is not cut short by a suspension the app could have avoided.
@MainActor
struct NightContinuation {
    /// How far the continuation got.
    enum Outcome: Equatable {
        /// A scene came to the foreground before the night was touched: the
        /// user opened the app, so the launch alert asks them.
        case leftToTheAlert
        /// The strap did not connect in time; nothing was touched, so the
        /// launch alert offers the night.
        case strapNotBack
        /// The rebuild did not leave a paused night (`PausedRecovery`).
        case notPaused(SessionRecoveryCoordinator.PausedRecovery)
        /// The night is paused on the Record tab; the segment did not start.
        case pausedOnly
        /// A segment linked to the night is streaming.
        case resumed
    }

    /// What a continued night goes through: the archive whose launch boot
    /// it waits for, the strap's link, the rebuild and the resume, and
    /// whether the user has the app open.
    struct Parts {
        let archive: SessionArchive
        let link: StrapLinkControl
        let recovery: SessionRecoveryCoordinator
        let control: CollectorSessionControl
        let userOpenedApp: @MainActor () -> Bool
    }

    /// How often the strap wait looks for a scene in the foreground, so a
    /// launch the user makes during the wait reaches the alert within this.
    static let foregroundCheckSeconds: TimeInterval = 1

    let parts: Parts
    let sessionId: UUID
    let sessionType: SessionType

    func run() async {
        let assertion = BackgroundTaskAssertion(name: "StrapRestoration.continueNight")
        defer {
            assertion.end()
            InterruptedWorkoutAutoRecovery.end(sessionId)
        }
        await LaunchArchiveBoot.start(parts.archive).value
        let outcome = await continueNight()
        debugLog("[StrapRestore] night \(sessionId.uuidString.prefix(8)) after relaunch: \(outcome)", level: outcome == .resumed ? .info : .warning)
    }

    private func continueNight() async -> Outcome {
        if let untouched = await strapBeforeRebuild() { return untouched }
        let paused = await parts.recovery.recoverToPausedState(sessionId, sessionType: sessionType)
        guard paused == .paused else { return .notPaused(paused) }
        guard !parts.userOpenedApp(), await strapConnected() else { return .pausedOnly }
        do {
            try parts.control.resumeOvernightStreaming(linkedSessionId: sessionId)
            return .resumed
        } catch {
            debugLog("[StrapRestore] segment after relaunch not started: \(error)", level: .warning)
            return .pausedOnly
        }
    }

    /// Waits for the strap in slices, looking for the user between them.
    /// Nil once the strap is connected with the app still in the background;
    /// otherwise why the night is left as it was.
    private func strapBeforeRebuild() async -> Outcome? {
        let deadline = Date().addingTimeInterval(StrapRestoration.connectionWaitSeconds)
        while !parts.userOpenedApp() {
            let slice = min(deadline, Date().addingTimeInterval(Self.foregroundCheckSeconds))
            if await parts.link.awaitConnection(until: slice) {
                return parts.userOpenedApp() ? .leftToTheAlert : nil
            }
            if Date() >= deadline || Task.isCancelled { return .strapNotBack }
        }
        return .leftToTheAlert
    }

    private func strapConnected() async -> Bool {
        let deadline = Date().addingTimeInterval(StrapRestoration.connectionWaitSeconds)
        return await parts.link.awaitConnection(until: deadline)
    }

    /// Whether any connected scene is in the foreground: the user opened
    /// the app (or is opening it), as a background relaunch connects none
    /// there.
    static func aSceneIsInForeground() -> Bool {
        isForeground(UIApplication.shared.connectedScenes.map(\.activationState))
    }

    nonisolated static func isForeground(_ states: [UIScene.ActivationState]) -> Bool {
        states.contains { $0 == .foregroundActive || $0 == .foregroundInactive }
    }
}
