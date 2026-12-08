import SwiftUI

// SwiftUI-side helpers on AssistantSubsystem. Kept out of the model
// layer (AIProvider.swift, Foundation-only) so the assistant model
// doesn't pull in SwiftUI.
private extension AssistantSubsystem {
    @MainActor var tint: Color {
        switch self {
        case .coach: AppTheme.primary
        case .workoutVoiceCoach: AppTheme.fitnessAccent
        case .voiceConversation: AppTheme.primaryLight
        case .coachReport: AppTheme.textSecondary
        }
    }
}

// UI mapping for the routing tier shown below assistant bubbles: a
// coloured dot plus the tier's name, so the meaning never rests on colour
// alone. The tier says which routing mode classified the turn; where it
// actually ran is the provider label beside it. Kept SwiftUI-side for the
// same reason as AssistantSubsystem.tint above.
private extension SmartProviderRouter.Tier {
    @MainActor var indicatorColor: Color {
        switch self {
        case .quick: AppTheme.sage
        case .auto: AppTheme.primary
        case .deep: AppTheme.dustyRose
        }
    }

    var label: String {
        switch self {
        case .quick: String(localized: "Quick tier", bundle: LanguageManager.appBundle)
        case .auto: String(localized: "Auto tier", bundle: LanguageManager.appBundle)
        case .deep: String(localized: "Deep tier", bundle: LanguageManager.appBundle)
        }
    }
}

// The subsystem chip's name in the app language. `displayName` stays the
// English identity the voice subsystems announce; "Flo" is a name and is
// not translated.
private extension AssistantSubsystem {
    var chipName: String {
        switch self {
        case .coach, .voiceConversation: displayName
        case .workoutVoiceCoach: String(localized: "Coach", bundle: LanguageManager.appBundle)
        case .coachReport: String(localized: "Flo Report", bundle: LanguageManager.appBundle)
        }
    }
}

// SwiftUI-only accessor that decodes the persisted raw Int back into
// the Tier enum. Kept off ChatTurn itself so the model layer doesn't
// need to know about the routing taxonomy.
private extension ChatTurn {
    var routedTier: SmartProviderRouter.Tier? {
        guard let raw = routedTierRaw else { return nil }
        return SmartProviderRouter.Tier(rawValue: raw)
    }
}

struct ChatBubble: View, Equatable {
    @Environment(\.dependencies) var dependencies
    let turn: ChatTurn
    /// True when the report's mail link has nothing to open it.
    @State private var reportMailUnavailable = false
    var onRemember: (() -> Void)?
    var onCopy: (() -> Void)?
    var onRegenerate: (() -> Void)?
    /// Long-press menu items "Send email, Share".
    /// Optional so call sites that don't supply them (preview
    /// surfaces, tests) keep compiling. The chat tab wires the
    /// real handlers; everywhere else gets a no-op (item hidden).
    var onSendEmail: (() -> Void)?
    var onShare: (() -> Void)?
    /// Sends one of `ChatTurn.suggestions`; nil hides them.
    var onSuggestion: ((ReplySuggestion) -> Void)?
    /// Which long-press actions this bubble offers, fixed at construction.
    /// The closures are main-actor state a nonisolated `==` may not read;
    /// their presence is plain data it may.
    private let availableActions: AvailableActions

    struct AvailableActions: Equatable, Sendable {
        let remember: Bool
        let copy: Bool
        let regenerate: Bool
        let sendEmail: Bool
        let share: Bool
        let suggestion: Bool
    }

    init(
        turn: ChatTurn,
        onRemember: (() -> Void)? = nil,
        onCopy: (() -> Void)? = nil,
        onRegenerate: (() -> Void)? = nil,
        onSendEmail: (() -> Void)? = nil,
        onShare: (() -> Void)? = nil,
        onSuggestion: ((ReplySuggestion) -> Void)? = nil
    ) {
        self.turn = turn
        self.onRemember = onRemember
        self.onCopy = onCopy
        self.onRegenerate = onRegenerate
        self.onSendEmail = onSendEmail
        self.onShare = onShare
        self.onSuggestion = onSuggestion
        availableActions = AvailableActions(
            remember: onRemember != nil, copy: onCopy != nil, regenerate: onRegenerate != nil,
            sendEmail: onSendEmail != nil, share: onShare != nil, suggestion: onSuggestion != nil)
    }

