import SwiftUI
import UniformTypeIdentifiers

/// The chat view that lives inside the AI Assistant tab.
///
/// Top: Stop while a reply streams. The model is chosen from the Flo tab's
/// model badge (`CoachHomeV2View`).
/// Middle: scrollable bubbles, autoscrolls to the latest token as it streams.
/// Bottom: pre-fab question chips above a free-text input + send button, or,
/// while no model can answer, the Flo setup screen (`FloInputMode.setup`).
struct AssistantChatView: View {
    @Environment(\.dependencies) var dependencies
    /// Bumped by the parent (MainTabView's `scrollToTopToken`) whenever the
    /// Assistant tab is re-tapped. The chat scrolls to the BOTTOM on every
    /// change — opposite of what other tabs do — so the latest exchange is
    /// always what the user lands on.
    var scrollToBottomSignal: UUID = .init()
    /// Navigation title shown by the embedded chat. CoachHomeV2View passes
    /// its own title so the wrapper's tab matches the screen header.
    var title: String = String(localized: "Assistant", bundle: LanguageManager.appBundle)

    var viewModel: AssistantViewModel { dependencies.assistant.assistantViewModel }
    var registry: ProviderRegistry { dependencies.providers.providerRegistry }
    /// Settings → Flo, opened from the setup screen to add an API key.
    @State var floSettingsPresented = false
    @State private var showClearConfirm = false
    @State private var disclaimerPresented = false
    /// `AppleModelLimitNotice`, shown each time Flo opens on Apple's model.
    @State private var appleLimitNoticePresented = false
    @State private var reportMailUnavailable = false
    /// The system's URL opener. The chat overrides `openURL` for its content
    /// to filter model-written links; the report email is the app's own.
    @Environment(\.openURL) private var systemOpenURL
    @HeapState private var citationSession: HRVSession?
    var voice: VoiceConversationController { dependencies.assistant.voiceConversationController }
    // Keyboard perf: `draft`, `inputFocused`, `speech`,
    // `voiceErrorMessage`, and the inbox observation live inside
    // `ChatInputBar` so each keystroke only re-renders that subview, not
    // the whole chat (parent re-renders cascaded into the LazyVStack
    // closure, the per-keystroke `viewModel.turns.filter`, and the
    // GeometryReader preference plumbing — every character cost 5–10×
    // what it should).

    // Scroll-position tracking. `isPinnedToBottom` is true when the user is
    // within ~150pt of the bottom; only then do per-token streaming updates
    // auto-scroll. If they've scrolled up to read history we leave them.
    @State var isPinnedToBottom: Bool = true
    @State var chatViewportHeight: CGFloat = 0
    /// Last time the streaming-token scroll fired. Scrolling
    /// per token (up to ~50 times per response)
    /// thrashes SwiftUI layout and fights the user's scroll
    /// gestures, so they can't actually scroll down once a stream
    /// is running. Throttled to once every 250ms.
    @State var lastStreamingScrollAt: Date = .distantPast
    /// Per-message Email + Share state. The app-root
    /// email-bridge sheet is for AI-composed emails; these are the
    /// per-bubble forwards. Email carries a `MailDraft` built before the
    /// sheet opens (`presentEmailDraft(body:)`); Share a `ShareableText`.
    @State var perMessageEmail: MailDraft?
    /// Not a `String?` + `Bool` pair: with those, the sheet body
    /// re-evaluates `if let body = perMessageShareText` at present
    /// time, and if @State batching lands the bool flip BEFORE the
    /// text assignment is visible to the closure (or a separate
    /// path nils the text), the sheet renders an EmptyView and
    /// the user sees a "dark screen". `.sheet(item:)` only presents
    /// when the item is non-nil, so the wrapper guarantees content
    /// or no sheet — never both states out-of-sync.
    struct ShareableText: Identifiable {
        let id = UUID()
        let body: String
    }
    @State var perMessageShareItem: ShareableText?
    /// Keyboard perf. The toolbar Menu's body must not contain
    ///   if let url = viewModel.exportConversation() { ShareLink(item: url, ...) }
    /// SwiftUI evaluates Menu body whenever the parent's body re-runs.
    /// `exportConversation()` walks every turn, builds Markdown, and
    /// writes a temp file to disk on every call. With a long chat,
    /// every parent re-render — including focus state changes when
    /// you tap the input field — pays that cost synchronously, the
    /// primary contributor to "tap input → keyboard takes a
    /// beat" and "first character lags." So: lazy-generate the URL
    /// only when the user taps Export, drive a sheet from a single
    /// transient @State.
    @State private var exportShareURL: URL?

