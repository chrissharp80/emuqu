// The transcript: the scroll view of turns, the keyboard-dismiss tap, and the
// scroll position and viewport height it reports.

import SwiftUI
import UniformTypeIdentifiers

extension AssistantChatView {
    var messages: some View {
        let _ = dependencies.app.keyboardPerfSignpost.event("AssistantChatView.messages")
        return ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                transcriptScroll(proxy)
                scrollToLatestButton(proxy)
            }
        }
    }

    private func transcriptScroll(_ proxy: ScrollViewProxy) -> some View {
        withAutoScroll(withScrollReporting(ScrollView { transcript }), proxy: proxy)
    }

    /// The scroll container’s own wiring: the coordinate space the position
    /// preference is measured in, viewport-height reporting, and the two ways
    /// the keyboard gets dismissed.
    private func withScrollReporting(_ content: some View) -> some View {
        content
            .coordinateSpace(name: "chatScroll")
            .overlay(viewportHeightReporter)
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(keyboardDismissTap)
            .onPreferenceChange(ChatScrollPositionKey.self) { updatePinnedState(contentFrame: $0) }
            .onPreferenceChange(ChatViewportKey.self) { chatViewportHeight = $0 }
    }

    /// A non-conflicting tap-to-dismiss as
    /// a backup. .scrollDismissesKeyboard(.interactively)
    /// handles drag-to-dismiss but only fires when the
    /// transcript actually has scrollable content. Early in
    /// a conversation (or after Clear) the messages fit in
    /// the viewport with no scroll required, leaving users
    /// with no way to dismiss the keyboard except the Send
    /// button. simultaneousGesture composes with the scroll
    /// recognizer rather than competing, as an exclusive
    /// `.onTapGesture` would.
    private var keyboardDismissTap: some Gesture {
        TapGesture().onEnded {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil, from: nil, for: nil
            )
        }
    }

    private var transcript: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if viewModel.turns.isEmpty {
                emptyState
                    .padding(.top, 60)
            } else {
                turnBubbles
                typingIndicator
            }
            Color.clear
                .frame(height: 1)
                .id("bottom")
        }
        .padding(.vertical, 12)
        .background(scrollPositionReporter)
    }

    /// Per-frame scroll-position readings so we only autoscroll when
    /// the user is ALREADY near the bottom. If they've scrolled up
    /// to read earlier messages we leave them alone.
    private var scrollPositionReporter: some View {
        GeometryReader { contentGeo in
            Color.clear.preference(
                key: ChatScrollPositionKey.self,
                value: contentGeo.frame(in: .named("chatScroll"))
            )
        }
    }

    /// Reports the scroll viewport’s height so the pinned-to-bottom test has
    /// something to measure the content frame against.
    private var viewportHeightReporter: some View {
        GeometryReader { scrollGeo in
            Color.clear.preference(
                key: ChatViewportKey.self,
                value: scrollGeo.size.height
            )
        }
    }

    /// Skip rendering empty assistant turns — they were placeholders
    /// for the in-flight stream and look like a blank avatar before
    /// the first token arrives. Show the typing indicator instead.
    private var turnBubbles: some View {
        let visibleTurns = viewModel.turns.filter { !($0.role == .assistant && $0.text.isEmpty) }
        return ForEach(Array(visibleTurns.enumerated()), id: \.element.id) { idx, turn in
            chatBubble(turn, isLast: idx == visibleTurns.count - 1)
        }
    }
}
