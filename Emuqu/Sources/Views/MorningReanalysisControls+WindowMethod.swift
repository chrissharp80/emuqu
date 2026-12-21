// The Analysis Window section and its automatic-method menu: picking a
// method asks first, then re-scores the reading and may make it the default.

import SwiftUI

extension MorningReanalysisControls {
    var windowSelectionMethodSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            windowMethodHeader

            windowMethodPicker
            windowMethodTooltip
            manualComparisonBanner
            manualPickRejection
            // Persistent auto-vs-chosen comparison — survives applying the pick.
            // (The live `manualComparisonBanner` above only exists during the
            // pre-apply preview; this shows every time you open a session whose
            // window you adjusted, WITH the recovery scores.)
            persistentWindowComparisonBanner()
            // HRV provenance: which time window and segment the analysis comes from
            provenanceView
        }
        .padding(12)
        .background(AppTheme.sectionTint)
        .cornerRadius(10)
    }

    /// Tooltip for the current selection.
    private var windowMethodTooltip: some View {
        Text(isManualWindowMode ? WindowSelectionMethod.custom.tooltip : vm.selectedMethod.tooltip)
            .font(.caption)
            .foregroundColor(AppTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var windowMethodHeader: some View {
        HStack {
            Image(systemName: "scope")
                .foregroundColor(AppTheme.primary)
            Text(String(localized: "Analysis Window", bundle: LanguageManager.appBundle))
                .font(.headline)
                .foregroundColor(AppTheme.textPrimary)
            Spacer()
        }
    }

    /// Dropdown method picker
    private var windowMethodPicker: some View {
        HStack(spacing: 12) {
            windowMethodMenu

            chooseYourOwnButton
        }
    }

    private var windowMethodMenu: some View {
        Menu {
            windowMethodOptions
        } label: {
            windowMethodMenuLabel
        }
    }

    @ViewBuilder
    private var windowMethodOptions: some View {
        ForEach(WindowSelectionMethod.automaticMethods, id: \.self) { method in
            Button {
                selectWindowMethod(method)
            } label: {
                Label(method.displayName, systemImage: method.icon)
            }
        }
    }

    /// Picking a method re-scores and re-saves the reading, so the pick only
    /// asks: the view's confirmation runs `applyWindowMethod`.
    private func selectWindowMethod(_ method: WindowSelectionMethod) {
        guard vm.selectedMethod != method else { return }
        pendingWindowMethod = method
    }

    /// The confirmed pick. Re-scores the reading with `method`. Once that
    /// lands, a reading that is not a past night also makes `method` the
    /// default, so the next session opens with the user's most recent choice;
    /// a past night's pick re-scores that night only. A declined re-analysis
    /// puts the previous method back and raises `reanalysisDeclined`.
    func applyWindowMethod(_ method: WindowSelectionMethod) {
        guard let onReanalyze else { return }
        let previous = vm.selectedMethod
        let becomesDefault = !vm.isHistoricalSession
        vm.selectedMethod = method
        isManualWindowMode = false
        manualResult = nil
        vm.isReanalyzing = true
        Task {
            let updatedSession = await onReanalyze(vm.displaySession, method)
            await MainActor.run {
                finishWindowMethod(updatedSession, method: method, previous: previous, becomesDefault: becomesDefault)
            }
        }
    }

    /// A declined re-analysis puts the previous method back; one that landed
    /// makes `method` the default when the reading is not a past night.
    @MainActor
    private func finishWindowMethod(
        _ updatedSession: HRVSession?, method: WindowSelectionMethod, previous: WindowSelectionMethod, becomesDefault: Bool
    ) {
        if updatedSession == nil {
            vm.selectedMethod = previous
        } else if becomesDefault {
            settingsManager.settings.defaultWindowSelectionMethod = method
        }
        applyReanalyzedSession(updatedSession)
    }

    /// A bigger chevron and a bordered, button-like surface make the
    /// affordance obvious: with a passive badge-style label users could
    /// not find the RMSSD / SDNN / Total Power options in this Menu.
    private var windowMethodMenuLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: isManualWindowMode ? WindowSelectionMethod.custom.icon : vm.selectedMethod.icon)
                .font(.subheadline)
            Text(isManualWindowMode ? String(localized: "Custom Window", bundle: LanguageManager.appBundle) : vm.selectedMethod.shortName)
                .font(.subheadline.bold())
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.subheadline.weight(.semibold))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AppTheme.sectionTint)
        .foregroundColor(AppTheme.textPrimary)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(AppTheme.primary.opacity(0.35), lineWidth: 1)
        )
        .cornerRadius(10)
        .accessibilityLabel(String(localized: "Analysis method: \(isManualWindowMode ? String(localized: "Custom Window", bundle: LanguageManager.appBundle) : vm.selectedMethod.shortName). Tap to change.", bundle: LanguageManager.appBundle))
    }
}
