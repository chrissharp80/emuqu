@testable import Emuqu
import SwiftUI
import XCTest

/// Snapshot coverage for the screens the suite had never rendered.
///
/// ## Why these
///
/// The view layer is checked by rendering it, and whatever is never rendered is
/// checked by nobody: half of `Emuqu/Sources/Views` sat at 0%, including the
/// Record tab's panels, the settings pages, the export screen and the sensor
/// sheet. Those are not decorative — the Record panels decide what the user is
/// offered mid-session, and the settings pages write the values everything else
/// reads. A rendering crash or a blank screen there is a broken app, and
/// nothing in the suite would have said so.
///
/// Every input is frozen (`SnapshotFixtures.anchor`, or a fixed interval
/// before the render for a view that reads the clock itself), because a
/// reference image built from `Date()` re-renders differently tomorrow and
/// teaches people to ignore the failure. Settings are on fresh-install
/// defaults and the collector reads an empty archive; `StoreKitManager`,
/// `CloudKitSyncManager`, `LanguageManager` and `VoiceConversationController`
/// have no injectable instance and are the shared ones.
///
/// The settings pages, the export screen, the sensors sheet and troubleshooting are render-checked (`assertRenders`), not pixel-compared: their
/// navigation chrome (large titles, sheet bars, the tab bar) settles at
/// different offsets from run to run, so a reference would fail on timing
/// alone. The check still builds and draws each whole screen.
@MainActor
final class UncoveredScreenSnapshotTests: XCTestCase {
    /// Settings of the test's own on fresh-install defaults for every test
    /// (`useDefaultSettings`), so the pictures do not depend on the host's
    /// settings and the host's are never written.
    override func setUp() async throws {
        try await super.setUp()
        useDefaultSettings()
    }

    /// The environment a screen needs to render outside the app.
    private func hosted(_ view: some View) -> some View {
        NavigationStack { view }
            .environment(SnapshotFixtures.collector())
            .environment(AppDependencies.current.app.settingsManager)
            .environment(StoreKitManager.shared)
            .environment(LanguageManager.shared)
            .environment(SnapshotFixtures.syncManager())
            .environment(VoiceConversationController.shared)
            .environment(ArchiveSignal())
            .environment(MorningCoordination())
            .environment(DeviceStatus())
            .environment(StreamingLifecycle())
            .environment(SessionState())
    }

    // MARK: - Settings pages

    func testProfileSettingsRenders() {
        assertRenders(of: hosted(ProfileSettingsPage()), named: "uncovered-settings-profile")
    }

    func testSleepSettingsRenders() {
        assertRenders(of: hosted(SleepSettingsPage()), named: "uncovered-settings-sleep")
    }

    func testDataSettingsRenders() {
        assertRenders(of: hosted(DataSettingsPage()), named: "uncovered-settings-data")
    }

    func testCustomTagsRenders() {
        assertRenders(of: hosted(CustomTagsPage()), named: "uncovered-settings-custom-tags")
    }

    // MARK: - Data in and out

    func testExportDataRenders() {
        assertRenders(of: hosted(ExportDataView()), named: "uncovered-export-data")
    }

    // MARK: - Sensors

    func testSensorManagementRenders() {
        assertRenders(of: hosted(SensorManagementSheet(polarManager: SnapshotFixtures.polarManager(), onDismiss: {})), named: "uncovered-sensor-management")
    }

    func testOnboardingSensorPageRenders() {
        assertSnapshot(of: hosted(OnboardingSensorPage(advance: {})), named: "uncovered-onboarding-sensor")
    }

    // MARK: - Recording status

    func testDeviceRecordingStatusRenders() {
        assertSnapshot(
            // The view counts elapsed time from its own clock, so the start
            // is a fixed 3 h 12 min before the render rather than a date.
            of: hosted(DeviceRecordingStatus(
                deviceStatus: recordingDeviceStatus(),
                persistedStartTime: Date().addingTimeInterval(-(3 * 3_600 + 12 * 60))
            )),
            named: "uncovered-device-recording-status"
        )
    }

    func testOvernightStreamingStatusRenders() {
        let lifecycle = StreamingLifecycle()
        lifecycle.isOvernightStreaming = true
        lifecycle.streamingElapsedSeconds = 3 * 3_600 + 12 * 60
        assertSnapshot(
            of: hosted(OvernightStreamingStatus(
                streamingLifecycle: lifecycle,
                polarManager: SnapshotFixtures.polarManager(),
                strapBackup: .recording
            )),
            named: "uncovered-overnight-streaming-status"
        )
    }

