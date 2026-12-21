@testable import Emuqu
import SwiftUI
import XCTest

/// Every view in the app, and every view's body, stays small enough to copy
/// onto the stack.
///
/// In a Debug build each unoptimized generic frame that builds or updates a
/// view reserves stack the size of the view's value and of its body's value,
/// and SwiftUI nests dozens of those frames while it presents a sheet. The
/// workout summary's body measured 37.5 KB while every card was held inline,
/// and presenting it after a workout ran out the iPhone's main-thread stack.
/// The simulator's stack is larger, so no other test shows that crash.
/// Sessions held in state live on the heap (`HeapState`, `HeapValue`), and
/// large screens hold their sections and cards in `AnyView`, which keeps its
/// content on the heap.
///
/// The list is every non-generic `struct X: View` declared in `Emuqu/Sources`
/// that a test can name; `testEveryViewIsMeasured` fails when one is missing.
@MainActor
final class ViewSizeTests: XCTestCase {
    /// More than four times below the 37.5 KB body that exhausted the stack.
    private static let limit = 8_192

    private static let measured: [(name: String, view: Int, body: Int)] = [
        ("AIAssistantSettingsPage", MemoryLayout<AIAssistantSettingsPage>.size, MemoryLayout<AIAssistantSettingsPage.Body>.size),
        ("APIKeyEditorView", MemoryLayout<APIKeyEditorView>.size, MemoryLayout<APIKeyEditorView.Body>.size),
        ("AboutFlowView", MemoryLayout<AboutFlowView>.size, MemoryLayout<AboutFlowView.Body>.size),
        ("AcknowledgementsView", MemoryLayout<AcknowledgementsView>.size, MemoryLayout<AcknowledgementsView.Body>.size),
        ("AddTagSheet", MemoryLayout<AddTagSheet>.size, MemoryLayout<AddTagSheet.Body>.size),
        ("AdvancedDataControlsPage", MemoryLayout<AdvancedDataControlsPage>.size, MemoryLayout<AdvancedDataControlsPage.Body>.size),
        ("AppearancePage", MemoryLayout<AppearancePage>.size, MemoryLayout<AppearancePage.Body>.size),
        ("ArchiveDiagnosticsView", MemoryLayout<ArchiveDiagnosticsView>.size, MemoryLayout<ArchiveDiagnosticsView.Body>.size),
        ("AssistantChatView", MemoryLayout<AssistantChatView>.size, MemoryLayout<AssistantChatView.Body>.size),
        ("AvatarPickerView", MemoryLayout<AvatarPickerView>.size, MemoryLayout<AvatarPickerView.Body>.size),
        ("BiometricsSettingsPage", MemoryLayout<BiometricsSettingsPage>.size, MemoryLayout<BiometricsSettingsPage.Body>.size),
        ("BreathingMandalaView", MemoryLayout<BreathingMandalaView>.size, MemoryLayout<BreathingMandalaView.Body>.size),
        ("BroadcasterDisclosureSheet", MemoryLayout<BroadcasterDisclosureSheet>.size, MemoryLayout<BroadcasterDisclosureSheet.Body>.size),
        ("CapacityExplanationPopover", MemoryLayout<CapacityExplanationPopover>.size, MemoryLayout<CapacityExplanationPopover.Body>.size),
        ("ChartTooltip", MemoryLayout<ChartTooltip>.size, MemoryLayout<ChartTooltip.Body>.size),
        ("ChatBubble", MemoryLayout<ChatBubble>.size, MemoryLayout<ChatBubble.Body>.size),
        ("ChatInputBar", MemoryLayout<ChatInputBar>.size, MemoryLayout<ChatInputBar.Body>.size),
        ("CitationQuickView", MemoryLayout<CitationQuickView>.size, MemoryLayout<CitationQuickView.Body>.size),
        ("CoachHomeV2View", MemoryLayout<CoachHomeV2View>.size, MemoryLayout<CoachHomeV2View.Body>.size),
        ("CoachContextDetailSheet", MemoryLayout<CoachContextDetailSheet>.size, MemoryLayout<CoachContextDetailSheet.Body>.size),
        ("CoachModelPickerSheet", MemoryLayout<CoachModelPickerSheet>.size, MemoryLayout<CoachModelPickerSheet.Body>.size),
        ("CoachSuggestedPromptsSheet", MemoryLayout<CoachSuggestedPromptsSheet>.size, MemoryLayout<CoachSuggestedPromptsSheet.Body>.size),
        ("ConfidencePip", MemoryLayout<ConfidencePip>.size, MemoryLayout<ConfidencePip.Body>.size),
        ("ConnectionPanel", MemoryLayout<ConnectionPanel>.size, MemoryLayout<ConnectionPanel.Body>.size),
        ("ContributorChip", MemoryLayout<ContributorChip>.size, MemoryLayout<ContributorChip.Body>.size),
        ("CrashLogView", MemoryLayout<CrashLogView>.size, MemoryLayout<CrashLogView.Body>.size),
        ("CustomTagsPage", MemoryLayout<CustomTagsPage>.size, MemoryLayout<CustomTagsPage.Body>.size),
        ("DashboardMorningFeelingChip", MemoryLayout<DashboardMorningFeelingChip>.size, MemoryLayout<DashboardMorningFeelingChip.Body>.size),
        ("DashboardV2View", MemoryLayout<DashboardV2View>.size, MemoryLayout<DashboardV2View.Body>.size),
        ("DataSettingsPage", MemoryLayout<DataSettingsPage>.size, MemoryLayout<DataSettingsPage.Body>.size),
        ("Day14ParticleBloom", MemoryLayout<Day14ParticleBloom>.size, MemoryLayout<Day14ParticleBloom.Body>.size),
        ("DebugLogView", MemoryLayout<DebugLogView>.size, MemoryLayout<DebugLogView.Body>.size),
        ("DeleteAllDataPage", MemoryLayout<DeleteAllDataPage>.size, MemoryLayout<DeleteAllDataPage.Body>.size),
        ("DetailLabelValueRow", MemoryLayout<DetailLabelValueRow>.size, MemoryLayout<DetailLabelValueRow.Body>.size),
        ("DeviceInfoPanelObserving", MemoryLayout<DeviceInfoPanelObserving>.size, MemoryLayout<DeviceInfoPanelObserving.Body>.size),
        ("DeviceInfoPanelView", MemoryLayout<DeviceInfoPanelView>.size, MemoryLayout<DeviceInfoPanelView.Body>.size),
        ("DeviceRecordingStatus", MemoryLayout<DeviceRecordingStatus>.size, MemoryLayout<DeviceRecordingStatus.Body>.size),
        ("DiagnosticCard", MemoryLayout<DiagnosticCard>.size, MemoryLayout<DiagnosticCard.Body>.size),
        ("DisclaimerSectionView", MemoryLayout<DisclaimerSectionView>.size, MemoryLayout<DisclaimerSectionView.Body>.size),
        ("DisclaimerSheet", MemoryLayout<DisclaimerSheet>.size, MemoryLayout<DisclaimerSheet.Body>.size),
        ("DiscoverTrailsView", MemoryLayout<DiscoverTrailsView>.size, MemoryLayout<DiscoverTrailsView.Body>.size),
        ("EmptyState", MemoryLayout<EmptyState>.size, MemoryLayout<EmptyState.Body>.size),
        ("EntryHistoryRow", MemoryLayout<EntryHistoryRow>.size, MemoryLayout<EntryHistoryRow.Body>.size),
        ("ErrorCatalogView", MemoryLayout<ErrorCatalogView>.size, MemoryLayout<ErrorCatalogView.Body>.size),
        ("ExportDataView", MemoryLayout<ExportDataView>.size, MemoryLayout<ExportDataView.Body>.size),
        ("FetchProgressCard", MemoryLayout<FetchProgressCard>.size, MemoryLayout<FetchProgressCard.Body>.size),
        ("FitnessPostSummaryView", MemoryLayout<FitnessPostSummaryView>.size, MemoryLayout<FitnessPostSummaryView.Body>.size),
        ("FitnessRecordingView", MemoryLayout<FitnessRecordingView>.size, MemoryLayout<FitnessRecordingView.Body>.size),
        ("FitnessTabView", MemoryLayout<FitnessTabView>.size, MemoryLayout<FitnessTabView.Body>.size),
        ("FloSetupCard", MemoryLayout<FloSetupCard>.size, MemoryLayout<FloSetupCard.Body>.size),
        ("FrequencyBandsView", MemoryLayout<FrequencyBandsView>.size, MemoryLayout<FrequencyBandsView.Body>.size),
        ("GPXPreviewSheet", MemoryLayout<GPXPreviewSheet>.size, MemoryLayout<GPXPreviewSheet.Body>.size),
        ("GetMeBackBrightnessPanel", MemoryLayout<GetMeBackBrightnessPanel>.size, MemoryLayout<GetMeBackBrightnessPanel.Body>.size),
        ("GetMeBackView", MemoryLayout<GetMeBackView>.size, MemoryLayout<GetMeBackView.Body>.size),
        ("HRVDetailV2View", MemoryLayout<HRVDetailV2View>.size, MemoryLayout<HRVDetailV2View.Body>.size),
        ("HRVMetricCell", MemoryLayout<HRVMetricCell>.size, MemoryLayout<HRVMetricCell.Body>.size),
        ("HealthDisclaimerView", MemoryLayout<HealthDisclaimerView>.size, MemoryLayout<HealthDisclaimerView.Body>.size),
        ("HealthWorkoutImportSheet", MemoryLayout<HealthWorkoutImportSheet>.size, MemoryLayout<HealthWorkoutImportSheet.Body>.size),
        ("HeartRateChartView", MemoryLayout<HeartRateChartView>.size, MemoryLayout<HeartRateChartView.Body>.size),
        ("HeatAcclimationCard", MemoryLayout<HeatAcclimationCard>.size, MemoryLayout<HeatAcclimationCard.Body>.size),
        ("HelpArticleView", MemoryLayout<HelpArticleView>.size, MemoryLayout<HelpArticleView.Body>.size),
        ("HelpCategoryView", MemoryLayout<HelpCategoryView>.size, MemoryLayout<HelpCategoryView.Body>.size),
        ("HelpMethodologyHeader", MemoryLayout<HelpMethodologyHeader>.size, MemoryLayout<HelpMethodologyHeader.Body>.size),
        ("HistoryCalendarView", MemoryLayout<HistoryCalendarView>.size, MemoryLayout<HistoryCalendarView.Body>.size),
        ("DaySummarySheet", MemoryLayout<DaySummarySheet>.size, MemoryLayout<DaySummarySheet.Body>.size),
        ("HistoryView", MemoryLayout<HistoryView>.size, MemoryLayout<HistoryView.Body>.size),
        ("ImportDataView", MemoryLayout<ImportDataView>.size, MemoryLayout<ImportDataView.Body>.size),
        ("ImportInfoRow", MemoryLayout<ImportInfoRow>.size, MemoryLayout<ImportInfoRow.Body>.size),
        ("InsightBulletRow", MemoryLayout<InsightBulletRow>.size, MemoryLayout<InsightBulletRow.Body>.size),
        ("InterruptedRecordingCard", MemoryLayout<InterruptedRecordingCard>.size, MemoryLayout<InterruptedRecordingCard.Body>.size),
        ("KeyboardCaptureView", MemoryLayout<KeyboardCaptureView>.size, MemoryLayout<KeyboardCaptureView.Body>.size),
        ("LFHFRatioRow", MemoryLayout<LFHFRatioRow>.size, MemoryLayout<LFHFRatioRow.Body>.size),
        ("LLMPromptAuditView", MemoryLayout<LLMPromptAuditView>.size, MemoryLayout<LLMPromptAuditView.Body>.size),
        ("LLMPromptAuditDetailView", MemoryLayout<LLMPromptAuditDetailView>.size, MemoryLayout<LLMPromptAuditDetailView.Body>.size),
        ("LanguagePage", MemoryLayout<LanguagePage>.size, MemoryLayout<LanguagePage.Body>.size),
        ("LegendItem", MemoryLayout<LegendItem>.size, MemoryLayout<LegendItem.Body>.size),
        ("LicenseTextView", MemoryLayout<LicenseTextView>.size, MemoryLayout<LicenseTextView.Body>.size),
        ("LiveDataPanel", MemoryLayout<LiveDataPanel>.size, MemoryLayout<LiveDataPanel.Body>.size),
        ("LiveStatsCard", MemoryLayout<LiveStatsCard>.size, MemoryLayout<LiveStatsCard.Body>.size),
        ("LiveWaveformView", MemoryLayout<LiveWaveformView>.size, MemoryLayout<LiveWaveformView.Body>.size),
        ("LoadTrajectoryLoader", MemoryLayout<LoadTrajectoryLoader>.size, MemoryLayout<LoadTrajectoryLoader.Body>.size),
        ("LoadTrajectoryView", MemoryLayout<LoadTrajectoryView>.size, MemoryLayout<LoadTrajectoryView.Body>.size),
        ("LostSessionsView", MemoryLayout<LostSessionsView>.size, MemoryLayout<LostSessionsView.Body>.size),
        ("MainTabView", MemoryLayout<MainTabView>.size, MemoryLayout<MainTabView.Body>.size),
        ("MemoryTraceView", MemoryLayout<MemoryTraceView>.size, MemoryLayout<MemoryTraceView.Body>.size),
        ("MetricCompareToHistorySheet", MemoryLayout<MetricCompareToHistorySheet>.size, MemoryLayout<MetricCompareToHistorySheet.Body>.size),
        ("MetricExplanationPopover", MemoryLayout<MetricExplanationPopover>.size, MemoryLayout<MetricExplanationPopover.Body>.size),
        ("MetricExplanationsView", MemoryLayout<MetricExplanationsView>.size, MemoryLayout<MetricExplanationsView.Body>.size),
        ("MetricInfoSheet", MemoryLayout<MetricInfoSheet>.size, MemoryLayout<MetricInfoSheet.Body>.size),
        ("MetricKitHistoryView", MemoryLayout<MetricKitHistoryView>.size, MemoryLayout<MetricKitHistoryView.Body>.size),
        ("MetricPreviewCard", MemoryLayout<MetricPreviewCard>.size, MemoryLayout<MetricPreviewCard.Body>.size),
        ("ModeToggleCard", MemoryLayout<ModeToggleCard>.size, MemoryLayout<ModeToggleCard.Body>.size),
        ("ModelOptionRow", MemoryLayout<ModelOptionRow>.size, MemoryLayout<ModelOptionRow.Body>.size),
        ("ModesSettingsPage", MemoryLayout<ModesSettingsPage>.size, MemoryLayout<ModesSettingsPage.Body>.size),
        ("MoreMenuView", MemoryLayout<MoreMenuView>.size, MemoryLayout<MoreMenuView.Body>.size),
        ("MorningFeelingBadge", MemoryLayout<MorningFeelingBadge>.size, MemoryLayout<MorningFeelingBadge.Body>.size),
        ("MorningFeelingPrompt", MemoryLayout<MorningFeelingPrompt>.size, MemoryLayout<MorningFeelingPrompt.Body>.size),
        ("MorningProcessingCard", MemoryLayout<MorningProcessingCard>.size, MemoryLayout<MorningProcessingCard.Body>.size),
        ("MorningResultsView", MemoryLayout<MorningResultsView>.size, MemoryLayout<MorningResultsView.Body>.size),
        ("NarrativeCard", MemoryLayout<NarrativeCard>.size, MemoryLayout<NarrativeCard.Body>.size),
        ("NotificationsSettingsPage", MemoryLayout<NotificationsSettingsPage>.size, MemoryLayout<NotificationsSettingsPage.Body>.size),
        ("OnboardingBackupPage", MemoryLayout<OnboardingBackupPage>.size, MemoryLayout<OnboardingBackupPage.Body>.size),
        ("OnboardingHealthPage", MemoryLayout<OnboardingHealthPage>.size, MemoryLayout<OnboardingHealthPage.Body>.size),
        ("OnboardingProfilePage", MemoryLayout<OnboardingProfilePage>.size, MemoryLayout<OnboardingProfilePage.Body>.size),
        ("OnboardingSensorPage", MemoryLayout<OnboardingSensorPage>.size, MemoryLayout<OnboardingSensorPage.Body>.size),
        ("OnboardingValuePropPage", MemoryLayout<OnboardingValuePropPage>.size, MemoryLayout<OnboardingValuePropPage.Body>.size),
        ("OnboardingView", MemoryLayout<OnboardingView>.size, MemoryLayout<OnboardingView.Body>.size),
        ("OnboardingWelcomePage", MemoryLayout<OnboardingWelcomePage>.size, MemoryLayout<OnboardingWelcomePage.Body>.size),
        ("OpenStreetMapAttribution", MemoryLayout<OpenStreetMapAttribution>.size, MemoryLayout<OpenStreetMapAttribution.Body>.size),
        ("OvernightHRChartCanvas", MemoryLayout<OvernightHRChartCanvas>.size, MemoryLayout<OvernightHRChartCanvas.Body>.size),
        ("OvernightHRVChartCanvas", MemoryLayout<OvernightHRVChartCanvas>.size, MemoryLayout<OvernightHRVChartCanvas.Body>.size),
        ("OvernightStatCard", MemoryLayout<OvernightStatCard>.size, MemoryLayout<OvernightStatCard.Body>.size),
        ("OvernightStreamingStatus", MemoryLayout<OvernightStreamingStatus>.size, MemoryLayout<OvernightStreamingStatus.Body>.size),
        ("PaywallView", MemoryLayout<PaywallView>.size, MemoryLayout<PaywallView.Body>.size),
        ("PeakCapacityCard", MemoryLayout<PeakCapacityCard>.size, MemoryLayout<PeakCapacityCard.Body>.size),
        ("PerformanceSettingsPage", MemoryLayout<PerformanceSettingsPage>.size, MemoryLayout<PerformanceSettingsPage.Body>.size),
        ("PermissionsSettingsPage", MemoryLayout<PermissionsSettingsPage>.size, MemoryLayout<PermissionsSettingsPage.Body>.size),
        ("PoincarePlotView", MemoryLayout<PoincarePlotView>.size, MemoryLayout<PoincarePlotView.Body>.size),
        ("PreScorePromptView", MemoryLayout<PreScorePromptView>.size, MemoryLayout<PreScorePromptView.Body>.size),
        ("PrefabQuestionChips", MemoryLayout<PrefabQuestionChips>.size, MemoryLayout<PrefabQuestionChips.Body>.size),
        ("PrivacyPolicyView", MemoryLayout<PrivacyPolicyView>.size, MemoryLayout<PrivacyPolicyView.Body>.size),
        ("ProbableCauseRow", MemoryLayout<ProbableCauseRow>.size, MemoryLayout<ProbableCauseRow.Body>.size),
        ("ProfileSettingsPage", MemoryLayout<ProfileSettingsPage>.size, MemoryLayout<ProfileSettingsPage.Body>.size),
        ("ProviderConsentSheet", MemoryLayout<ProviderConsentSheet>.size, MemoryLayout<ProviderConsentSheet.Body>.size),
        ("PurchaseStatusView", MemoryLayout<PurchaseStatusView>.size, MemoryLayout<PurchaseStatusView.Body>.size),
        ("QuickResultsCard", MemoryLayout<QuickResultsCard>.size, MemoryLayout<QuickResultsCard.Body>.size),
        ("RRStorageAuditDetailView", MemoryLayout<RRStorageAuditDetailView>.size, MemoryLayout<RRStorageAuditDetailView.Body>.size),
        ("ReadinessExplainView", MemoryLayout<ReadinessExplainView>.size, MemoryLayout<ReadinessExplainView.Body>.size),
        ("ReadingTagSelector", MemoryLayout<ReadingTagSelector>.size, MemoryLayout<ReadingTagSelector.Body>.size),
        ("RebuildFromHealthSection", MemoryLayout<RebuildFromHealthSection>.size, MemoryLayout<RebuildFromHealthSection.Body>.size),
        ("RecapCard", MemoryLayout<RecapCard>.size, MemoryLayout<RecapCard.Body>.size),
        ("RecentStrip", MemoryLayout<RecentStrip>.size, MemoryLayout<RecentStrip.Body>.size),
        ("RecordSelectedSessionHeader", MemoryLayout<RecordSelectedSessionHeader>.size, MemoryLayout<RecordSelectedSessionHeader.Body>.size),
        ("RecordSessionSelector", MemoryLayout<RecordSessionSelector>.size, MemoryLayout<RecordSessionSelector.Body>.size),
        ("RecordVerificationSection", MemoryLayout<RecordVerificationSection>.size, MemoryLayout<RecordVerificationSection.Body>.size),
        ("RecordView", MemoryLayout<RecordView>.size, MemoryLayout<RecordView.Body>.size),
        ("RecoverSessionFromStrapButton", MemoryLayout<RecoverSessionFromStrapButton>.size, MemoryLayout<RecoverSessionFromStrapButton.Body>.size),
        ("RecoverableDataCard", MemoryLayout<RecoverableDataCard>.size, MemoryLayout<RecoverableDataCard.Body>.size),
        ("RecoveredRouteFromWatchButton", MemoryLayout<RecoveredRouteFromWatchButton>.size, MemoryLayout<RecoveredRouteFromWatchButton.Body>.size),
        ("RecoveredWorkoutReviewCard", MemoryLayout<RecoveredWorkoutReviewCard>.size, MemoryLayout<RecoveredWorkoutReviewCard.Body>.size),
        ("RecoveredWorkoutTrimControl", MemoryLayout<RecoveredWorkoutTrimControl>.size, MemoryLayout<RecoveredWorkoutTrimControl.Body>.size),
        ("RecoveryMethodologyView", MemoryLayout<RecoveryMethodologyView>.size, MemoryLayout<RecoveryMethodologyView.Body>.size),
        ("RecoveryScoreDetailView", MemoryLayout<RecoveryScoreDetailView>.size, MemoryLayout<RecoveryScoreDetailView.Body>.size),
        ("RecoveryScoreExplainerSheet", MemoryLayout<RecoveryScoreExplainerSheet>.size, MemoryLayout<RecoveryScoreExplainerSheet.Body>.size),
        ("ReportDetailView", MemoryLayout<ReportDetailView>.size, MemoryLayout<ReportDetailView.Body>.size),
        ("ReportSectionPicker", MemoryLayout<ReportSectionPicker>.size, MemoryLayout<ReportSectionPicker.Body>.size),
        ("ReportsListView", MemoryLayout<ReportsListView>.size, MemoryLayout<ReportsListView.Body>.size),
        ("ReportsSheet", MemoryLayout<ReportsSheet>.size, MemoryLayout<ReportsSheet.Body>.size),
        ("ReportsSettingsPage", MemoryLayout<ReportsSettingsPage>.size, MemoryLayout<ReportsSettingsPage.Body>.size),
        ("RetryFetchCard", MemoryLayout<RetryFetchCard>.size, MemoryLayout<RetryFetchCard.Body>.size),
        ("SampleDataBanner", MemoryLayout<SampleDataBanner>.size, MemoryLayout<SampleDataBanner.Body>.size),
        ("SampleDataOfferRow", MemoryLayout<SampleDataOfferRow>.size, MemoryLayout<SampleDataOfferRow.Body>.size),
        ("SampleDataPage", MemoryLayout<SampleDataPage>.size, MemoryLayout<SampleDataPage.Body>.size),
        ("SampleDataSection", MemoryLayout<SampleDataSection>.size, MemoryLayout<SampleDataSection.Body>.size),
        ("SavedRoutesPage", MemoryLayout<SavedRoutesPage>.size, MemoryLayout<SavedRoutesPage.Body>.size),
        ("ScoreArchitectureChangeSheet", MemoryLayout<ScoreArchitectureChangeSheet>.size, MemoryLayout<ScoreArchitectureChangeSheet.Body>.size),
        ("ScoreBreakdownCard", MemoryLayout<ScoreBreakdownCard>.size, MemoryLayout<ScoreBreakdownCard.Body>.size),
        ("ScoreRing", MemoryLayout<ScoreRing>.size, MemoryLayout<ScoreRing.Body>.size),
        ("SensorManagementSheet", MemoryLayout<SensorManagementSheet>.size, MemoryLayout<SensorManagementSheet.Body>.size),
        ("SessionHRVDetailView", MemoryLayout<SessionHRVDetailView>.size, MemoryLayout<SessionHRVDetailView.Body>.size),
        ("SessionTypeFilterBar", MemoryLayout<SessionTypeFilterBar>.size, MemoryLayout<SessionTypeFilterBar.Body>.size),
        ("SettingsView", MemoryLayout<SettingsView>.size, MemoryLayout<SettingsView.Body>.size),
        ("SleepDetailV2View", MemoryLayout<SleepDetailV2View>.size, MemoryLayout<SleepDetailV2View.Body>.size),
        ("SleepRangeSheet", MemoryLayout<SleepRangeSheet>.size, MemoryLayout<SleepRangeSheet.Body>.size),
        ("SleepSettingsPage", MemoryLayout<SleepSettingsPage>.size, MemoryLayout<SleepSettingsPage.Body>.size),
        ("SleepTimelineChart", MemoryLayout<SleepTimelineChart>.size, MemoryLayout<SleepTimelineChart.Body>.size),
        ("SleepTimelineEditorView", MemoryLayout<SleepTimelineEditorView>.size, MemoryLayout<SleepTimelineEditorView.Body>.size),
        ("SplitSegmentSheet", MemoryLayout<SplitSegmentSheet>.size, MemoryLayout<SplitSegmentSheet.Body>.size),
        ("StreamingProgressPanel", MemoryLayout<StreamingProgressPanel>.size, MemoryLayout<StreamingProgressPanel.Body>.size),
        ("SubjectiveReadinessCard", MemoryLayout<SubjectiveReadinessCard>.size, MemoryLayout<SubjectiveReadinessCard.Body>.size),
        ("TachogramView", MemoryLayout<TachogramView>.size, MemoryLayout<TachogramView.Body>.size),
        ("TagChip", MemoryLayout<TagChip>.size, MemoryLayout<TagChip.Body>.size),
        ("TagPickerSheet", MemoryLayout<TagPickerSheet>.size, MemoryLayout<TagPickerSheet.Body>.size),
        ("TermsOfUseView", MemoryLayout<TermsOfUseView>.size, MemoryLayout<TermsOfUseView.Body>.size),
        ("ToastBanner", MemoryLayout<ToastBanner>.size, MemoryLayout<ToastBanner.Body>.size),
        ("TrainingDetailView", MemoryLayout<TrainingDetailView>.size, MemoryLayout<TrainingDetailView.Body>.size),
        ("TrainingLoadCard", MemoryLayout<TrainingLoadCard>.size, MemoryLayout<TrainingLoadCard.Body>.size),
        ("TrainingLoadPausedCard", MemoryLayout<TrainingLoadPausedCard>.size, MemoryLayout<TrainingLoadPausedCard.Body>.size),
        ("TrainingReadinessCard", MemoryLayout<TrainingReadinessCard>.size, MemoryLayout<TrainingReadinessCard.Body>.size),
        ("ReadinessStrip", MemoryLayout<ReadinessStrip>.size, MemoryLayout<ReadinessStrip.Body>.size),
        ("ReadinessStripBar", MemoryLayout<ReadinessStripBar>.size, MemoryLayout<ReadinessStripBar.Body>.size),
        ("TrainingSettingsPage", MemoryLayout<TrainingSettingsPage>.size, MemoryLayout<TrainingSettingsPage.Body>.size),
        ("TrashView", MemoryLayout<TrashView>.size, MemoryLayout<TrashView.Body>.size),
        ("TrendComparisonCard", MemoryLayout<TrendComparisonCard>.size, MemoryLayout<TrendComparisonCard.Body>.size),
        ("TrendComparisonRow", MemoryLayout<TrendComparisonRow>.size, MemoryLayout<TrendComparisonRow.Body>.size),
        ("TrendsV2View", MemoryLayout<TrendsV2View>.size, MemoryLayout<TrendsV2View.Body>.size),
        ("TrialReminderView", MemoryLayout<TrialReminderView>.size, MemoryLayout<TrialReminderView.Body>.size),
        ("TroubleshootingPage", MemoryLayout<TroubleshootingPage>.size, MemoryLayout<TroubleshootingPage.Body>.size),
        ("TypingIndicator", MemoryLayout<TypingIndicator>.size, MemoryLayout<TypingIndicator.Body>.size),
        ("UnreadableReadingState", MemoryLayout<UnreadableReadingState>.size, MemoryLayout<UnreadableReadingState.Body>.size),
        ("VitalsDetailV2View", MemoryLayout<VitalsDetailV2View>.size, MemoryLayout<VitalsDetailV2View.Body>.size),
        ("WearablesSettingsPage", MemoryLayout<WearablesSettingsPage>.size, MemoryLayout<WearablesSettingsPage.Body>.size),
        ("WorkoutFeelingBadge", MemoryLayout<WorkoutFeelingBadge>.size, MemoryLayout<WorkoutFeelingBadge.Body>.size),
        ("WorkoutFeelingPrompt", MemoryLayout<WorkoutFeelingPrompt>.size, MemoryLayout<WorkoutFeelingPrompt.Body>.size),
        ("WorkoutHeroCard", MemoryLayout<WorkoutHeroCard>.size, MemoryLayout<WorkoutHeroCard.Body>.size),
        ("WorkoutKeyStatsCard", MemoryLayout<WorkoutKeyStatsCard>.size, MemoryLayout<WorkoutKeyStatsCard.Body>.size),
        ("WorkoutPreflightView", MemoryLayout<WorkoutPreflightView>.size, MemoryLayout<WorkoutPreflightView.Body>.size),
        ("EffortTagChip", MemoryLayout<EffortTagChip>.size, MemoryLayout<EffortTagChip.Body>.size),
        ("VO2MaxCard", MemoryLayout<VO2MaxCard>.size, MemoryLayout<VO2MaxCard.Body>.size),
        ("VO2MaxDetailSheet", MemoryLayout<VO2MaxDetailSheet>.size, MemoryLayout<VO2MaxDetailSheet.Body>.size),
        ("VO2MaxQuestionView", MemoryLayout<VO2MaxQuestionView>.size, MemoryLayout<VO2MaxQuestionView.Body>.size),
        ("VO2MaxSetupSheet", MemoryLayout<VO2MaxSetupSheet>.size, MemoryLayout<VO2MaxSetupSheet.Body>.size),
        ("VO2MaxTestEntrySheet", MemoryLayout<VO2MaxTestEntrySheet>.size, MemoryLayout<VO2MaxTestEntrySheet.Body>.size),
        ("VO2MaxTrendView", MemoryLayout<VO2MaxTrendView>.size, MemoryLayout<VO2MaxTrendView.Body>.size),
        ("VO2MaxValueView", MemoryLayout<VO2MaxValueView>.size, MemoryLayout<VO2MaxValueView.Body>.size),
        ("VO2MaxHistoryChart", MemoryLayout<VO2MaxHistoryChart>.size, MemoryLayout<VO2MaxHistoryChart.Body>.size),
        ("VO2MaxOriginSection", MemoryLayout<VO2MaxOriginSection>.size, MemoryLayout<VO2MaxOriginSection.Body>.size),
        ("VO2MaxWorkoutList", MemoryLayout<VO2MaxWorkoutList>.size, MemoryLayout<VO2MaxWorkoutList.Body>.size),
        ("VO2WorkoutRowView", MemoryLayout<VO2WorkoutRowView>.size, MemoryLayout<VO2WorkoutRowView.Body>.size),
        ("VO2WorkoutSummaryCard", MemoryLayout<VO2WorkoutSummaryCard>.size, MemoryLayout<VO2WorkoutSummaryCard.Body>.size),
        ("WorkoutEffortTagsCard", MemoryLayout<WorkoutEffortTagsCard>.size, MemoryLayout<WorkoutEffortTagsCard.Body>.size),
        ("WorkoutEffortTagsPicker", MemoryLayout<WorkoutEffortTagsPicker>.size, MemoryLayout<WorkoutEffortTagsPicker.Body>.size),
        ("WorkoutEffortTagsRow", MemoryLayout<WorkoutEffortTagsRow>.size, MemoryLayout<WorkoutEffortTagsRow.Body>.size),
        ("BoundRouteSummary", MemoryLayout<BoundRouteSummary>.size, MemoryLayout<BoundRouteSummary.Body>.size),
        ("CardinalLabel", MemoryLayout<CardinalLabel>.size, MemoryLayout<CardinalLabel.Body>.size),
        ("CoachReportButton", MemoryLayout<CoachReportButton>.size, MemoryLayout<CoachReportButton.Body>.size),
        ("CompassArrow", MemoryLayout<CompassArrow>.size, MemoryLayout<CompassArrow.Body>.size),
        ("IntervalsRow", MemoryLayout<IntervalsRow>.size, MemoryLayout<IntervalsRow.Body>.size),
        ("MetricExplanationRow", MemoryLayout<MetricExplanationRow>.size, MemoryLayout<MetricExplanationRow.Body>.size),
        ("RoutePicker", MemoryLayout<RoutePicker>.size, MemoryLayout<RoutePicker.Body>.size),
        ("SavedRouteCarouselCard", MemoryLayout<SavedRouteCarouselCard>.size, MemoryLayout<SavedRouteCarouselCard.Body>.size),
        ("SavedRouteRow", MemoryLayout<SavedRouteRow>.size, MemoryLayout<SavedRouteRow.Body>.size),
        ("SportChip", MemoryLayout<SportChip>.size, MemoryLayout<SportChip.Body>.size),
        ("StableMapCard", MemoryLayout<StableMapCard>.size, MemoryLayout<StableMapCard.Body>.size),
        ("StrapStatusPill", MemoryLayout<StrapStatusPill>.size, MemoryLayout<StrapStatusPill.Body>.size),
        ("TargetZoneRow", MemoryLayout<TargetZoneRow>.size, MemoryLayout<TargetZoneRow.Body>.size),
        ("ThresholdsRow", MemoryLayout<ThresholdsRow>.size, MemoryLayout<ThresholdsRow.Body>.size),
        ("TrailRow", MemoryLayout<TrailRow>.size, MemoryLayout<TrailRow.Body>.size)
    ]