    var body: some View {
        let _ = dependencies.app.keyboardPerfSignpost.event("AssistantChatView.body")
        NavigationStack {
            // Sections and cards are held in AnyView so the body stays small; see `HeapState`.
            withChatSheets(withChatChrome(AnyView(chatStack)))
                .onAppear { onChatAppear() }
                .onChange(of: viewModel.activeProviderID) { showAppleLimitNoticeIfDue() }
                .appleModelLimitNotice(isPresented: $appleLimitNoticePresented)
        }
    }

    private var chatStack: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            messages
            voiceStatusPill
            voiceNoticeBanner
            disclaimerPendingBanner
            errorBanner
            Divider()
            chatInputBar
        }
    }

    /// Title, toolbar, the clear-conversation confirmation, and the URL policy
    /// for links the model emits.
    private func withChatChrome(_ content: some View) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                chatToolbar
            }
            .alert(String(localized: "Clear conversation?", bundle: LanguageManager.appBundle), isPresented: $showClearConfirm) {
                Button(String(localized: "Clear", bundle: LanguageManager.appBundle), role: .destructive) { viewModel.clearConversation() }
                Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
            } message: {
                Text(String(localized: "This wipes the chat thread. Your API keys and recovery data are not affected.", bundle: LanguageManager.appBundle))
            }
            .reportMailUnavailableAlert(isPresented: $reportMailUnavailable)
            .environment(\.openURL, OpenURLAction { handleAssistantURL($0) })
    }

    @ToolbarContentBuilder
    private var chatToolbar: some ToolbarContent {
        // Intentionally NO `.toolbar(placement: .keyboard) { Done }`.
        // That placement builds a UIInputAccessoryView every time
        // focus changes, which stalls the keyboard for ~300-600ms on
        // cold present and sits on top of the input field. Dismissal
        // is already covered by `.scrollDismissesKeyboard(.interactively)`
        // on the transcript, tapping the send button, or a return-key
        // newline — a Done button would be pure friction.
        ToolbarItem(placement: .topBarTrailing) { chatOptionsMenu }
        ToolbarItem(placement: .topBarLeading) { voiceToggleButton }
    }

    private var chatOptionsMenu: some View {
        Menu {
            exportChatButton
            refreshDataContextButton
            reportSpokenCoachingButton
            Divider()
            clearConversationButton
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(String(localized: "More options", bundle: LanguageManager.appBundle))
        .accessibilityHint(String(localized: "Export or clear the chat, or refresh data context", bundle: LanguageManager.appBundle))
    }

    /// Workout coaching lines spoken by the AI never enter the chat, so the
    /// long-press report on a bubble can't reach them; this reports the last
    /// one (App Review 1.2 / 4.7.1).
    @ViewBuilder
    private var reportSpokenCoachingButton: some View {
        if let line = voice.lastInterjectionText, let url = ChatBubble.reportURL(quoting: line) {
            Button { openReport(url) } label: {
                Label(String(localized: "Report last spoken coaching", bundle: LanguageManager.appBundle), systemImage: "flag")
            }
        }
    }

    /// Opens the report email; with no mail app set up, says where to send it.
    private func openReport(_ url: URL) {
        systemOpenURL(url) { opened in
            if !opened { reportMailUnavailable = true }
        }
    }

    /// Shown after "Not now" on Flo's notice: Flo answers nothing until it is
    /// accepted, and this reopens it without leaving the tab.
    @ViewBuilder
    private var disclaimerPendingBanner: some View {
        if !viewModel.hasAcceptedDisclaimer, !disclaimerPresented {
            disclaimerPendingRow
        }
    }

    private var disclaimerPendingRow: some View {
        HStack(spacing: 12) {
            Text(String(localized: "Flo answers once you've read its notice.", bundle: LanguageManager.appBundle))
                .font(.footnote)
                .foregroundStyle(AppTheme.textSecondary)
            Spacer(minLength: 8)
            Button(String(localized: "Read the notice", bundle: LanguageManager.appBundle)) { disclaimerPresented = true }
                .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var voiceToggleButton: some View {
        Button {
            // Voice runs INLINE in the chat view — no sheet.
            // Toggling here starts/stops the controller; chat
            // continues unchanged, voice turns just appear in
            // the same thread as typed turns.
            voice.toggle()
        } label: {
            Image(systemName: voiceIcon)
                .foregroundStyle(voiceColor)
                .symbolEffect(.pulse, isActive: voiceIsActive)
        }
        .accessibilityLabel(String(localized: "Toggle voice chat", bundle: LanguageManager.appBundle))
    }

    /// Assistant text is model-generated and rendered as markdown, so a
    /// hallucinated or crafted `[x](scheme:…)` link could carry any scheme.
    /// Session citations are resolved in-app; only real web links reach the
    /// system; everything else (javascript:, file:, data:, tel:, …) is
    /// discarded rather than auto-opened.
    ///
    /// A session citation whose session can't be loaded (deleted, or not
    /// readable while locked) is still `.handled`: the tap does nothing
    /// visible. `retrieveOrLog` logs a read failure; a missing session is not logged.
    /// A saved chat can cite a session the duplicate cleanup has since
    /// retired into another copy; the citation opens the copy kept
    /// (`SessionArchive.archivedId(of:)`).
    private func handleAssistantURL(_ url: URL) -> OpenURLAction.Result {
        if let sessionId = AssistantCitationResolver.parseSessionURL(url) {
            let archive = dependencies.storage.sessionArchive
            if let session = archive.retrieveOrLog(archive.archivedId(of: sessionId), caller: "AssistantChatView.citationTap") {
                citationSession = session
            }
            return .handled
        }
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return .systemAction
        }
        return .discarded
    }

    private func withChatSheets(_ content: some View) -> some View {
        content
            .sheet(item: $citationSession) { citationSheet($0) }
            .sheet(isPresented: $disclaimerPresented, onDismiss: showAppleLimitNoticeIfDue) { disclaimerSheet }
            .sheet(item: pendingConsentBinding) { consentSheet($0) }
            .sheet(item: $perMessageEmail) { perMessageEmailSheet($0) }
            .sheet(item: $perMessageShareItem) { ShareSheet(activityItems: [$0.body]) }
            .sheet(item: exportShareBinding) { ShareSheet(activityItems: [$0.url]) }
            .sheet(isPresented: $floSettingsPresented, onDismiss: { registry.keysChanged() }, content: { floSettingsSheet })
    }

    /// Settings → Flo in a sheet, so adding a key from the setup screen
    /// returns straight to the chat. Dismissing re-reads which models can
    /// answer, which also picks up Apple Intelligence once it is turned on.
    private var floSettingsSheet: some View {
        NavigationStack {
            AIAssistantSettingsPage()
                .toolbar { floSettingsDoneButton }
        }
    }

    @ToolbarContentBuilder
    private var floSettingsDoneButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { floSettingsPresented = false }
        }
    }

    private func citationSheet(_ session: HRVSession) -> some View {
        NavigationStack {
            CitationQuickView(session: session)
                .toolbar { citationDoneButton }
        }
    }

    @ToolbarContentBuilder
    private var citationDoneButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { citationSession = nil }
        }
    }

    private var disclaimerSheet: some View {
        DisclaimerSheet(
            isPresented: $disclaimerPresented,
            onAccept: { viewModel.hasAcceptedDisclaimer = true }
        )
        .interactiveDismissDisabled()
    }

    /// Per-provider PHI/PII sharing consent.
    /// Fires when the user sends to a provider they haven't yet
    /// acknowledged. Acceptance is remembered per provider in
    /// UserDefaults via ProviderConsentTracker — this sheet appears
    /// exactly once per provider per user.
    private var pendingConsentBinding: Binding<ConsentSheetItem?> {
        Binding(
            get: { viewModel.pendingConsentRequest.map { ConsentSheetItem(provider: $0.provider) } },
            set: { if $0 == nil { viewModel.cancelPendingConsent() } }
        )
    }

    private func consentSheet(_ item: ConsentSheetItem) -> some View {
        ProviderConsentSheet(
            provider: item.provider,
            onAccept: { viewModel.acknowledgeConsentAndContinue() },
            onDecline: { viewModel.cancelPendingConsent() }
        )
    }

    /// No email-compose sheet here — only the one at app root.
    /// A local `.sheet(item:)` would dismiss the compose sheet before the
    /// user could tap Send: it
    /// and the matching one at app root (EmuquApp.body)
    /// both bind to the same `observable pendingDraft`. When
    /// a draft is staged, both sheets try to present; iOS
    /// resolves the conflict by dismissing one of them, which
    /// clears `pendingDraft` through that sheet's binding,
    /// which re-evaluates the
    /// OTHER sheet's binding to nil and dismisses IT too —
    /// cascading early dismiss with the user's draft still
    /// in the composer. The app-root sheet is sufficient
    /// (works regardless of which tab is active and is the
    /// design intent for auto-Coach-Report).
    /// per-message Email + Share sheets.
    /// Distinct from the AI-staged email bridge above; these
    /// fire on long-press of any chat bubble. Driven by
    /// `.sheet(item:)` like Share, so the sheet never presents without
    /// its draft. A send Mail reports as failed is shown in the chat's
    /// error banner.
    private func perMessageEmailSheet(_ draft: MailDraft) -> some View {
        MailComposerView(draft: draft) { finish in
            if case .failed(let message) = finish { viewModel.errorMessage = message }
        }
    }

    /// Builds the forward of `body` and opens its sheet. To / CC are
    /// pre-filled from the user's saved defaults (generic, then recovery,
    /// then training: the first set value). A draft that cannot be built is
    /// shown in the chat's error banner.
    func presentEmailDraft(body: String) {
        let defaults = dependencies.app.settingsManager.settings
        do throws(MailDraftError) {
            perMessageEmail = try MailDraft.make(
                route: .current, subject: String(localized: "Note from Emuqu", bundle: LanguageManager.appBundle),
                body: body, recipients: defaults.resolvedDefaultEmailRecipient.map { [$0] } ?? [],
                ccRecipients: defaults.resolvedDefaultEmailCC
            )
        } catch {
            viewModel.errorMessage = error.message
        }
    }

    /// Paired with the Export-chat button in the
    /// toolbar Menu. URL is generated lazily on tap (not on
    /// every parent body evaluation) so the keyboard doesn't
    /// pay for the transcript walk + temp-file write on every
    /// focus event. URL is reset to nil when the sheet
    /// dismisses so the next export builds a fresh file, and the exported
    /// file (the whole health chat) is deleted from the temporary directory
    /// then: the share sheet has finished with it.
    private var exportShareBinding: Binding<ExportShareURL?> {
        Binding(
            get: { exportShareURL.map { ExportShareURL(url: $0) } },
            set: { newValue in
                exportShareURL = newValue?.url
                if newValue == nil { AssistantViewModel.removeChatExports() }
            }
        )
    }

    private func onChatAppear() {
        if !viewModel.hasAcceptedDisclaimer {
            disclaimerPresented = true
        }
        showAppleLimitNoticeIfDue()
        startAmbientLocation()
        prewarmAssistantContext()
    }

    /// Shows `AppleModelLimitNotice` when Flo answers on Apple's model, once
    /// the notice above it (the disclaimer) has been accepted.
    private func showAppleLimitNoticeIfDue() {
        guard viewModel.hasAcceptedDisclaimer, AppleModelLimitNotice.isDue(for: viewModel.activeProviderID) else { return }
        appleLimitNoticePresented = true
    }

    /// Start the ambient location stream
    /// lazily when the user opens Coach, not on every
    /// app foreground: that pays the
    /// geocoder pipeline cost (8-26 s)
    /// on launches where the user never makes a location query.
    /// Keep `stop()` in EmuquApp's background
    /// transition so leaving the app actually tears down.
    ///
    /// Only with permission already given: opening a tab is not a request
    /// for location. The prompt comes when a question needs a fix, from
    /// `LocationFinder`, with the question on screen to explain it.
    private func startAmbientLocation() {
        dependencies.location.ambientLocationService.startIfAuthorized()
    }

    /// Pre-warm AssistantContextSource. The
    /// builder reads up to 30 lightweight session files
    /// (decrypt + decode each), runs 7-day + 30-day trend
    /// analyzers, and populates `AnalysisSummaryCache`.
    /// Doing it on Coach-tab open instead of on first send
    /// means the user pays this 100–500 ms cost during the
    /// 1–2 s window between tapping the tab and starting
    /// to type, not in time-to-first-token. Idempotent —
    /// each call rebuilds, but the sub-caches it warms
    /// stay warm for the actual send.
    private func prewarmAssistantContext() {
        Task.detached(priority: .userInitiated) {
            _ = await dependencies.assistant.assistantContextSource.currentContext()
        }
    }

    private var refreshDataContextButton: some View {
        Button {
            viewModel.invalidateContext()
        } label: {
            Label(String(localized: "Refresh data context", bundle: LanguageManager.appBundle), systemImage: "arrow.clockwise")
        }
    }

    private var clearConversationButton: some View {
        Button(role: .destructive) {
            showClearConfirm = true
        } label: {
            Label(String(localized: "Clear conversation", bundle: LanguageManager.appBundle), systemImage: "trash")
        }
    }

    private var exportChatButton: some View {
        // Not `if let url = viewModel.exportConversation() { ShareLink ... }`
        // — that runs a full transcript walk + temp-file
        // write on every Menu body evaluation, including
        // every parent re-render triggered by focus
        // state changes — a major contributor to the
        // slow-keyboard-on-tap problem. Instead: a Button
        // that generates the URL on tap and presents a
        // share sheet via the `exportShareURL` state.
        Button {
            exportChat()
        } label: {
            Label(String(localized: "Export chat", bundle: LanguageManager.appBundle), systemImage: "square.and.arrow.up")
        }
        .disabled(viewModel.turns.isEmpty)
    }

    /// Builds the transcript file for the share sheet, or shows "Export
    /// failed" when it could not be written. Computed on the main actor (the
    /// function is sync): sub-millisecond for normal chat length; deferring
    /// it from EVERY render to ONE per export tap is the win.
    private func exportChat() {
        exportShareURL = viewModel.exportConversation()
        if exportShareURL == nil {
            viewModel.errorMessage = String(localized: "Export failed", bundle: LanguageManager.appBundle)
        }
    }

    // MARK: - Voice status pill (inline, above input bar)

    @ViewBuilder
    private var voiceStatusPill: some View {
        if voice.state != .idle {
            HStack(spacing: 8) {
                Image(systemName: voiceIcon)
                    .foregroundStyle(voiceColor)
                    .symbolEffect(.pulse, isActive: voiceIsActive)
                Text(voiceStatusText)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
                partialTranscriptText
                pushToTalkButton
                Spacer()
                endVoiceChatButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(voiceColor.opacity(0.1))
        }
    }

    @ViewBuilder
    private var partialTranscriptText: some View {
        if !voice.partialTranscript.isEmpty, voice.state == .listening {
            Text("“\(voice.partialTranscript)”")
                .font(.caption.italic())
                .foregroundStyle(AppTheme.textTertiary)
                .lineLimit(1)
        }
    }

    /// Push-to-talk fallback: always visible in voice UI so if VAD
    /// is flaking (wind, crowd, recognizer stall) the user can force-commit
    /// whatever’s been captured, without having to memorise that the main
    /// voice button toggles meaning based on state.
    @ViewBuilder
    private var pushToTalkButton: some View {
        if voice.state == .listening {
            Button {
                voice.forceFinalizeTurn()
            } label: {
                Image(systemName: "paperplane.circle.fill")
                    .foregroundStyle(AppTheme.primary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Send now", bundle: LanguageManager.appBundle))
        }
    }

    /// A coach alert plays in `.triggerSpeaking` with voice chat off as well.
    /// End would then only cut the alert short, so it is offered only while a
    /// conversation is on behind the alert (its pre-alert state was live).
    private var hasConversationBehindPill: Bool {
        guard voice.state == .triggerSpeaking else { return true }
        let prior = voice.preemptedState ?? .idle
        return prior != .idle && prior != .starting
    }

    /// Offered only with a conversation behind the pill (`hasConversationBehindPill`).
    @ViewBuilder
    private var endVoiceChatButton: some View {
        if hasConversationBehindPill { endVoiceChatControl }
    }

    private var endVoiceChatControl: some View {
        Button {
            voice.stop()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(AppTheme.textSecondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "End voice chat", bundle: LanguageManager.appBundle))
    }

    // MARK: - Voice notices

    /// Why voice stopped or a voice turn was dropped: a denied permission, a
    /// mic held by another app, a provider notice to accept, or a short-lived
    /// inbox notice (echo guard, empty capture). Without this the voice pill
    /// just vanishes with no explanation.
    @ViewBuilder
    private var voiceNoticeBanner: some View {
        if let notice = voice.permissionError ?? dependencies.assistant.assistantInbox.transientNotice {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "mic.slash")
                    .foregroundStyle(AppTheme.terracotta)
                Text(notice)
                    .scaledFont(size: 13)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                dismissVoiceNoticeButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(AppTheme.terracotta.opacity(0.1))
            .accessibilityElement(children: .combine)
        }
    }

    private var dismissVoiceNoticeButton: some View {
        Button {
            voice.permissionError = nil
            dependencies.assistant.assistantInbox.transientNotice = nil
        } label: {
            Image(systemName: "xmark")
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Dismiss", bundle: LanguageManager.appBundle))
    }

    private var voiceIcon: String {
        switch voice.state {
        case .idle: "mic.circle.fill"
        case .starting: "ellipsis.circle.fill"
        case .listening: "waveform.circle.fill"
        case .speaking: "speaker.wave.3.fill"
        case .triggerSpeaking: "exclamationmark.triangle.fill"
        }
    }

    private var voiceColor: Color {
        switch voice.state {
        case .idle: AppTheme.primary
        case .starting: AppTheme.mist
        case .listening: AppTheme.sage
        case .speaking: AppTheme.dustyRose
        case .triggerSpeaking: AppTheme.terracotta
        }
    }

    private var voiceIsActive: Bool {
        switch voice.state {
        case .starting, .listening, .speaking: true
        default: false
        }
    }

    private var voiceStatusText: String {
        switch voice.state {
        case .idle: return ""
        case .starting: return String(localized: "Connecting…", bundle: LanguageManager.appBundle)
        case .listening: return voice.partialTranscript.isEmpty ? String(localized: "Listening", bundle: LanguageManager.appBundle) : String(localized: "Hearing you", bundle: LanguageManager.appBundle)
        case .speaking: return String(localized: "Speaking — tap the speaker button to interrupt", bundle: LanguageManager.appBundle)
        case .triggerSpeaking: return String(localized: "Alert", bundle: LanguageManager.appBundle)
        }
    }
}

// MARK: - Modifiers

extension View {
    /// Apply `writingToolsBehavior(.disabled)` only when the API is
    /// available (iOS 18+). The deployment target is iOS 17, so the
    /// modifier needs an availability gate. Skipping it on iOS 17
    /// is harmless — iOS 17 doesn't have Writing Tools at all.
    @ViewBuilder
    func disableWritingToolsIfAvailable() -> some View {
        if #available(iOS 18.0, *) {
            self.writingToolsBehavior(.disabled)
        } else {
            self
        }
    }
}