    func testDeviceInfoPanelRenders() {
        assertSnapshot(of: hosted(DeviceInfoPanelObserving(polarManager: SnapshotFixtures.polarManager())), named: "uncovered-device-info-panel")
    }

    // MARK: - Detail and troubleshooting screens

    func testRecoveryScoreDetailRenders() {
        assertSnapshot(
            of: hosted(RecoveryScoreDetailView(
                session: SnapshotFixtures.overnightSession(),
                result: SnapshotFixtures.analysisResult(),
                recentSessions: (0 ..< 6).map { SnapshotFixtures.overnightSession(dayOffset: -$0) },
                baselineStats: nil,
                totalSessionCount: 42
            )),
            named: "uncovered-recovery-score-detail"
        )
    }

    /// With the crash report row hidden: whether it shows depends on a crash
    /// report file on the device running the tests.
    func testTroubleshootingRenders() {
        assertRenders(of: hosted(TroubleshootingPage(crashReportCleared: true)), named: "uncovered-troubleshooting")
    }

    func testWorkoutPreflightRenders() {
        assertSnapshot(
            of: hosted(
                WorkoutPreflightView(
                    collector: SnapshotFixtures.collector(),
                    recorder: recordingRecorder(),
                    onStart: { _, _, _, _, _, _ in }
                )
                .environment(WorkoutPlanModel())
            ),
            named: "uncovered-workout-preflight"
        )
    }

    func testFitnessRecordingRenders() {
        assertSnapshot(
            of: hosted(FitnessRecordingView(recorder: recordingRecorder(), onStop: {})),
            named: "uncovered-fitness-recording"
        )
    }

    // MARK: - Record panels

    func testOvernightRecordingPanelRenders() {
        // The panel reads the persisted recording marker; another test can leave one behind.
        isolateFromHostRecordingState()
        assertSnapshot(of: hosted(panels().overnightRecordingSection), named: "uncovered-panel-overnight")
    }

    func testQuickReadingPanelRenders() {
        isolateFromHostRecordingState()
        assertSnapshot(of: hosted(panels().quickReadingSection), named: "uncovered-panel-quick-reading")
    }

    // MARK: - Morning reanalysis

    func testReanalysisControlsRender() {
        let session = SnapshotFixtures.overnightSession()
        let result = SnapshotFixtures.analysisResult()
        let controls = MorningReanalysisControls(
            vm: MorningResultsViewModel(session: session, result: result),
            sessionBox: HeapValue(session),
            resultBox: HeapValue(result),
            collector: SnapshotFixtures.collector(),
            sessionReanalysis: AppDependencies.current.collection.sessionReanalysis,
            settingsManager: AppDependencies.current.app.settingsManager,
            onReanalyze: nil,
            onReanalyzeAt: nil,
            onApplyManualResult: nil,
            exportURL: .constant(nil),
            isManualWindowMode: .constant(false),
            manualResult: .constant(nil),
            manualPickMessage: .constant(nil),
            strapMergeWorking: .constant(false),
            strapMergeMessage: .constant(nil),
            pendingWindowMethod: .constant(nil),
            reanalysisDeclined: .constant(false)
        )
        assertSnapshot(of: hosted(controls.windowSelectionMethodSection), named: "uncovered-reanalysis-controls")
    }

    // MARK: - Helpers

    /// The Record tab's panels, wired to idle state: what the user sees before
    /// anything is recording.
    private func panels() -> RecordPanels {
        RecordPanels(
            collector: SnapshotFixtures.collector(),
            deviceStatus: recordingDeviceStatus(),
            morningCoordination: MorningCoordination(),
            streamingLifecycle: StreamingLifecycle(),
            sessionState: SessionState(),
            settingsManager: AppDependencies.current.app.settingsManager,
            screenWake: ScreenWakeController(setIdleTimerDisabled: { _ in }, screen: { nil }),
            isActivelyRecording: false,
            isBatteryLow: false,
            isBatteryCritical: false,
            startOvernightRecording: {},
            startLinkedRecording: { _ in },
            pauseRecording: {},
            resumeRecording: {},
            finalizeFromPause: {},
            stopAndFetch: {},
            discardRecording: { _ in },
            discardPausedNight: {},
            startStreaming: { _ in },
            stopStreaming: {},
            extendedCaptureMode: .constant(.both),
            selectedTags: .constant([]),
            sessionNotes: .constant(""),
            fetchFailed: .constant(false),
            showingDiscardConfirm: .constant(false),
            isDiscarding: false,
            breathingAudio: BreathingAudioManager(dependencies: .current)
        )
    }