    func testEveryViewAndItsBodyStaysUnderTheLimit() {
        for row in Self.measured {
            XCTAssertLessThanOrEqual(row.view, Self.limit, "\(row.name) is \(row.view) bytes")
            XCTAssertLessThanOrEqual(row.body, Self.limit, "\(row.name).Body is \(row.body) bytes")
        }
    }

    /// The card builders a view's body builds on every access
    /// (`summary.splitsCard`, `stats.elevationCard`): one copy each, held at
    /// once by every getter on the path, in a Debug build. The workout
    /// summary's builders held its session inline (8.6 KB for one of them) and
    /// a getter reaching for them nine times ran out the iPhone's main-thread
    /// stack. A session they need is kept on the heap (`HeapValue`,
    /// `HeapBinding`).
    private static let builderLimit = 2_048

    private static let builders: [(name: String, size: Int)] = [
        ("Alpha1ReportCards", MemoryLayout<Alpha1ReportCards>.size),
        ("FitnessStrapSection", MemoryLayout<FitnessStrapSection>.size),
        ("FitnessSummaryCards", MemoryLayout<FitnessSummaryCards>.size),
        ("MorningDetailCards", MemoryLayout<MorningDetailCards>.size),
        ("MorningReanalysisControls", MemoryLayout<MorningReanalysisControls>.size),
        ("RecordPanels", MemoryLayout<RecordPanels>.size),
        ("RecoveryScoreCharts", MemoryLayout<RecoveryScoreCharts>.size),
        ("TagsAndNotesCard", MemoryLayout<TagsAndNotesCard>.size),
        ("ThresholdCards", MemoryLayout<ThresholdCards>.size),
        ("WorkoutStatsCards", MemoryLayout<WorkoutStatsCards>.size)
    ]

    func testEveryCardBuilderStaysSmall() {
        for row in Self.builders {
            XCTAssertLessThanOrEqual(row.size, Self.builderLimit, "\(row.name) is \(row.size) bytes")
        }
    }

    func testEveryViewIsMeasured() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appending(path: "Emuqu/Sources")
        let pattern = try NSRegularExpression(
            pattern: #"^(?:final )?(?:public |internal )?struct ([A-Z][A-Za-z0-9_]*): View\b"#,
            options: .anchorsMatchLines)
        var declared = Set<String>()
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) { declared.insert(String(text[range])) }
            }
        }
        XCTAssertFalse(declared.isEmpty, "no views found under \(sources.path)")
        let missing = declared.subtracting(Self.measured.map(\.name)).sorted()
        XCTAssertEqual(missing, [], "add these views to ViewSizeTests.measured()")
    }
}
