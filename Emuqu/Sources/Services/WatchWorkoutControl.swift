import Foundation

/// Answers every request the Watch makes of the iPhone app: start, stop,
/// pause, resume and acknowledge a workout, and toggle voice chat.
///
/// Installed by `LaunchRegistration` before the WCSession activates, so a
/// request that wakes the app in the background reaches the recorder whether
/// or not the root view ever appears, and a queued request delivered on
/// activation finds its handler. Each handler resolves what it acts on when
/// the request arrives, so nothing is built at install.
///
/// A start is refused, with the reason the Watch words in its own language,
/// for an unknown sport, a user the paywall would stop on the phone
/// (`needsUnlock`), a collector not built yet (`phoneNotReady`), a strap
/// recording on its own (`strapBusy`) and a workout already recording or
/// saving (`workoutInProgress`). The start itself runs on the next main-actor
/// turn, after the reply; a throw there is logged on the phone.
@MainActor
struct WatchWorkoutControl {
    private let bridge: WatchConnectivityBridge
    private let recorderBox: RecorderBox
    private let collectorBox: CollectorBox
    private let voiceChat: @MainActor () -> VoiceConversationController
    private let hasAcceptedAIDisclaimer: @MainActor () -> Bool
    private let hasAccess: @MainActor () -> Bool

    init(_ dependencies: AppDependencies) {
        let (app, services, assistant) = (dependencies.app, dependencies.services, dependencies.assistant)
        bridge = services.watchConnectivityBridge
        recorderBox = app.recorderBox
        collectorBox = app.collectorBox
        voiceChat = { assistant.voiceConversationController }
        hasAcceptedAIDisclaimer = { assistant.assistantViewModel.hasAcceptedDisclaimer }
        hasAccess = { services.storeKitManager.grantsAccess }
    }

    /// Wires every Watch → iPhone handler on the bridge, and mirrors the
    /// phone's strap to the Watch when the collector already exists.
    func install() {
        bridge.onStartVoiceChatFromWatch = { toggleVoiceChat() }
        bridge.onStartWorkoutFromWatch = { sportRaw, targetZone in start(sportRaw: sportRaw, targetZone: targetZone) }
        bridge.onStopWorkoutFromWatch = { tappedAt in stop(tappedAt: tappedAt) }
        bridge.onPauseWorkoutFromWatch = { tappedAt in pause(tappedAt: tappedAt) }
        bridge.onResumeWorkoutFromWatch = { tappedAt in resume(tappedAt: tappedAt) }
        bridge.onAcknowledgeFinishedFromWatch = { tappedAt in acknowledgeFinished(tappedAt: tappedAt) }
        if let polar = collectorBox.collector?.polarManager { bridge.mirrorStrapState(from: polar) }
        let collectorState = collectorBox.collector == nil ? "not yet bound" : "bound"
        debugLog("[WatchControl] handlers installed (collector \(collectorState))", level: .info)
    }

    // MARK: - Refusals

    /// `.needsUnlock` when the paywall would stop this user on the phone.
    /// Every Watch request that starts something on the phone asks this.
    private func accessRefusal() -> WatchControlRefusal? {
        StoreKitManager.paywallEnabled && !hasAccess() ? .needsUnlock : nil
    }

    /// A workout recording or still being saved on the phone.
    private static func isBusy(_ recorder: WorkoutRecorder) -> Bool {
        switch recorder.lifecycle.phase {
        case .recording, .finalizing: true
        case .idle, .finished, .failed: false
        }
    }

    // MARK: - Handlers

    /// `toggle()`, not `start()`, so a second tap on the Watch also ends the
    /// conversation. Never before the AI disclaimer; the bridge tells the
    /// Watch that one.
    private func toggleVoiceChat() -> WatchControlRefusal? {
        if let refusal = accessRefusal() { return refusal }
        guard hasAcceptedAIDisclaimer() else { return nil }
        voiceChat().toggle()
        return nil
    }