    /// The live workout screen, rendered from a recorder in its default state:
    /// what the user sees in the first seconds of a workout, before any sample
    /// has landed.
    private func recordingRecorder() -> WorkoutRecorder {
        WorkoutRecorder(core: SnapshotFixtures.collector().recordingCore, conversation: VoiceConversationController.shared, services: WorkoutServices(.current))
    }

    /// A strap mid-recording, so the status views draw their populated state
    /// rather than their empty one.
    private func recordingDeviceStatus() -> DeviceStatus {
        let status = DeviceStatus()
        status.isDeviceConnected = true
        status.connectedDeviceType = .h10
        status.isRecordingOnDevice = true
        status.recordingState = .recording
        status.batteryLevel = 82
        return status
    }
}

// MARK: - Every other screen, within a phone's stack

/// The screens no other test draws, each drawn whole at a tall size with
/// realistic content, so the stack check in `assertRenders` measures every
/// screen a user can open. A screen that overflows an iPhone's stack fails
/// here instead of crashing on a phone. The three UIKit wrappers (mail
/// composer, share sheet, PDF preview) are system controllers and draw no
/// SwiftUI of their own.
extension UncoveredScreenSnapshotTests {
    private var tall: CGSize { CGSize(width: SnapshotTesting.defaultSize.width, height: 2_400) }

    private func check<V: View>(_ view: @autoclosure () -> V, _ name: String, line: UInt = #line) {
        assertRenders(of: hosted(view()), named: "stack-\(name)", size: tall, line: line)
    }

    // MARK: Settings and More

    func testMoreMenuFitsThePhoneStack() { check(MoreMenuView(scrollToTopToken: UUID()), "more-menu") }
    func testAboutFitsThePhoneStack() { check(AboutFlowView(), "about") }
    func testAppearanceFitsThePhoneStack() { check(AppearancePage(), "appearance") }
    func testLanguageFitsThePhoneStack() { check(LanguagePage(), "language") }
    func testPerformanceSettingsFitsThePhoneStack() { check(PerformanceSettingsPage(), "performance-settings") }
    func testMetricExplanationsFitsThePhoneStack() { check(MetricExplanationsView(), "metric-explanations") }
    func testSampleDataFitsThePhoneStack() { check(SampleDataPage(), "sample-data") }
    func testTermsOfUseFitsThePhoneStack() { check(TermsOfUseView(), "terms") }
    func testTrialReminderFitsThePhoneStack() { check(TrialReminderView(onEvent: { _ in }), "trial-reminder") }
    func testAvatarPickerFitsThePhoneStack() { check(AvatarPickerView(settingsManager: AppDependencies.current.app.settingsManager), "avatar-picker") }

    func testLongestLicenseFitsThePhoneStack() throws {
        let longest = try XCTUnwrap(OpenSourceLicenseTexts.documents.max { $0.text.count < $1.text.count })
        check(LicenseTextView(document: longest), "license")
    }

    // MARK: Help

    func testFullestHelpCategoryFitsThePhoneStack() throws {
        let categories = HelpContent.englishCategories(forAge: nil)
        let fullest = try XCTUnwrap(categories.max { $0.articles.count < $1.articles.count })
        check(HelpCategoryView(category: fullest), "help-category")
    }

    func testLongestHelpArticleFitsThePhoneStack() throws {
        let articles = HelpContent.englishCategories(forAge: nil).flatMap(\.articles)
        let longest = try XCTUnwrap(articles.max { $0.sections.count < $1.sections.count })
        check(HelpArticleView(article: longest), "help-article")
    }

    // MARK: Onboarding

    func testOnboardingWelcomeFitsThePhoneStack() { check(OnboardingWelcomePage(advance: {}), "onboarding-welcome") }
    func testOnboardingValuePropFitsThePhoneStack() { check(OnboardingValuePropPage(advance: {}), "onboarding-value") }
    func testOnboardingProfileFitsThePhoneStack() { check(OnboardingProfilePage(advance: {}), "onboarding-profile") }
    func testOnboardingHealthFitsThePhoneStack() { check(OnboardingHealthPage(advance: {}), "onboarding-health") }
    func testOnboardingBackupFitsThePhoneStack() { check(OnboardingBackupPage(advance: {}), "onboarding-backup") }

