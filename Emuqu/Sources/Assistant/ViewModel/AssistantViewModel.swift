import Combine
import Foundation
import os.log
import SwiftUI

/// Owns the chat conversation, dispatches streaming sends to the active
/// `AIProvider`, and exposes published state to the chat view.
///
/// Shared singleton — both the typed chat view AND the voice layer consume
/// the same instance so a voice turn lands in the same thread as a typed
/// turn, using the same provider, same history, same context.
@Observable
@MainActor
final class AssistantViewModel: ToolRunnerHost, TurnRouterHost {
    // MARK: - Published state

    var turns: [ChatTurn] = []
    var isStreaming = false {
        didSet { composerState.update(canSend: !isStreaming && registry.activeProviderAvailable) }
    }
    var errorMessage: String?
    /// Destructive tool calls waiting for the user's yes in this conversation.
    let actionConfirmations = AssistantActionConfirmations()

    /// Narrow observable surface for the chat
    /// input bar. If the bar observed the full
    /// AssistantViewModel directly, EVERY
    /// observable change on the VM (including each streaming token's
    /// `turns` mutation) re-ran the input bar's body. With 50–200
    /// tokens per response, that's a re-render storm that saturates
    /// the main run loop and makes the keyboard feel stuck.
    ///
    /// The composer state publishes only what the bar actually
    /// renders against (canSend right now; can grow if other narrow
    /// fields surface). Streaming tokens DON'T touch this object —
    /// only `isStreaming` toggling at start/end and `keysChanged`
    /// updates do. So the input bar's body re-runs ~2× per
    /// conversation rather than ~200× per response.
    let composerState = ComposerState()
    /// Combine subscriptions held for the VM's lifetime — currently
    /// the registry availability subscription that drives composer
    /// state updates. Stored on the instance so the sink stays
    /// active while the VM is alive (singleton: process lifetime).
    @ObservationIgnored var composerStateObservation: ObservationHandle?

    /// Per-turn safe-to-speak cursor keyed by turn ID. Voice TTS reads only
    /// up to `speakableTextCursor[turn.id]` characters of the turn's text;
    /// characters past that may still be revised or discarded if a tool_use
    /// block arrives in the current round. The cursor advances at the end of
    /// a round that emitted text and NO tool_use, and — for voice latency —
    /// mid-stream at each published sentence until the round's first tool_use
    /// arrives (`StreamTextBuffer.flush`). A sentence spoken that way can turn
    /// out to precede a tool call; `StreamTextBuffer.rewindToRoundStart` then
    /// pulls the cursor back with the text and the voice controller re-syncs
    /// its own spoken position, so the next round is spoken from its start.
    ///
    /// Chat UI still sees text stream live (it reads `turns[idx].text`); only
    /// TTS waits for this cursor to avoid speaking lines the model then
    /// superseded by calling a tool instead.
    var speakableTextCursor: [UUID: Int] = [:]

    /// Cumulative summaries of turns that have been dropped from the send
    /// window, one per `HealthDataSharing` (`ConversationSummaries`).
    /// Prepended to the system prompt of every send so the model retains
    /// context past the truncation boundary. Persisted sealed beside the
    /// history (`ConversationStore.saveSummaries`): they restate the same
    /// conversation, injuries and medications included. Each carries the
    /// strictest mark of what it restates, and a provider is given only the
    /// summary for its sharing (`summaryText(for:)`).
    var priorSummaries = ConversationSummaries()

    /// The newest dropped turn already folded into each sharing's summary.
    /// Only turns dropped after it are summarised, so an over-budget history
    /// does not trigger a summary call on every send. A summary that failed or
    /// timed out leaves it where it was, so the next send tries those turns
    /// again. In memory only: after a relaunch the first over-budget send
    /// folds the dropped turns once more.
    @ObservationIgnored var summarizedThroughTurnIDs: [HealthDataSharing: UUID] = [:]

    /// First-run disclaimer acceptance — stored in UserDefaults so it persists
    /// across launches but isn't synced to iCloud.
    var hasAcceptedDisclaimer: Bool {
        didSet {
            UserDefaults.standard.set(hasAcceptedDisclaimer, forKey: Self.disclaimerKey)
        }
    }

    // UserDefaults keys are compile-time-constant strings — `nonisolated`
    // so a background Task can read them without hopping to MainActor just
    // to grab a string.
    nonisolated static let disclaimerKey = "assistant.disclaimerAccepted"
    /// Where builds before the sealed summary file kept the summary, in plain
    /// text. Read once to move it into the file, then removed.
    nonisolated static let summaryKey = "assistant.priorSummary"

    // MARK: - Dependencies

    /// Every service the view model, its router and its tool runner read.
    let services: ChatServices
    let registry: ProviderRegistry

    /// Exposed for the
    /// voice-session preamble that names the model handling this
    /// session. Read-only; mutation still goes through `setProvider`
    /// / `setModel`.
    var activeProviderID: ProviderID { registry.activeProvider.id }
    var activeModelDisplayName: String { registry.activeModel.displayName }
    let store: ConversationStore
    let contextSource: AssistantContextSource
    let factsStore: UserFactsStore