    // Conform to Equatable so a parent `.equatable()` wrapper can skip body
    // re-evaluation when unrelated state changes (keyboard focus, voice
    // state, scroll preference-keys) churn the parent view tree. Only the
    // turn content + available actions matter to what we render; closure
    // identity doesn't, so compare by turn + whether each action exists.
    //
    // Without this, AttributedString(markdown:) runs on every parent body
    // eval — a measurable contributor to typing lag in long chats.
    /// The chat tab passes `onRegenerate` only for the last assistant turn,
    /// so a bubble's actions do change while it is on screen; comparing the
    /// turn alone left the menu stale.
    nonisolated static func == (lhs: ChatBubble, rhs: ChatBubble) -> Bool {
        lhs.turn == rhs.turn && lhs.availableActions == rhs.availableActions
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            assistantOrUserBubble
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private var assistantOrUserBubble: some View {
        if turn.role == .assistant {
            avatar
                .accessibilityHidden(true)
            labelledBubble(String(localized: "Assistant message", bundle: LanguageManager.appBundle))
            Spacer(minLength: 32)
        } else {
            Spacer(minLength: 32)
            labelledBubble(String(localized: "Your message", bundle: LanguageManager.appBundle))
            avatar
                .accessibilityHidden(true)
        }
    }

    private func labelledBubble(_ label: String) -> some View {
        bubble
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
            .accessibilityValue(spokenText)
            .contextMenu { bubbleMenu }
            .reportMailUnavailableAlert(isPresented: $reportMailUnavailable)
    }

    /// Long-press actions. Regenerate only makes sense on the assistant's last
    /// turn, so the caller decides by passing `onRegenerate` or not.
    @ViewBuilder
    private var bubbleMenu: some View {
        if let onRemember {
            Button {
                onRemember()
            } label: {
                Label(String(localized: "Remember this", bundle: LanguageManager.appBundle), systemImage: "brain")
            }
        }
        if let onCopy {
            Button { onCopy() } label: { Label(String(localized: "Copy", bundle: LanguageManager.appBundle), systemImage: "doc.on.doc") }
        }
        if let onShare {
            Button { onShare() } label: { Label(String(localized: "Share", bundle: LanguageManager.appBundle), systemImage: "square.and.arrow.up") }
        }
        if let onSendEmail {
            Button { onSendEmail() } label: { Label(String(localized: "Send email", bundle: LanguageManager.appBundle), systemImage: "envelope") }
        }
        if let onRegenerate {
            Button { onRegenerate() } label: { Label(String(localized: "Regenerate", bundle: LanguageManager.appBundle), systemImage: "arrow.clockwise") }
        }
        reportButton
    }

    @ViewBuilder
    private var reportButton: some View {
        if turn.role == .assistant, let reportURL {
            // Straight to the system, not through `openURL`: the chat view
            // overrides that to discard every non-web scheme a reply might
            // carry, and this link is the app's own, not the model's.
            Button { openReport(reportURL) } label: {
                Label(String(localized: "Report response", bundle: LanguageManager.appBundle), systemImage: "flag")
            }
        }
    }

    private func openReport(_ url: URL) {
        UIApplication.shared.open(url) { opened in
            if !opened { reportMailUnavailable = true }
        }
    }

    /// A pre-filled email to the developer quoting the reply, for anything
    /// harmful or wrong. The report mechanism App Review asks of apps that
    /// show generated content (Guidelines 1.2, 4.7). It opens in the user's
    /// mail app, where they see exactly what is sent and choose whether to.
    private var reportURL: URL? {
        Self.reportURL(quoting: turn.text)
    }

    /// The report email for any AI output, quoting `text` as the user saw it
    /// (phonetic `[[word|IPA]]` hints stripped). Also used by the chat's
    /// "Report last spoken coaching" item for lines that were only spoken.
    /// The quote can carry health details from the reply; the user reviews
    /// the whole email in their mail app before choosing to send it.
    static func reportURL(quoting text: String) -> URL? {
        AppConfig.contactMailURL(
            subject: "Emuqu: reported AI response",
            body: String(localized: "What is wrong with this response?", bundle: LanguageManager.appBundle) + "\n\n\n---\n" + PhoneticOverrides.stripForDisplay(text)
        )
    }

    private var avatar: some View {
        Image(systemName: turn.roleSymbol)
            .scaledFont(size: 14, weight: .semibold)
            .frame(width: 28, height: 28)
            .foregroundStyle(turn.role == .user ? Color.white : Color.accentColor)
            .background(
                Circle()
                    .fill(turn.role == .user ? AppTheme.primaryFilled : Color(.systemGray5))
            )
    }

    private var bubble: some View {
        VStack(alignment: turn.role == .user ? .trailing : .leading, spacing: 4) {
            assistantSubsystemHeader
            bubbleText
            suggestionButtons
            confirmationCard
            incompleteNote
            providerFooter
        }
    }

    /// The messages the app offers under its own answer: the two things it
    /// may have been asked, or the same number over other days.
    @ViewBuilder
    private var suggestionButtons: some View {
        if turn.role == .assistant, let suggestions = turn.suggestions, !suggestions.isEmpty, let onSuggestion {
            ForEach(suggestions, id: \.self) { suggestionButton($0, action: onSuggestion) }
        }
    }

    private func suggestionButton(_ suggestion: ReplySuggestion, action: @escaping (ReplySuggestion) -> Void) -> some View {
        Button { action(suggestion) } label: {
            Text(verbatim: suggestion.label.prefix(1).uppercased() + suggestion.label.dropFirst())
                .font(.callout)
                .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("assistant.suggestion")
    }

    /// The app's own question for a change the assistant asked to make
    /// (`ChatTurn.confirmationPrompt`), set apart from the model's text: this
    /// is what the user's "yes" agrees to, whatever the reply above it says.
    @ViewBuilder
    private var confirmationCard: some View {
        if turn.role == .assistant, let prompt = turn.confirmationPrompt {
            VStack(alignment: .leading, spacing: 4) {
                Label(String(localized: "Emuqu asks", bundle: LanguageManager.appBundle), systemImage: "checkmark.shield")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(verbatim: prompt)
                    .font(.callout)
                Text("Reply yes to confirm. Anything else cancels it.", bundle: LanguageManager.appBundle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.4)))
            .accessibilityElement(children: .combine)
        }
    }

    /// A small note under a reply whose stream failed partway
    /// (`ChatTurn.incomplete`), so the text reads as cut off rather than as
    /// a finished answer, after a relaunch too. Captioned like the provider
    /// footer below it.
    @ViewBuilder
    private var incompleteNote: some View {
        if turn.role == .assistant, turn.incomplete {
            Label(String(localized: "Incomplete reply", bundle: LanguageManager.appBundle), systemImage: "exclamationmark.circle")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
        }
    }

    /// Subsystem header chip — sits ABOVE the bubble for assistant turns so the
    /// user can immediately tell which AI mouth is speaking (Coach / Workout
    /// Coach / Voice Coach / Coach Report). The
    /// reviewer's note that "no way to distinguish which AI instance is
    /// speaking" applies in two places: the at-a-glance UI label here, AND the
    /// audible self-announcement on first utterance, handled by the voice
    /// subsystems themselves.
    @ViewBuilder
    private var assistantSubsystemHeader: some View {
        if turn.role == .assistant {
            subsystemHeader
        }
    }

    /// User turns sit on `AppTheme.primaryFilled`, not `Color.accentColor`:
    /// white on the unset accent (system blue) is 4.02:1, under the 4.5:1 AA
    /// floor for body text; `primaryFilled` clears it.
    private var bubbleText: some View {
        renderedText
            .font(.body)
            .foregroundStyle(turn.role == .user ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(turn.role == .user ? AppTheme.primaryFilled : Color(.secondarySystemBackground))
            )
            // No `.textSelection`: on the text itself its menu takes the long
            // press, and the bubble's menu, with Copy and Report response,
            // would open only from the margins.
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Provider · model line below the bubble. Captioned so it reads as
    /// supporting metadata, not the primary identity (the subsystem header is
    /// the primary identity).
    @ViewBuilder
    private var providerFooter: some View {
        if turn.role == .assistant, let provider = turn.providerID {
            HStack(spacing: 4) {
                tierIndicatorDot
                Text(providerLabel(provider))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 4)
        }
    }

    private func providerLabel(_ provider: ProviderID) -> String {
        let modelLabel: String = turn.modelID.map { apiID in
            dependencies.providers.providerRegistry.displayName(forApiID: apiID, providerID: provider)
        } ?? ""
        guard let model = provider.distinctModelName(modelLabel) else { return provider.displayName }
        return "\(provider.displayName) · \(model)"
    }

    /// Tier indicator: a small coloured disc plus the tier's name, telling
    /// the user which routing tier classified the turn.
    @ViewBuilder
    private var tierIndicatorDot: some View {
        if let tier = turn.routedTier {
            Circle()
                .fill(tier.indicatorColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(tier.label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// Visible subsystem chip rendered above each assistant bubble.
    /// Defaults to `.coach` when the turn was produced by the main chat
    /// pipeline without an explicit subsystem tag. The chip color +
    /// glyph differ by subsystem so a quick scan of the transcript
    /// surfaces which utterances came from voice triggers vs. the main
    /// chat.
    @ViewBuilder
    private var subsystemHeader: some View {
        let sub = turn.subsystem ?? .coach
        HStack(spacing: 4) {
            Image(systemName: sub.glyph)
                .scaledFont(size: 9, weight: .semibold)
            Text(verbatim: sub.chipName)
                .scaledFont(size: 10, weight: .semibold)
        }
        .foregroundStyle(sub.tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule().fill(sub.tint.opacity(0.12))
        )
        .padding(.leading, 4)
        .padding(.bottom, 1)
    }

    /// What VoiceOver reads for the bubble: the displayed text without
    /// phonetic hints or Markdown syntax.
    private var spokenText: String {
        let stripped = PhoneticOverrides.stripForDisplay(turn.text)
        guard turn.role == .assistant else { return stripped }
        do {
            let attributed = try AttributedString(
                markdown: ChatMarkdown.displayText(stripped),
                options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            )
            return String(attributed.characters)
        } catch {
            // swallow-ok: text that is not valid Markdown is read as typed.
            return stripped
        }
    }

    /// Render assistant turns as inline Markdown so `**bold**`, `*italic*`,
    /// inline code and links render, with headings shown as bold lines
    /// (`ChatMarkdown`); list markers stay as typed. Also rewrites date references that match a real
    /// session into tappable `flowrecovery://session/<uuid>` links — the chat
    /// view intercepts those and opens a session quick-view sheet.
    /// User turns stay plain (no surprise formatting from pasted content).
    private var renderedText: Text {
        if turn.role == .assistant, !turn.text.isEmpty {
            // Strip phonetic markup (`[[live|laɪv]]` → `live`) before any
            // other processing so citation annotation and markdown parse
            // see clean text and the bubble never shows IPA hints.
            let phoneticStripped = PhoneticOverrides.stripForDisplay(turn.text)
            let annotated = AssistantCitationResolver.annotate(
                ChatMarkdown.displayText(phoneticStripped), archive: dependencies.storage.sessionArchive
            )
            if let attributed = try? AttributedString(
                markdown: annotated,
                options: AttributedString.MarkdownParsingOptions(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace
                )
            ) {
                return Text(attributed)
            }
        }
        return Text(PhoneticOverrides.stripForDisplay(turn.text))
    }
}

extension View {
    /// The "no mail account" alert for a report email that couldn't open,
    /// telling the user where to send it. Shared by the bubble's Report
    /// response and the chat's Report last spoken coaching.
    func reportMailUnavailableAlert(isPresented: Binding<Bool>) -> some View {
        alert(String(localized: "Report response", bundle: LanguageManager.appBundle), isPresented: isPresented) {
            Button(String(localized: "OK", bundle: LanguageManager.appBundle)) {}
        } message: {
            Text(String(localized: "No mail account is set up on this device. Send your report to \(AppConfig.contactEmail).", bundle: LanguageManager.appBundle))
        }
    }
}

/// Prepares an assistant reply for the bubble's inline-only Markdown parse.
///
/// Inline parsing renders bold, italic, code and links but leaves block syntax
/// as typed, so a model's `## Heading` would show its `#` marks. Each ATX
/// heading (up to three spaces of indent, one to six `#`, then a space or the
/// end of the line) becomes a bold line instead; an empty heading becomes an
/// empty line. Lines inside fenced code blocks (``` or ~~~; a block is
/// closed only by a fence of the same kind) are left alone.
enum ChatMarkdown {
    static func displayText(_ text: String) -> String {
        var openFence: String?
        let lines = text.components(separatedBy: "\n").map { line -> String in
            if let marker = fenceMarker(line), openFence == nil || openFence == marker {
                openFence = openFence == nil ? marker : nil
                return line
            }
            guard openFence == nil, let title = headingTitle(line) else { return line }
            return title.isEmpty ? "" : "**\(title)**"
        }
        return lines.joined(separator: "\n")
    }

    /// "```" or "~~~" when the line opens or closes a fenced code block.
    static func fenceMarker(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return ["```", "~~~"].first { trimmed.hasPrefix($0) }
    }

    /// The text of an ATX heading line, without its `#` marks, closing
    /// sequence or bold markers; nil when the line is not a heading.
    static func headingTitle(_ line: String) -> String? {
        let indent = line.prefix { $0 == " " }
        guard indent.count <= 3 else { return nil }
        let rest = line.dropFirst(indent.count)
        let hashes = rest.prefix { $0 == "#" }
        guard (1 ... 6).contains(hashes.count) else { return nil }
        let content = rest.dropFirst(hashes.count)
        if let first = content.first, first != " ", first != "\t", !first.isNewline { return nil }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutClosing = trimmed.replacingOccurrences(of: #"(^|[ \t]+)#+$"#, with: "", options: .regularExpression)
        return withoutClosing.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
    }
}