    // MARK: Scores and readings

    func testRecoveryScoreExplainerFitsThePhoneStack() { check(RecoveryScoreExplainerSheet(onDone: {}), "score-explainer") }
    func testScoreArchitectureChangeFitsThePhoneStack() { check(ScoreArchitectureChangeSheet(isPresented: .constant(true)), "score-change") }
    func testPreScorePromptFitsThePhoneStack() { check(PreScorePromptView(onComplete: { _, _ in }), "pre-score-prompt") }

    func testReadinessExplainFitsThePhoneStack() {
        let readiness = LiveReadiness(
            score: 64, morningRecovery: 72, morningReadiness: 70, hoursSinceMorning: 6,
            acuteFatigueLoad: 140, todayTrimp: 95, acuteChronicRatio: 1.3, adviceLoad: nil,
            pulledDownByTodaysTraining: true, todayPrimaryWorkout: nil
        )
        check(ReadinessExplainView(readiness: readiness, onViewMorningReport: {}), "readiness-explain")
    }

    func testDaySummaryFitsThePhoneStack() {
        let sessions = [SnapshotFixtures.overnightSession(), SnapshotFixtures.workoutSession()]
        check(DaySummarySheet(date: SnapshotFixtures.anchor, sessions: sessions, onDelete: { _ in true }), "day-summary")
    }

    func testCompareToHistoryFitsThePhoneStack() {
        check(MetricCompareToHistorySheet(metric: .timeDomain(.rmssd), archive: SnapshotFixtures.collector().archive), "compare-history")
    }

    func testTagPickerFitsThePhoneStack() {
        check(TagPickerSheet(selectedTags: .constant(Set(ReadingTag.systemTags.prefix(3))), availableTags: ReadingTag.systemTags), "tag-picker")
    }

    func testSleepRangeFitsThePhoneStack() {
        let range = PendingRange(start: SnapshotFixtures.anchor, end: SnapshotFixtures.anchor.addingTimeInterval(1_800))
        check(SleepRangeSheet(purpose: .addSleep, range: range, canConfirm: { _ in true }, onConfirm: { _ in }, onCancel: {}), "sleep-range")
    }

    func testSplitSegmentFitsThePhoneStack() {
        let start = SnapshotFixtures.anchor
        let split = PendingSplit(segmentId: UUID(), segmentStart: start, segmentEnd: start.addingTimeInterval(7_200), atTime: start.addingTimeInterval(3_600))
        check(SplitSegmentSheet(split: split, onConfirm: { _ in }, onCancel: {}), "split-segment")
    }

    func testCitationFitsThePhoneStack() { check(CitationQuickView(session: SnapshotFixtures.overnightSession()), "citation") }

    // MARK: Workouts and sensors

    func testGPXPreviewFitsThePhoneStack() {
        let payload = GPXPreviewPayload(
            url: FileManager.default.temporaryDirectory.appendingPathComponent("run.gpx"),
            track: SnapshotFixtures.track(points: 240), session: SnapshotFixtures.workoutSession(), unreadableNewer: 0
        )
        check(GPXPreviewSheet(payload: payload, onSend: {}), "gpx-preview")
    }

    func testHealthWorkoutImportFitsThePhoneStack() {
        let health = AppDependencies.current.collection.healthKitManager
        let importer = HealthWorkoutImporter(access: health.access, training: health.training, heartRate: health.heartRate)
        check(HealthWorkoutImportSheet(importer: importer, archive: SnapshotFixtures.collector().archive, onImported: {}), "health-import")
    }

    func testBroadcasterDisclosureFitsThePhoneStack() {
        check(BroadcasterDisclosureSheet(onAccept: {}, onDecline: {}), "broadcaster-disclosure")
    }

    func testDeviceInfoPanelFitsThePhoneStack() {
        check(DeviceInfoPanelView(
            deviceType: .h10, batteryLevel: 64, batteryLastChangedAt: SnapshotFixtures.anchor, specRecordingHours: 400,
            firmwareVersion: "3.2.0", hasStoredExercise: true, storedExerciseDate: SnapshotFixtures.anchor,
            lastConnectedTime: SnapshotFixtures.anchor
        ), "device-info")
    }

    // MARK: Assistant

