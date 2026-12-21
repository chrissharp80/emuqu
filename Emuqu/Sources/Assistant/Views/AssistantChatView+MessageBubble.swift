// One turn's bubble and the typing indicator, and copying, emailing or sharing
// a turn (withheld while the screen is captured).

import SwiftUI
import UniformTypeIdentifiers

extension AssistantChatView {
    /// `.equatable()` lets SwiftUI short-circuit body
    /// evaluation for bubbles whose turn content hasn't
    /// changed. Without this, markdown re-parses for
    /// every visible bubble whenever ANY parent state
    /// churns (keyboard focus, voice state, scroll
    /// preference callbacks) — the single biggest
    /// contributor to "lag when I tap into the chat."
    ///
    /// Remember, Copy, Email and Share take the text as displayed
    /// (`displayedText`), without the `[[word|IPA]]` pronunciation hints the
    /// bubble strips.
    func chatBubble(_ turn: ChatTurn, isLast: Bool) -> some View {
        ChatBubble(
            turn: turn,
            onRemember: { viewModel.remember(Self.displayedText(of: turn), sensitivity: turn.sensitivity) },
            onCopy: { copyToPasteboard(Self.displayedText(of: turn)) },
            onRegenerate: (turn.role == .assistant && isLast && !turn.localOnly && !viewModel.isStreaming)
                ? { viewModel.regenerateLast() }
                : nil,
            // Long-press menu items
            // Send email / Share. Per-message rather
            // than whole-conversation: the user often
            // wants to forward ONE specific reply
            // (e.g. a coach insight to a teammate),
            // not the entire transcript.
            onSendEmail: { presentEmail(for: turn) },
            onShare: { presentShare(for: turn) },
            onSuggestion: isLast && !viewModel.isStreaming ? { viewModel.send(text: $0.message) } : nil
        )
        .equatable()
        .id(turn.id)
    }

    /// Chat content can include
    /// user-supplied health context. Skip copy while the
    /// screen is being recorded/mirrored.
    ///
    /// The copy stays on this iPhone and is cleared after
    /// `PasteboardWriter.expirySeconds`.
    private func copyToPasteboard(_ text: String) {
        if isScreenCaptured {
            debugLog("[AssistantChat] Copy skipped — screen capture active", level: .info)
            explainCaptureBlock()
            return
        }
        // The screen-capture check above is a decision about WHETHER to copy and
        // stays here; the `.localOnly` + expiry policy is about HOW and lives in
        // `PasteboardWriter`.
        PasteboardWriter.copy(text)
    }

    /// Whether the screen showing the chat is being recorded or mirrored,
    /// read from the window's own screen (`UIScreen.main` is deprecated).
    private var isScreenCaptured: Bool {
        UIApplication.activeKeyWindow?.windowScene?.screen.isCaptured ?? false
    }

    /// A turn's text without phonetic markup — what its bubble shows.
    static func displayedText(of turn: ChatTurn) -> String {
        PhoneticOverrides.stripForDisplay(turn.text)
    }

    /// Typing indicator while waiting for the first token of the
    /// current assistant turn (which is still empty so it was
    /// filtered out of `visibleTurns` above).
    @ViewBuilder
    var typingIndicator: some View {
        if viewModel.isStreaming, let last = viewModel.turns.last,
           last.role == .assistant, last.text.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles")
                    .scaledFont(size: 14, weight: .semibold)
                    .frame(width: 28, height: 28)
                    .foregroundStyle(Color.accentColor)
                    .background(Circle().fill(Color(.systemGray5)))
                    .accessibilityHidden(true)
                TypingIndicator()
                Spacer(minLength: 32)
            }
            .padding(.horizontal, 12)
            .id("typingIndicator")
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    /// While the screen is recorded or mirrored, Copy, Email and Share are
    /// withheld; say so instead of letting the tap do nothing.
    private func explainCaptureBlock() {
        viewModel.errorMessage = String(localized: "Copy, Email and Share are off while the screen is being recorded or mirrored.", bundle: LanguageManager.appBundle)
    }

    /// Prepare a single chat turn for forwarding via the system mail
    /// composer. Pre-fills the body with the turn text + a "From Flo"
    /// attribution; subject is fixed, and To / Cc come from the user's
    /// saved default recipients when set. Skipped on screen-capture.
    fileprivate func presentEmail(for turn: ChatTurn) {
        if isScreenCaptured { explainCaptureBlock(); return }
        presentEmailDraft(body: forwardingBody(for: turn))
    }

    /// Nothing to share for a turn with no text (the attribution line alone
    /// is not a message).
    fileprivate func presentShare(for turn: ChatTurn) {
        if isScreenCaptured { explainCaptureBlock(); return }
        guard !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        perMessageShareItem = ShareableText(body: forwardingBody(for: turn))
    }

    func forwardingBody(for turn: ChatTurn) -> String {
        let attribution: String = {
            switch turn.role {
            case .assistant: return String(localized: "From Flo (Emuqu):", bundle: LanguageManager.appBundle)
            case .user: return String(localized: "From me (via Emuqu):", bundle: LanguageManager.appBundle)
            }
        }()
        return "\(attribution)\n\n\(Self.displayedText(of: turn))"
    }
}