    /// Why a start cannot go ahead is answered before it runs, so the Watch
    /// shows the reason. The Watch starts with the strap as its source, and
    /// a start refuses a strap that records on its own
    /// (`WorkoutHRSourceResolver`). The recorder is bound here when no screen
    /// has bound it yet: the Watch can ask before the phone UI has ever shown
    /// the Fitness tab.
    private func start(sportRaw: String, targetZone: Int?) -> WatchControlRefusal? {
        let collector = collectorBox.collector
        let facts = StartFacts(
            sport: Sport(rawValue: sportRaw), needsUnlock: accessRefusal() != nil,
            phoneReady: collector != nil, strapRecordsOnItsOwn: collector?.polarManager.isRecordingOnDevice ?? false
        )
        if let refusal = Self.refusal(before: facts) { return refused(refusal) }
        guard let sport = facts.sport, let collector, let recorder = boundRecorder(over: collector) else { return refused(.phoneNotReady) }
        guard !Self.isBusy(recorder) else { return refused(.workoutInProgress) }
        debugLog("[WatchControl] start from Watch accepted sport=\(sportRaw)", level: .info)
        Task { @MainActor in Self.run(recorder, sport: sport, targetZone: targetZone) }
        return nil
    }

    /// What a Watch start meets when it arrives, before the recorder is bound.
    struct StartFacts: Equatable {
        var sport: Sport?
        var needsUnlock: Bool
        var phoneReady: Bool
        var strapRecordsOnItsOwn: Bool
    }

    /// The first refusal `facts` call for, in the order the Watch is told
    /// them; nil when the start may bind the recorder and go on.
    nonisolated static func refusal(before facts: StartFacts) -> WatchControlRefusal? {
        guard facts.sport != nil else { return .unknownSport }
        guard !facts.needsUnlock else { return .needsUnlock }
        guard facts.phoneReady else { return .phoneNotReady }
        guard !facts.strapRecordsOnItsOwn else { return .strapBusy }
        return nil
    }

    private func refused(_ refusal: WatchControlRefusal) -> WatchControlRefusal {
        debugLog("[WatchControl] start from Watch refused: \(refusal)", level: .info)
        return refusal
    }

    /// The app's one recorder, bound over the collector's core when no
    /// screen has bound it yet (`bind` does nothing once bound).
    private func boundRecorder(over collector: RRCollector) -> WorkoutRecorder? {
        recorderBox.bind(core: collector.recordingCore, conversation: voiceChat())
        return recorderBox.recorder
    }

    /// No Start tap preceded this start, so what the tap path would find
    /// built (`prepareStart`) is built here.
    private static func run(_ recorder: WorkoutRecorder, sport: Sport, targetZone: Int?) {
        recorder.targetZone = targetZone
        recorder.prepareStart(for: sport)
        do {
            try recorder.start(sport: sport, source: .strap, intervalPlan: nil, thresholds: [], route: nil)
        } catch {
            debugLog("[WatchControl] start from Watch failed: \(error.localizedDescription)", level: .warning)
        }
    }

    /// A Watch stop applies only mid-workout; every other phase ignores it.
    private func stop(tappedAt: Date?) -> WatchControlRefusal? {
        guard let recorder = recorderBox.recorder, case .recording = recorder.lifecycle.phase else { return nil }
        Task { await recorder.stop(requestedStop: tappedAt) }
        return nil
    }

    private func pause(tappedAt: Date?) -> WatchControlRefusal? {
        recorderBox.recorder?.pauseFromWatch(tappedAt: tappedAt)
        return nil
    }

    private func resume(tappedAt: Date?) -> WatchControlRefusal? {
        recorderBox.recorder?.resumeFromWatch(tappedAt: tappedAt)
        return nil
    }

    /// The recorder clears its summary; `FitnessTabView` hears the
    /// notification and closes its sheet.
    private func acknowledgeFinished(tappedAt: Date?) -> WatchControlRefusal? {
        recorderBox.recorder?.acknowledgeFinishedFromWatch(tappedAt: tappedAt)
        let userInfo: [AnyHashable: Any]? = tappedAt.map { [WatchConnectivityBridge.stopTappedAtKey: $0] }
        NotificationCenter.default.post(name: .watchAcknowledgedFinished, object: nil, userInfo: userInfo)
        return nil
    }
}