    func testAssistantChatFitsThePhoneStack() { check(AssistantChatView(title: "Flo"), "assistant-chat") }
    func testAssistantSettingsFitsThePhoneStack() { check(AIAssistantSettingsPage(), "assistant-settings") }
    func testDisclaimerFitsThePhoneStack() { check(DisclaimerSheet(isPresented: .constant(true), onAccept: {}), "assistant-disclaimer") }
    func testProviderConsentFitsThePhoneStack() { check(ProviderConsentSheet(provider: .anthropic, onAccept: {}, onDecline: {}), "provider-consent") }

    func testAPIKeyEditorFitsThePhoneStack() throws {
        let provider = try XCTUnwrap(AppDependencies.current.providers.providerRegistry.allProviders.first(where: \.requiresKey))
        check(APIKeyEditorView(provider: provider, onChange: {}), "api-key-editor")
    }

    func testCoachModelPickerFitsThePhoneStack() {
        check(CoachModelPickerSheet(registry: AppDependencies.current.providers.providerRegistry), "coach-model-picker")
    }

    func testCoachContextDetailFitsThePhoneStack() { check(CoachContextDetailSheet(kind: .recovery), "coach-context") }

    func testCoachSuggestedPromptsFitsThePhoneStack() {
        let categories = (1 ... 6).map { i in (category: "Category \(i)", prompts: (1 ... 6).map { "How did my recovery change over the last \($0 * i) days?" }) }
        check(CoachSuggestedPromptsSheet(categories: categories, onPick: { _ in }), "coach-prompts")
    }

    func testPromptAuditFitsThePhoneStack() { check(LLMPromptAuditView(), "prompt-audit") }

    func testPromptAuditDetailFitsThePhoneStack() {
        let entry = LLMRequestAudit.Entry(
            id: UUID(), provider: "Anthropic", model: "claude", sentAt: SnapshotFixtures.anchor,
            systemPrompt: String(repeating: "You are Flo, the app's assistant. ", count: 200),
            messagesJSON: String(repeating: "{\"role\":\"user\",\"content\":\"How did I sleep?\"},", count: 100),
            toolsJSON: String(repeating: "{\"name\":\"get_sleep\"},", count: 60),
            responseText: String(repeating: "You slept 7 hours with a steady heart rate. ", count: 80)
        )
        check(LLMPromptAuditDetailView(entry: entry), "prompt-audit-detail")
    }

    // MARK: Diagnostics

    func testArchiveDiagnosticsFitsThePhoneStack() { check(ArchiveDiagnosticsView(), "archive-diagnostics") }
    func testKeyboardCaptureFitsThePhoneStack() { check(KeyboardCaptureView(), "keyboard-capture") }

    func testMetricKitHistoryFitsThePhoneStack() {
        let payloads: [[String: Any]] = (0 ..< 30).map { i in
            ["kind": i.isMultiple(of: 2) ? "crash" : "hang", "received_at": "2026-12-0\(i % 9 + 1)", "summary": "Payload \(i)",
             "begin": "2026-12-01", "end": "2026-12-02"]
        }
        check(MetricKitHistoryView(payloads: payloads), "metrickit-history")
    }

    func testMemoryTraceFitsThePhoneStack() {
        let trace: [[String: Any]] = (0 ..< 60).map { i in
            ["kind": "memory", "received_at": "2026-12-04T0\(i % 9):00:00Z", "peak_memory_bytes": Double(300_000_000 + i * 1_000_000),
             "exit_background": ["memory": i], "exit_foreground": ["watchdog": 1]]
        }
        check(MemoryTraceView(trace: trace), "memory-trace")
    }

    func testStorageAuditDetailFitsThePhoneStack() {
        let rows = (0 ..< 40).map { i in
            SessionStorageDiagnostic.SessionReport(
                sessionId: UUID(), date: SnapshotFixtures.anchor.addingTimeInterval(Double(-i) * 86_400), sessionType: .overnight,
                recoveryScore: 7.2, archiveFileSize: 1_200_000, archiveBeatCount: 28_000, backupBeatCount: 28_000,
                status: .archivedFull, analysisSummary: "RMSSD 52.0, score 7.2"
            )
        }
        let report = SessionStorageDiagnostic.Report(
            totalSessions: 40, archivedFullCount: 40, backupOnlyCount: 0, bothPresentCount: 40, neitherCount: 0,
            unreadableCount: 0, sessions: rows, archiveTotalBytes: 48_000_000, backupTotalBytes: 30_000_000, orphanedBackupIds: []
        )
        check(RRStorageAuditDetailView(report: report), "storage-audit")
    }
}
