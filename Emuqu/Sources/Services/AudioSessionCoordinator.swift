import AVFoundation
import Foundation
import os

// MARK: - AudioSessionCoordinator
//
// Single owner of `AVAudioSession` category transitions. Four claimants
// (`Claimant`) declare what they need:
//
//   • `voice` — `VoiceConversationController`, `.playAndRecord` in
//     `.voiceChat` mode with a live mic tap during voice chats.
//   • `dictation` — tap-to-talk in the Assistant composer, mic only.
//   • `workoutCue` — `BackgroundAudioManager`, `.playback` with
//     `.mixWithOthers`, held only from `activateCue()` to the last `endCue(_:)`
//     while a spoken workout cue (the start announcement, a coach alert, a
//     mile marker, a route line) plays.
//   • `breathingGuide` — the breathing guide's spoken cues, playback; the
//     one claimant that ducks other apps' audio.
//
// **Why one owner.** If each called `AVAudioSession.setCategory(...)`
// directly, a workout cue spoken during a voice chat would clobber voice's
// `.playAndRecord` with `.playback` — voice's mic goes silent and the
// recogniser produces "no speech detected".
//
// **The rule.** All category transitions go through this coordinator.
// Each claimant calls `claim(_:mode:)` / `release(_:)`; the coordinator
// applies the category that satisfies every live claim. `.playAndRecord`
// is a superset of `.playback` (a spoken cue plays fine over it with
// `.mixWithOthers` merged in), so while voice or dictation
// holds a record claim the playback claimants change nothing
// category-wise.

final class AudioSessionCoordinator: Sendable {
    static let shared = AudioSessionCoordinator(
        session: { AVAudioSession.sharedInstance() },
        notifications: .default
    )

    /// Caller identity. Used to track which subsystem is currently
    /// holding which claim so the coordinator can resolve the union.
    enum Claimant {
        /// Voice chat (mic + speaker).
        case voice
        /// One or more spoken workout cues in flight (`.playback`, mixable):
        /// the start announcement and every workout voice coach line. Claimed
        /// by `BackgroundAudioManager.activateCue()` and released when the last
        /// held cue ends.
        case workoutCue
        /// Tap-to-talk dictation in the Assistant composer (mic only).
        /// Routes through the coordinator like everything else so a workout
        /// cue spoken mid-dictation can't clobber the record category out
        /// from under the recognizer.
        case dictation
        /// The breathing session's spoken "Breathe in / Breathe out" guide
        /// (playback only). The one claimant that ducks other apps' audio,
        /// so the cue is heard over music.
        case breathingGuide
    }

    /// What kind of audio access a claimant needs.
    enum Mode {
        /// Voice chat: recording + playback in `.voiceChat` mode, the mode
        /// whose voice processing takes the app's own speech out of the
        /// microphone signal (`AVAudioSessionTypes.h`: `.voiceChat` gives
        /// echo cancellation together with the voice-processing I/O unit).
        case conversation
        /// Recording + playback in `.measurement` mode, the least processed
        /// input. Dictation in the Assistant composer.
        case voiceRecord
        /// Playback only. Used by spoken cues and guides.
        case playback
    }

    /// The category, mode and options that satisfy every live claim.
    private struct ResolvedCategory {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
    }

    private struct State {
        var claims: [Claimant: Mode] = [:]
        /// True after a `setCategory` failed and until one succeeds. The next
        /// interruption end re-applies the live claims while it is set.
        var needsReapply = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Serialises resolve-and-apply. `state` guards only the claims; without
    /// this, a claim and a release racing on two threads could each read the
    /// claims and the one that read them first could apply last, leaving a
    /// stale category (`.playback` while voice holds a record claim). A
    /// recursive lock, not the unfair lock, because `setCategory` can block
    /// and a session notification can re-enter on the same thread.
    private let applyLock = NSRecursiveLock()

    /// The live audio session, read on every apply. The app passes
    /// `AVAudioSession.sharedInstance()`; tests pass a stand-in.
    private let session: @Sendable () -> any AudioCategorySession
    private let notifications: NotificationCenter
    private let observers = NotificationTokens()

    /// `notifications` is the center the audio session posts its
    /// interruption, resumption and media-reset notifications on.
    init(session: @escaping @Sendable () -> any AudioCategorySession, notifications: NotificationCenter) {
        self.session = session
        self.notifications = notifications
        observeInterruptionEnd()
        observeMediaServicesReset()
    }