    /// Per-conversation routing state. Tracks the
    /// currently-locked tier and the turn count (for the 3-turn settling
    /// window). Reset by `clearConversation()`.
    let sessionState = RoutingSessionState()

    @ObservationIgnored var streamTask: Task<Void, Never>?

    /// The reply the stream task is filling and the provider writing it,
    /// which a fallback changes. Set when the stream starts and by each
    /// attempt; cleared by `cancel()` and `finishStream`.
    @ObservationIgnored var streamingTurn: StreamingTurn?

    struct StreamingTurn: Equatable {
        let turnID: UUID
        let provider: ProviderID
    }

    /// Pending text to send the moment the current stream finishes. Set
    /// when `send(text:)` is called while `isStreaming == true` so the
    /// user's message isn't silently dropped — common with voice mode where
    /// the user might finish a follow-up question while the prior response
    /// is still wrapping up. Drained at the end of `finishStream` and
    /// cleared by `cancel()` / `clearConversation()`.
    var pendingSendOnFinish: (text: String, fromVoice: Bool)?

    /// Monotonic identifier for each in-flight stream. `dispatch()` bumps
    /// it before launching the task; `finishStream()` checks it before
    /// touching shared state. Without this guard, an OLD stream's
    /// `finishStream` (running after a user-cancel + immediate new send)
    /// would trample the NEW stream's `streamTask` / `isStreaming` and
    /// break the UI's send button. Voice mode chains turns rapidly
    /// enough to hit this.
    var streamGeneration: Int = 0

    /// The fact registries, one per `HealthDataSharing`, and the tool schema,
    /// each built once on first use. Building a registry allocates every
    /// namespace and its entries on the main actor, and neither changes
    /// between sends: entries read the settings and services they were handed
    /// each time they resolve. `invalidateFactRegistry()` drops them all.
    var cachedFactRegistries: [HealthDataSharing: FactResolverRegistry] = [:]
    var cachedFactTools: [ToolSpec]?

    // MARK: - Init

    /// AFM prewarm is DEFERRED to first send, deliberately absent here.
    ///
    /// Prewarming in init, the moment the user opens the chat tab, contends
    /// with iOS 26's keyboard, which most likely wants the same Apple
    /// Intelligence model: even at .utility priority, holding a
    /// `LanguageModelSession` competes with the keyboard's inline-prediction
    /// subsystem, and the first tap on the input can wait as long as 18 s for
    /// `keyboard.willShow`.
    ///
    /// Prewarming right before the first send still makes the first AI
    /// message snappy: the prewarm has the ~5-30 s the user spends typing to
    /// load the KV-cache. A user who sends within a second pays the prewarm
    /// cost on that first message, which is strictly better than every user
    /// paying it on first focus, every session.
    ///
    /// The stores default to the ones in `services`; a test hands in its own.
    init(
        services: ChatServices,
        registry: ProviderRegistry? = nil,
        store: ConversationStore? = nil,
        contextSource: AssistantContextSource? = nil,
        factsStore: UserFactsStore? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        self.services = services
        let resolvedRegistry = registry ?? services.providerRegistry
        self.registry = resolvedRegistry
        let store = store ?? services.conversationStore
        self.store = store
        self.contextSource = contextSource ?? services.assistantContextSource
        self.factsStore = factsStore ?? services.userFactsStore
        self.notificationCenter = notificationCenter
        turns = store.load()
        hasAcceptedDisclaimer = UserDefaults.standard.bool(forKey: Self.disclaimerKey)
        priorSummaries = store.loadSummaries(migratingFrom: UserDefaults.standard, key: Self.summaryKey)
        // A chat export shared in an earlier run is not needed any more.
        Self.removeChatExports()
        wireArchiveInvalidation()
        wireProtectedDataRecovery()
        wireComposerState(resolvedRegistry)
        wireConsentWithdrawal()
    }

    /// Withdrawing a provider's data-sharing consent, or switching the AI
    /// Assistant off, stops the turn being streamed at once, as the Settings
    /// footer promises: the next request would be refused anyway, and this
    /// also stops the reply still arriving and any tool call not yet made.
    private func wireConsentWithdrawal() {
        consentObservation = ObservationLoop.observe(self, read: { $0.services.providerConsentTracker.acknowledgedProviders }, onChange: { vm, _ in
            vm.stopTurnIfSharingWasWithdrawn()
        })
        assistantSwitchObservation = ObservationLoop.observe(self, read: { $0.services.settingsManager.settings.enableAIAssistant }, onChange: { vm, _ in
            vm.stopTurnIfSharingWasWithdrawn()
        })
    }

    /// Stops the streaming turn when its provider no longer has consent, or
    /// the AI Assistant was switched off. The stream ends as Stop ends it;
    /// the text already shown stays, marked incomplete so the next request
    /// leaves it out, and the banner says sharing with that provider is off.
    func stopTurnIfSharingWasWithdrawn() {
        guard isStreaming, let streaming = streamingTurn,
              services.providerConsentTracker.requiresConsent(streaming.provider)
                || !services.settingsManager.settings.enableAIAssistant else { return }
        debugLog("[Assistant] sharing with \(streaming.provider.rawValue) withdrawn mid-turn; stopping the turn", level: .warning)
        cancel()
        tools.handleStreamFailure(error: AIProviderError.consentWithdrawn(streaming.provider), turnID: streaming.turnID)
    }

