// What the user can do on the screen: end the trail, SOS, talk to Flo, adjust brightness,
// with the confirmations and failure alerts those actions raise.

import CoreLocation
import SwiftUI
import UIKit

extension GetMeBackView {
    /// Starts voice chat, after `AppleModelLimitNotice` is dismissed when
    /// Flo answers on Apple's model.
    private func startVoiceChat() {
        guard !AppleModelLimitNotice.isDue(for: dependencies.assistant.assistantViewModel.activeProviderID) else {
            appleLimitNoticePresented = true
            return
        }
        startVoiceChatNow()
    }

    private func startVoiceChatIfAccepted() {
        guard startVoiceAfterDisclaimer else { return }
        startVoiceAfterDisclaimer = false
        startVoiceChat()
    }

    private func startVoiceChatNow() {
        Task { @MainActor in
            await dependencies.assistant.voiceConversationController.start()
        }
    }

    private var aiDisclaimerSheet: some View {
        DisclaimerSheet(
            isPresented: $showAIDisclaimer,
            onAccept: {
                dependencies.assistant.assistantViewModel.hasAcceptedDisclaimer = true
                startVoiceAfterDisclaimer = true
            }
        )
        .interactiveDismissDisabled()
    }

    /// End-trail, SOS and dial-failure confirmations.
    /// Ending a trail is the one destructive choice here, so it gets its own
    /// function; SOS and the dial-failure notice ride along.
    func withAlerts(_ content: some View) -> some View {
        withEndTrailAlert(content)
            .sheet(isPresented: $showAIDisclaimer, onDismiss: startVoiceChatIfAccepted) { aiDisclaimerSheet }
            .appleModelLimitNotice(isPresented: $appleLimitNoticePresented, onDismiss: startVoiceChatNow)
            .alert(String(localized: "Call emergency services?", bundle: LanguageManager.appBundle), isPresented: $showSOSConfirm) {
                Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
                Button(String(localized: "Call emergency services", bundle: LanguageManager.appBundle), role: .destructive) { dialEmergencyServices() }
            } message: {
                Text(verbatim: EmergencyNumberPolicy.sosConfirmMessage(dialling: sosDialNumber))
            }
            .alert(String(localized: "Can't place the call", bundle: LanguageManager.appBundle), isPresented: $showDialFailedAlert) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
            } message: {
                Text(verbatim: EmergencyNumberPolicy.dialFailedMessage(dialling: sosDialNumber))
            }
    }

    private func withEndTrailAlert(_ content: some View) -> some View {
        content
            .alert(String(localized: "End this trail?", bundle: LanguageManager.appBundle), isPresented: $showClearConfirm) {
                endTrailAlertActions
            } message: {
                Text(String(localized: "\"End and save\" stops the arrow but keeps the trail in your history, where Flo can look up where it started. \"Discard\" deletes it forever.", bundle: LanguageManager.appBundle))
            }
            .alert(String(localized: "Your change couldn't be saved. Try again.", bundle: LanguageManager.appBundle), isPresented: $showTrailChangeFailed) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
            }
    }

    @ViewBuilder
    private var endTrailAlertActions: some View {
        Button(String(localized: "Keep going", bundle: LanguageManager.appBundle), role: .cancel) {}
        // Preserve-in-archive is the default destructive
        // action: ends the active session AND keeps the trail
        // in the archive, where the AI can say where it started
        // ("where did I park this morning?"). The archive holds up
        // to 50 trails, newest first.
        Button(String(localized: "End and save", bundle: LanguageManager.appBundle)) {
            finishTrailChange(recorder.endAndArchive())
        }
        // Hard delete — only when the user really wants the
        // data gone (e.g. they wandered for 5 minutes by
        // accident and don't want clutter in their archive).
        Button(String(localized: "Discard", bundle: LanguageManager.appBundle), role: .destructive) {
            finishTrailChange(recorder.clearTrail())
        }
    }

    /// Closes the screen once the trail was filed or deleted; otherwise keeps
    /// it up and says the change did not take.
    private func finishTrailChange(_ succeeded: Bool) {
        if succeeded { dismiss() } else { showTrailChangeFailed = true }
    }

    /// "Talk to AI" while a trail is active. Optional layer per
    /// spec; always enabled (there is no connectivity check), so offline the
    /// conversation itself fails. The AI sees
    /// `breadcrumb.active` so it can answer "how far back is the trailhead",
    /// "I'm getting tired, should I turn around now", "what direction is home".
    /// Network failures degrade gracefully — the offline arrow keeps working
    /// regardless. Sized at full width because in a stress moment ("I'm lost")
    /// the user should not be hunting for a small button.
    @ViewBuilder
    var actionsRow: some View {
        VStack(spacing: 8) {
            talkToAIButton

            sosAndClearRow
        }
    }

    private var sosAndClearRow: some View {
        HStack(spacing: 12) {
            sosButton

            clearTrailButton
        }
    }

    private var clearTrailButton: some View {
        Button {
            showClearConfirm = true
        } label: {
            Label(String(localized: "Clear", bundle: LanguageManager.appBundle), systemImage: "trash")
                .frame(maxWidth: .infinity)
                .font(.callout.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .tint(.secondary)
    }

    private var sosButton: some View {
        Button(role: .destructive) {
            sosDialNumber = sosNumber
            showSOSConfirm = true
        } label: {
            Label(String(localized: "SOS", bundle: LanguageManager.appBundle), systemImage: "exclamationmark.triangle.fill")
                .frame(maxWidth: .infinity)
                .font(.callout.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .tint(.red)
    }

    private var talkToAIButton: some View {
        Button {
            if dependencies.assistant.assistantViewModel.hasAcceptedDisclaimer {
                startVoiceChat()
            } else {
                showAIDisclaimer = true
            }
        } label: {
            Label(String(localized: "Talk to AI", bundle: LanguageManager.appBundle), systemImage: "waveform.and.mic")
                .frame(maxWidth: .infinity)
                .font(.callout.weight(.semibold))
        }
        .buttonStyle(.borderedProminent)
        .tint(.blue)
    }

    /// The brightness panel the toolbar's settings button shows. The slider
    /// writes through `applyBrightness`, so this view keeps owning the
    /// override that leaving the screen or the app reverts.
    var settingsPanel: some View {
        GetMeBackBrightnessPanel(
            brightness: Binding(
                get: { brightnessOverride ?? screenWake.brightness.map(Double.init) ?? Self.unreadableBrightness },
                set: { applyBrightness($0) }
            )
        )
    }

    /// Sets the screen to the slider's value; the controller remembers the
    /// brightness it replaced, which `resetScreenState` and
    /// `handleScenePhase` hand back.
    private func applyBrightness(_ newValue: Double) {
        brightnessOverride = newValue
        screenWake.overrideBrightness(CGFloat(newValue))
    }

    private func dialEmergencyServices() {
        // No public deep-link to iOS Emergency SOS via satellite (it's
        // gesture-only on the hardware). The best-effort escape hatch is a
        // direct `tel://` to the emergency number where the user is; the alert text
        // tells the user how to invoke satellite SOS via the side-button
        // gesture if cellular is unavailable.
        //
        // `open`'s own result decides, not `canOpenURL`. The latter answers
        // false for any scheme missing from `LSApplicationQueriesSchemes`,
        // `tel` included, so it would report "cannot dial" on every iPhone.
        guard let url = URL(string: "tel://\(sosDialNumber)") else {
            showDialFailedAlert = true
            return
        }
        UIApplication.shared.open(url) { opened in
            // Not opened (iPad, no cellular): tell the user to dial manually
            // rather than silently no-op in an emergency.
            if !opened { showDialFailedAlert = true }
        }
    }
}
