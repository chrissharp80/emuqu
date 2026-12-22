import SwiftUI

/// The reanalysis, manual-window, strap-merge and RR-export controls on the
/// morning results screen.
///
/// Wide initialiser for the same reason as the cards: this is genuinely
/// stateful work. Reanalysis mutates seven pieces of view state (which window
/// is selected, the manual result, the export URLs, the in-flight flags), so
/// the bindings are threaded rather than hidden. A facade that concealed them
/// would hide the coupling without removing it.
///
/// Deliberately NOT a `View`: it returns view trees into the host view's
/// body, so SwiftUI identity, animation and `@State` stay the host's; the
/// snapshot suite pins that.
@MainActor
struct MorningReanalysisControls {
    let vm: MorningResultsViewModel
    /// The session, kept on the heap: held inline it is several kilobytes,
    /// copied into every Debug frame that builds one of these
    /// (`ViewSizeTests`).
    let sessionBox: HeapValue<HRVSession>
    var session: HRVSession { sessionBox.value }
    let resultBox: HeapValue<HRVAnalysisResult>
    var result: HRVAnalysisResult { resultBox.value }
    let collector: RRCollector
    /// Saved-session reanalysis, which rescores a night after a strap merge.
    let sessionReanalysis: SessionReanalysisCoordinator
    let settingsManager: SettingsManager

    let onReanalyze: ((HRVSession, WindowSelectionMethod) async -> HRVSession?)?
    let onReanalyzeAt: ((Int64) async -> HRVAnalysisResult?)?
    let onApplyManualResult: ((HRVAnalysisResult) async -> HRVSession?)?

    @Binding var exportURL: IdentifiableURL?
    @Binding var isManualWindowMode: Bool
    @Binding var manualResult: HRVAnalysisResult?
    @Binding var manualPickMessage: String?
    @Binding var strapMergeWorking: Bool
    @Binding var strapMergeMessage: String?
    /// A method picked from the Analysis Window menu, awaiting confirmation.
    @Binding var pendingWindowMethod: WindowSelectionMethod?
    /// Set when a re-analysis returned no session; the view alerts.
    @Binding var reanalysisDeclined: Bool
}

// Re-running analysis on an existing session. The summary generation and
// narrative translation in `MorningResultsView+Actions.swift` describe a
// session as it already stands.
extension MorningReanalysisControls {
    func performReanalysis() {
        guard let onReanalyze else { return }
        vm.isReanalyzing = true
        Task {
            let updatedSession = await onReanalyze(vm.displaySession, vm.selectedMethod)
            await MainActor.run { applyReanalyzedSession(updatedSession) }
        }
    }

    /// A nil result means the reanalysis declined (no RR data, in-flight
    /// duplicate); the displayed session stays as it was and
    /// `reanalysisDeclined` tells the user so.
    @MainActor
    func applyReanalyzedSession(_ updatedSession: HRVSession?) {
        if let updatedSession {
            vm.reanalyzedSession = updatedSession
        } else {
            reanalysisDeclined = true
        }
        vm.isReanalyzing = false
    }
}