    deinit {
        observers.removeAll(from: notifications)
    }

    /// Claim a mode and apply the category that satisfies every live claim.
    /// Idempotent: when the live session already has that category nothing is
    /// applied. Thread-safe; can be called from any actor: the claim and the
    /// category it resolves to are applied in order with every other
    /// claim/release.
    ///
    /// Throws `AudioSessionClaimError` when `setCategory` fails. The failed
    /// claim is dropped, so the claimant holds nothing and must not use the
    /// session; the remaining claims are re-applied at the next interruption
    /// end, media-services reset, claim or release.
    func claim(_ claimant: Claimant, mode: Mode) throws {
        try applyLock.withLock { try applyClaim(claimant, mode: mode) }
    }

    /// Release a claim. Coordinator re-resolves; if no claimants
    /// remain, the session is left in its last category. The coordinator
    /// never activates or deactivates the session: each claimant deactivates
    /// on its own tear-down when `hasActiveClaims()` is false. A failed
    /// re-apply is logged and retried at the next interruption end,
    /// media-services reset, claim or release.
    func release(_ claimant: Claimant) {
        applyLock.withLock {
            _ = state.withLock { $0.claims.removeValue(forKey: claimant) }
            applyCurrentClaimsLoggingFailure(trigger: "release")
        }
    }

    /// Whether any subsystem still holds a claim. Every claimant checks this
    /// after its own `release()` before deactivating: if another claimant (a
    /// workout cue, voice, dictation, the breathing guide) is still live, it
    /// must leave the session active so it doesn't tear the shared session
    /// out from under them.
    func hasActiveClaims() -> Bool {
        state.withLock { !$0.claims.isEmpty }
    }

    // MARK: - Resolve

    /// Strict superset rule: if anyone wants record, the whole session must be
    /// `.playAndRecord`. Otherwise `.playback` is enough for the playback
    /// claimants. A conversation claim picks `.voiceChat`, which wins over
    /// dictation's `.measurement` when both are held.
    private static func resolvedCategory(for claims: [Claimant: Mode]) -> ResolvedCategory {
        let needsRecord = claims.values.contains { $0 != .playback }
        return ResolvedCategory(
            category: needsRecord ? .playAndRecord : .playback,
            mode: resolvedMode(for: claims),
            options: categoryOptions(needsRecord: needsRecord, ducks: claims[.breathingGuide] != nil)
        )
    }

    private static func resolvedMode(for claims: [Claimant: Mode]) -> AVAudioSession.Mode {
        if claims.values.contains(.conversation) { return .voiceChat }
        return claims.values.contains(.voiceRecord) ? .measurement : .default
    }

    /// `.mixWithOthers` so the user's audiobook / podcast keeps playing
    /// alongside our spoken cues. `.allowBluetoothHFP` is essential for
    /// AirPods voice; `.defaultToSpeaker` keeps TTS audible when no headphones
    /// are paired (without it the `.playAndRecord` category routes to the
    /// earpiece, which is basically inaudible). `.duckOthers` is deliberately
    /// NOT set — voice TTS shouldn't pause your podcast.
    ///
    /// `.allowBluetoothHFP` (Hands-Free Profile) is the iOS 26 SDK's name for
    /// what was `.allowBluetooth`. The semantics are unchanged; the rename
    /// clarifies that this is the SCO/HFP voice profile (low-bandwidth,
    /// mic-capable) rather than the A2DP higher-quality output-only profile.
    ///
    /// `.duckOthers` is added only for the breathing guide's playback claim,
    /// never alongside voice recording.
    private static func categoryOptions(needsRecord: Bool, ducks: Bool) -> AVAudioSession.CategoryOptions {
        if needsRecord { return [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker] }
        return ducks ? [.mixWithOthers, .duckOthers] : [.mixWithOthers]
    }

    // MARK: - Apply

    /// Must be called holding `applyLock`. Records the claim and applies the
    /// resolved category; on failure the claim is dropped again.
    private func applyClaim(_ claimant: Claimant, mode: Mode) throws {
        state.withLock { $0.claims[claimant] = mode }
        do {
            try applyCurrentClaims()
        } catch {
            _ = state.withLock { $0.claims.removeValue(forKey: claimant) }
            throw AudioSessionClaimError(requested: mode, underlying: error)
        }
    }

