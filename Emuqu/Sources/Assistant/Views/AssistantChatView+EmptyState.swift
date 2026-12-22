// The empty transcript: the setup card, or the workout-aware prompt and its line.

import SwiftUI
import UniformTypeIdentifiers

extension AssistantChatView {
    /// The empty transcript: the Flo setup screen while no model can answer,
    /// otherwise the workout-aware prompt.
    @ViewBuilder
    var emptyState: some View {
        if inputMode == .setup {
            FloSetupCard { floSettingsPresented = true }
        } else {
            conversationEmptyState
        }
    }

    /// Workout-aware empty state.
    /// Pulls the live broker snapshot at render time. If a workout
    /// is in flight the heading and body acknowledge it directly
    /// instead of the generic "Ask Flo" title. Cheap
    /// — broker.currentSnapshot() is a lock-protected read, no
    /// disk / network. When no workout is active the generic
    /// copy shows.
    ///
    /// The broker isn't observable, so a periodic timeline re-reads it every
    /// few seconds: starting or ending a workout while the empty chat is on
    /// screen updates the copy. Errors show in `errorBanner`, not here.
    private var conversationEmptyState: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            conversationEmptyStateContent(dependencies.assistant.liveWorkoutBroker.currentSnapshot())
        }
    }

    private func conversationEmptyStateContent(_ liveWorkout: AssistantContext.LiveWorkoutSnapshot?) -> some View {
        VStack(spacing: 16) {
            Image(systemName: liveWorkout != nil ? "figure.run" : "sparkles")
                .scaledFont(size: 44)
                .foregroundStyle(Color.accentColor)
            Text(workoutAwareTitle(for: liveWorkout))
                .font(.title3.weight(.semibold))
            Text(workoutAwareBody(for: liveWorkout))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity)
    }

    func workoutAwareTitle(for live: AssistantContext.LiveWorkoutSnapshot?) -> String {
        guard let live else { return String(localized: "Ask Flo", bundle: LanguageManager.appBundle) }
        let mins = live.elapsedSeconds / 60
        if mins < 1 {
            return String(localized: "You just started a \(live.sport)", bundle: LanguageManager.appBundle)
        }
        return String(localized: "\(mins) min into your \(live.sport)", bundle: LanguageManager.appBundle)
    }

    /// The live-stats line invites typing, so it is used only when there is
    /// a text field: with Apple Intelligence selected (suggestions only) the
    /// plain empty-state line stands, under the workout-aware title.
    func workoutAwareBody(for live: AssistantContext.LiveWorkoutSnapshot?) -> String {
        guard let live, !isAppleActive else {
            return emptyStateBody
        }
        var parts: [String] = []
        if let hr = live.heartRate { parts.append(String(localized: "\(hr) bpm", bundle: LanguageManager.appBundle)) }
        if live.peakHR > 0 { parts.append(String(localized: "peak \(live.peakHR)", bundle: LanguageManager.appBundle)) }
        if live.distanceMeters > 50 {
            parts.append(UnitsPreferenceStore.current.resolved.formatDistance(meters: live.distanceMeters))
        }
        let stat = parts.isEmpty ? "" : " (\(parts.joined(separator: " · ")))"
        return String(localized: "Ask about pace, HR, α1, splits — anything live\(stat). Tap a suggestion below or type a question.", bundle: LanguageManager.appBundle)
    }

    /// The empty-state line. Each variant is one whole sentence so it
    /// translates with its own word order. Shown only while a model can
    /// answer; otherwise the setup screen takes its place.
    ///
    /// With Apple selected there is no composer (suggestions only), and the
    /// on-device promise holds only when no cloud can be reached: with a
    /// consented cloud, voice turns, action requests and Auto's harder
    /// questions go to it (`TurnRouter`). Web searches go out once a search
    /// route exists (`WebSearchService.hasRoute`).
    var emptyStateBody: String {
        guard registry.activeProvider.id == .apple else {
            return String(localized: "Tap a suggestion below or type a question. Your data stays between you and \(registry.activeProvider.id.vendorName).", bundle: LanguageManager.appBundle)
        }
        if consentedCloudReachable {
            return String(localized: "Tap a suggestion below. Apple Intelligence answers on this device; voice conversations, and some questions depending on your routing setting, go to a cloud model you've accepted.", bundle: LanguageManager.appBundle)
        }
        if dependencies.providers.webSearchService.hasRoute {
            return String(localized: "Tap a suggestion below. Your data stays on this device, apart from web searches.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Tap a suggestion below. Your data stays on this device.", bundle: LanguageManager.appBundle)
    }

    /// A cloud provider that routing may hand a turn to while Apple is
    /// selected: keyed, switched on and with its data-sharing notice accepted.
    private var consentedCloudReachable: Bool {
        let consent = dependencies.providers.providerConsentTracker
        return registry.allProviders.contains { provider in
            provider.id != .apple && provider.isAvailable
                && registry.isEnabled(provider.id) && !consent.requiresConsent(provider.id)
        }
    }
}