    @ObservationIgnored private var consentObservation: ObservationHandle?
    @ObservationIgnored private var assistantSwitchObservation: ObservationHandle?

    /// The history, the summary and the remembered facts cannot be read while
    /// the phone is locked. When this view model was created in that state,
    /// all started empty; the stores hold their writes until they can merge,
    /// and this puts the full history and the summary back the moment the
    /// phone is unlocked.
    private func wireProtectedDataRecovery() {
        unlockObservers.observeProtectedDataMayBeAvailable { [weak self] in self?.scheduleRecoveryAfterUnlock() }
    }

    /// Notification callbacks arrive off the main actor; the recovery runs on it.
    nonisolated private func scheduleRecoveryAfterUnlock() {
        Task { @MainActor [weak self] in
            self?.recoverAfterUnlock()
        }
    }

    /// The summary is read again only while none is held and the store says
    /// the sealed one was unreadable, so a summary written since, or a
    /// cleared conversation, is never replaced.
    private func recoverAfterUnlock() {
        factsStore.recoverAfterUnlock()
        if priorSummaries.isEmpty, store.summaryNeedsReload {
            priorSummaries = store.loadSummaries(migratingFrom: UserDefaults.standard, key: Self.summaryKey)
        }
        guard store.needsReloadFromDisk, let merged = store.mergedWithDisk(turns, acknowledging: true) else { return }
        turns = merged
        store.save(turns)
    }

    /// Seeds composer state once at init. Subsequent updates fire
    /// from `isStreaming.didSet` and from observing the registry's availability
    /// cache, so the composer state updates when the user adds/removes a key.
    private func wireComposerState(_ registry: ProviderRegistry) {
        composerState.update(canSend: !isStreaming && registry.activeProviderAvailable)
        composerStateObservation = ObservationLoop.observe(self, read: { _ in registry.activeProviderAvailable }, onChange: { vm, available in
            vm.composerState.update(canSend: !vm.isStreaming && available)
        })
    }

    /// When the archive mutates (new workout
    /// accepted, session reanalyzed, sleep boundary edited) the cached
    /// fact registry's availability snapshot is stale and the AI sees
    /// an outdated catalog — workouts recorded after chat-open never
    /// surface until the user manually taps "Refresh data context".
    /// Listening for the archive notification posts the same
    /// invalidation automatically. The next send rebuilds the registry
    /// fresh against the live archive.
    private func wireArchiveInvalidation() {
        // `queue: nil`, not `.main`. A non-nil queue makes
        // `post` block the posting thread until the block finishes on that queue.
        // Archive writes post from background threads, so `.main` adds a
        // synchronous main-queue round-trip to every write (and deadlocks when
        // main was itself waiting on those writes). This block only schedules a
        // `Task { @MainActor }`, so running it on the posting thread is
        // equivalent — minus the blocking wait. See `ArchiveSignal.init`.
        //
        // The token is kept in `archiveObservers` and removed in `deinit`.
        archiveObservers.add(notificationCenter.addObserver(
            forName: .flowRecoveryArchiveChanged,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.invalidateFactRegistry()
            }
        })
    }

    // Cancel any in-flight stream when this VM is torn
    // down (process tear-down or hot-reload). `Task.cancel()` is
    // nonisolated and Sendable so it's safe to call from deinit. Without this,
    // an orphan stream task could keep referencing `self` after release.
    deinit {
        streamTask?.cancel()
        unlockObservers.removeAll()
        archiveObservers.removeAll(from: notificationCenter)
    }

    /// The protected-data observers `wireProtectedDataRecovery` installs.
    @ObservationIgnored private let unlockObservers = NotificationTokens()
    /// The archive observer `wireArchiveInvalidation` installs, on
    /// `notificationCenter`.
    @ObservationIgnored private let archiveObservers = NotificationTokens()
    @ObservationIgnored private let notificationCenter: NotificationCenter

    // MARK: - Pending send state

    /// Pending message awaiting per-provider consent. The view owns the
    /// presentation; this view-model just holds the text + voice flag so
    /// the user doesn't have to retype after accepting the sheet.
    /// `regenerate` marks a request held by `regenerateLast()`: accepting
    /// re-runs the regeneration instead of sending `text` as a new message.
    var pendingConsentRequest: PendingConsentRequest?

    /// One-shot voice flag consumed by the next `dispatch()`. Set by
    /// VoiceConversationController before its send(); cleared inside dispatch.
    var nextSendIsVoice = false

    /// The spoken request whose question the app just asked, with that
    /// question; the next message answers it or drops it.
    var heldSpokenRequest: (request: SpokenRequest, question: String)?

    /// Last observed catalog schema hash. Used by
    /// `checkCatalogHashStability` to log warnings when the cacheable
    /// prefix changes unexpectedly. Purely diagnostic.
    var lastCatalogHash: String?

}