    /// Must be called holding `applyLock`, so the claims it reads are the
    /// ones it applies. With no claims the session is untouched — callers do
    /// their own deactivation as part of tear-down.
    ///
    /// Skips `setCategory` when the session is already in the resolved state
    /// — important because voice's recognizer is sensitive to redundant
    /// setCategory calls (they reset the engine's mic tap). Compared against
    /// the LIVE session, not a record of our last call, so a category another
    /// component set directly, or a session reset by the media server, is
    /// still corrected. A throw (common during interruptions) marks the
    /// claims for re-apply and is rethrown.
    private func applyCurrentClaims() throws {
        let claims = state.withLock { $0.claims }
        guard !claims.isEmpty else { return markApplied() }
        let target = Self.resolvedCategory(for: claims)
        let live = session()
        if live.category == target.category, live.mode == target.mode, live.categoryOptions == target.options { return markApplied() }
        do {
            try live.setCategory(target.category, mode: target.mode, options: target.options)
            markApplied()
        } catch {
            state.withLock { $0.needsReapply = true }
            throw error
        }
    }

    private func markApplied() {
        state.withLock { $0.needsReapply = false }
    }

    /// Takes `applyLock` itself. For callers with no one to hand the error to:
    /// a release and the session-event re-applies.
    private func applyCurrentClaimsLoggingFailure(trigger: String) {
        applyLock.withLock {
            do {
                try applyCurrentClaims()
            } catch {
                debugLog("[AudioSession] setCategory failed on \(trigger); re-applied at the next interruption end, media reset, claim or release: \(error.localizedDescription)", level: .warning)
            }
        }
    }

    // MARK: - Session events

    /// Re-applies the live claims after an interruption ends, when a failed
    /// apply left them unapplied. The category is re-applied whatever the
    /// system recommends about resuming; the claimants decide about that.
    /// Before iOS 27 the end is the interruption notification's `.ended`;
    /// from iOS 27 it is the resumption recommendation, which replaces it.
    private func observeInterruptionEnd() {
        if #available(iOS 27, *) {
            observe(AVAudioSession.resumptionRecommendationNotification) { coordinator, _ in
                coordinator.reapplyIfMarked(trigger: "resumption recommendation")
            }
        } else {
            observe(AVAudioSession.interruptionNotification) { coordinator, notification in
                coordinator.reapplyIfInterruptionEnded(notification)
            }
        }
    }

    /// A media-services reset puts the session back to its defaults, so the
    /// live claims are re-applied whether or not an earlier apply failed.
    private func observeMediaServicesReset() {
        observe(AVAudioSession.mediaServicesWereResetNotification) { coordinator, _ in
            coordinator.applyCurrentClaimsLoggingFailure(trigger: "media services reset")
        }
    }

    /// Runs `handler` on the posting thread for each `name`, holding the
    /// coordinator weakly so the kept token doesn't keep it alive.
    private func observe(
        _ name: Notification.Name,
        _ handler: @escaping @Sendable (AudioSessionCoordinator, Notification) -> Void
    ) {
        observers.add(notifications.addObserver(forName: name, object: nil, queue: nil) { [weak self] notification in
            guard let self else { return }
            handler(self, notification)
        })
    }

    private func reapplyIfMarked(trigger: String) {
        guard state.withLock({ $0.needsReapply }) else { return }
        applyCurrentClaimsLoggingFailure(trigger: trigger)
    }

    private func reapplyIfInterruptionEnded(_ notification: Notification) {
        let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        guard typeValue.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .ended else { return }
        reapplyIfMarked(trigger: "interruption end")
    }
}

/// `setCategory` failed for a claim. The claim was dropped.
struct AudioSessionClaimError: LocalizedError {
    let requested: AudioSessionCoordinator.Mode
    let underlying: any Error

    var errorDescription: String? {
        "Audio session category for \(requested) failed: \(underlying.localizedDescription)"
    }
}

/// The parts of `AVAudioSession` the coordinator reads and sets. The app
/// uses the shared `AVAudioSession`; tests use a stand-in.
protocol AudioCategorySession {
    var category: AVAudioSession.Category { get }
    var mode: AVAudioSession.Mode { get }
    var categoryOptions: AVAudioSession.CategoryOptions { get }
    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws
}

extension AVAudioSession: AudioCategorySession {}
